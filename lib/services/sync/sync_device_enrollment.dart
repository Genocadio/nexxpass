part of 'sync_engine.dart';

/// True for auth failures that can be repaired by rotating the per-device
/// session key with the account identity key. The sync server returns
/// `invalid_signature` (HTTP 401) when it no longer recognizes this device
/// key. Explicit revocations and `sync_disabled` are deliberately excluded:
/// those are permanent remote wipe signals and must never be silently undone.
/// Generic gateway 401s are also excluded so a proxy blip cannot create
/// unnecessary device registrations.
bool _isRecoverableAuthError(Object error) {
  if (SyncEngine.isDeviceRevokedOrUnauthorized(error)) return false;
  return error.toString().contains('invalid_signature');
}

/// Re-enrolling this device when the server no longer accepts it.
extension _SyncDeviceEnrollment on SyncEngine {
  String _localDeviceLabel() {
    if (Platform.isAndroid) return 'Android Phone';
    if (Platform.isIOS) return 'iPhone';
    if (Platform.isMacOS) return 'NexxPass macOS';
    return 'NexxPass Device';
  }

  /// Repairs a device-session key mismatch in place using the account identity
  /// key, without touching the vault key, recovery material, or local data.
  ///
  /// The server rejects requests signed by a stale/unknown device key with a
  /// generic 401/invalid_signature. Rotating only the device session and
  /// re-enrolling it lets paired devices continue syncing automatically.
  Future<bool> _attemptDeviceReEnrollment() async {
    if (!SettingsStore.syncRegisteredOnServer ||
        SettingsStore.syncIdentityPrivateKey.isEmpty) {
      return false;
    }
    final now = DateTime.now();
    final previousAttempt = _lastDeviceReEnrollmentAttempt;
    if (previousAttempt != null &&
        now.difference(previousAttempt) < const Duration(seconds: 30)) {
      return false;
    }
    _lastDeviceReEnrollmentAttempt = now;

    final previousDeviceId = SettingsStore.syncDeviceId;
    final previousDeviceKey = SettingsStore.syncDevicePrivateKey;
    try {
      await SyncCrypto.instance.generateNewDeviceSession();
      await _client.registerDevice(
        deviceId: SyncCrypto.instance.deviceId,
        deviceEd25519Pub: await SyncCrypto.instance.devicePublicKeyBase64Url,
        deviceX25519Pub:
            await SyncCrypto.instance.deviceX25519PublicKeyBase64Url,
        deviceLabel: _localDeviceLabel(),
      );
      // Best-effort revoke the replaced device session so it doesn't linger
      // in the active device quota or pin the server's replication floor.
      if (previousDeviceId.isNotEmpty &&
          previousDeviceId != SyncCrypto.instance.deviceId) {
        try {
          await _client.revokeDevice(previousDeviceId);
        } catch (revokeErr) {
          debugPrint(
            '[SyncEngine] Could not revoke replaced device $previousDeviceId: $revokeErr',
          );
        }
      }
      // A freshly enrolled device starts at checkpoint 0 on the server.
      SettingsStore.syncWatermarkSeq = 0;
      SettingsStore.syncPullProgress = 0;
      SettingsStore.syncPullContinuationToken = '';
      SettingsStore.syncSeedState = SyncSeedState.needed;
      debugPrint(
        '[SyncEngine] Device session refreshed automatically; resyncing from server snapshot.',
      );
      perfLog('sync.recovery: device session re-enrolled');
      return true;
    } catch (e) {
      debugPrint('[SyncEngine] Automatic device re-enrollment failed: $e');
      if (previousDeviceId.isNotEmpty && previousDeviceKey.isNotEmpty) {
        SettingsStore.syncDeviceId = previousDeviceId;
        await SettingsStore.setSyncDevicePrivateKeySecure(previousDeviceKey);
      }
      SyncCrypto.instance.clearMemoryCaches();
      return false;
    }
  }
}
