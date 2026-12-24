import 'package:flutter/foundation.dart';

import '../../core/constants/settings_store.dart';
import 'sync_client.dart';
import 'sync_crypto.dart';
import 'sync_protocol_error.dart';

/// Client side of sync key rotation (server plan §11).
///
/// A rotation replaces the account's sync key K_v with a new one:
///
/// 1. **Start** (any device): make a new key, wrap it for every active
///    device and for recovery, and send the wraps. The server allocates the
///    version, which this client reads first and binds into the wraps.
/// 2. **Follow** (every device): read this device's wrap of the target key
///    from `GET /accounts/me`, keep it next to the active key, and ack it.
///    From then on new writes use the target key.
/// 3. **Sweep and complete** (the starting device): rewrite every item
///    under the target key, then complete; the server makes the target the
///    active version once nothing live is under an older one.
///
/// Devices that missed all of it pick up the now-active wrap the next time
/// they follow. Master-password-change rotations (writes frozen, local
/// password updated on every device) are not handled here: such a device is
/// told to finish on the device that started it.
class SyncRotation {
  SyncRotation(this._client, {SyncCrypto? crypto})
    : _crypto = crypto ?? SyncCrypto.instance;

  final SyncClient _client;
  final SyncCrypto _crypto;

  static String _b64(List<int> bytes) => SyncCrypto.base64UrlNoPad(bytes);

  /// Unwraps this device's wrap of [version], or null if there is none.
  Future<List<int>?> _ownKey(Iterable<Map> wraps, int version) async {
    final deviceId = _crypto.deviceId;
    for (final w in wraps) {
      if ((w['key_version'] as num?)?.toInt() != version) continue;
      if (w['recipient'] != deviceId) continue;
      final wrap = w['wrap'];
      if (wrap is! String || wrap.isEmpty) continue;
      return _crypto.unwrapDeviceWrap(
        wrapBytes: SyncCrypto.decodeBase64Url(wrap),
        keyVersion: version,
      );
    }
    return null;
  }

  /// Brings this device's keyring in line with the account: picks up a
  /// rotation's target key, a completed rotation's new active key, or drops
  /// the target of an aborted one, then acks what it now holds. Returns
  /// whether anything changed. Throws [SyncKeyRotatedError] when the server
  /// has no wrap for this device (only re-pairing can help then).
  Future<bool> follow() async {
    final me = await _client.getAccountMe();
    final active = (me['active_key_version'] as num?)?.toInt();
    if (active == null) return false;
    final rotation = (me['rotation'] as Map?) ?? const {};
    final mode = rotation['mode'] as String? ?? 'idle';
    final target = (rotation['target_key_version'] as num?)?.toInt();
    final wraps = ((me['wraps'] as List?) ?? const []).whereType<Map>();
    final acked =
        ((me['device'] as Map?)?['acked_key_version'] as num?)?.toInt() ?? 0;

    if (mode == 'master_password_change') {
      throw SyncKeyRotatedError(
        seenKeyVersion: target,
        heldKeyVersion: SyncCrypto.activeKeyVersion,
      );
    }

    var activeKey = SettingsStore.syncVaultKey;
    var activeVersion = SyncCrypto.activeKeyVersion;
    String? pendingKey = SettingsStore.syncPendingKey.isEmpty
        ? null
        : SettingsStore.syncPendingKey;
    int? pendingVersion = SyncCrypto.pendingKeyVersion;
    var changed = false;

    // A completed rotation: the target became the active version.
    if (active != activeVersion) {
      if (pendingVersion == active) {
        activeKey = pendingKey!;
      } else {
        final key = await _ownKey(wraps, active);
        if (key == null) {
          throw SyncKeyRotatedError(
            seenKeyVersion: active,
            heldKeyVersion: activeVersion,
          );
        }
        activeKey = _b64(key);
      }
      activeVersion = active;
      pendingKey = null;
      pendingVersion = null;
      changed = true;
    }

    final rotating =
        (mode == 'routine' || mode == 'compromise') && target != null;
    if (rotating && pendingVersion != target) {
      final key = await _ownKey(wraps, target);
      if (key == null) {
        throw SyncKeyRotatedError(
          seenKeyVersion: target,
          heldKeyVersion: activeVersion,
        );
      }
      pendingKey = _b64(key);
      pendingVersion = target;
      changed = true;
    } else if (!rotating && pendingVersion != null) {
      // Aborted (the server allows that only before anything was written
      // under the target key), so the target is simply forgotten.
      pendingKey = null;
      pendingVersion = null;
      changed = true;
    }

    if (changed) {
      final ok = await SettingsStore.setSyncKeyring(
        activeKey: activeKey,
        activeVersion: activeVersion,
        pendingKey: pendingKey,
        pendingVersion: pendingVersion,
      );
      if (!ok) throw StateError('Could not store the rotated sync key.');
      debugPrint(
        '[SyncRotation] keyring now active=v$activeVersion'
        '${pendingVersion != null ? ' pending=v$pendingVersion' : ''}',
      );
    }

    // Tell the server the key is stored (monotonic on its side). In
    // compromise mode, a device that never acks is revoked at the deadline.
    final holds = pendingVersion ?? activeVersion;
    if (holds > acked) {
      await _client.ackRotation(holds);
    }
    return changed;
  }

  /// Starts a rotation from this device: a fresh key, wrapped for every
  /// active device and for recovery, stored here as pending before the
  /// server sees it (so a crash right after can still finish), then acked.
  /// Returns the target version. The caller sweeps and completes.
  Future<int> start({String mode = 'routine'}) async {
    // Never rotate from a stale keyring.
    await follow();
    final me = await _client.getAccountMe();
    final rotation = (me['rotation'] as Map?) ?? const {};
    if ((rotation['mode'] as String? ?? 'idle') != 'idle') {
      throw StateError('A key rotation is already under way.');
    }
    final target = (me['next_key_version'] as num?)?.toInt();
    final identityPub = me['identity_x25519_pub'] as String?;
    if (target == null || identityPub == null || identityPub.isEmpty) {
      throw StateError('This sync server does not support key rotation yet.');
    }

    final devices = (await _client.listDevices()).where((d) => !d.isRevoked);
    final newKey = SyncCrypto.generateSyncKey();
    try {
      final recoveryWrap = await _crypto.wrapForRecovery(
        syncKey: newKey,
        identityX25519Pub: SyncCrypto.decodeBase64Url(identityPub),
        keyVersion: target,
      );
      final deviceWraps = <String, List<int>>{};
      for (final d in devices) {
        if (d.deviceX25519Pub.isEmpty) {
          throw StateError('Device ${d.deviceLabel} has no public key.');
        }
        deviceWraps[d.deviceId] = await _crypto.wrapForDevice(
          syncKey: newKey,
          deviceX25519Pub: SyncCrypto.decodeBase64Url(d.deviceX25519Pub),
          deviceId: d.deviceId,
          keyVersion: target,
        );
      }

      final activeKey = SettingsStore.syncVaultKey;
      final activeVersion = SyncCrypto.activeKeyVersion;
      final stored = await SettingsStore.setSyncKeyring(
        activeKey: activeKey,
        activeVersion: activeVersion,
        pendingKey: _b64(newKey),
        pendingVersion: target,
      );
      if (!stored) throw StateError('Could not store the new sync key.');
      try {
        await _client.startRotation(
          mode: mode,
          expectedTargetKeyVersion: target,
          recoveryWrap: recoveryWrap,
          deviceWraps: deviceWraps,
        );
      } catch (_) {
        await SettingsStore.setSyncKeyring(
          activeKey: activeKey,
          activeVersion: activeVersion,
        );
        rethrow;
      }
      await _client.ackRotation(target);
      return target;
    } finally {
      newKey.fillRange(0, newKey.length, 0);
    }
  }

  /// Makes the target the active key locally after the server completed.
  Future<void> promotePending() async {
    final pendingVersion = SyncCrypto.pendingKeyVersion;
    if (pendingVersion == null) return;
    final ok = await SettingsStore.setSyncKeyring(
      activeKey: SettingsStore.syncPendingKey,
      activeVersion: pendingVersion,
    );
    if (!ok) throw StateError('Could not store the rotated sync key.');
  }
}
