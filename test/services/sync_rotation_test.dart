import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/sync/sync_client.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';
import 'package:nexxpass/services/sync/sync_protocol_error.dart';
import 'package:nexxpass/services/sync/sync_rotation.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/sync_client_fake.dart';
import '../helpers/vault_service_fake.dart';

/// An in-memory rotation server: the parts of `/accounts/me`, `/devices`
/// and `/rotation/*` the client reads and writes.
class _RotationServer extends FakeSyncClient {
  int active = 1;
  int next = 2;
  String mode = 'idle';
  int? target;
  int acked = 1;
  final List<Map<String, dynamic>> wraps = [];
  final List<SyncDeviceSession> devices = [];
  Map<String, dynamic>? startBody;
  final List<int> ackCalls = [];

  @override
  Future<Map<String, dynamic>> getAccountMe() async => {
    'active_key_version': active,
    'next_key_version': next,
    'identity_x25519_pub':
        await SyncCrypto.instance.identityX25519PublicKeyBase64Url,
    'rotation': {
      'mode': mode,
      'target_key_version': ?target,
      'active_key_version': active,
    },
    'device': {'acked_key_version': acked},
    'wraps': [
      for (final w in wraps)
        if (w['recipient'] == SyncCrypto.instance.deviceId) w,
    ],
  };

  @override
  Future<List<SyncDeviceSession>> listDevices() async => devices;

  @override
  Future<Map<String, dynamic>> startRotation({
    required String mode,
    required int expectedTargetKeyVersion,
    required List<int> recoveryWrap,
    required Map<String, List<int>> deviceWraps,
  }) async {
    if (this.mode != 'idle' || expectedTargetKeyVersion != next) {
      throw SyncProtocolError(
        code: SyncErrorCode.conflict,
        message: 'conflict',
      );
    }
    startBody = {
      'mode': mode,
      'expected': expectedTargetKeyVersion,
      'recovery': recoveryWrap,
      'devices': deviceWraps,
    };
    this.mode = mode;
    target = next++;
    for (final e in deviceWraps.entries) {
      wraps.add({
        'key_version': target,
        'recipient': e.key,
        'status': 'pending',
        'wrap': SyncCrypto.base64UrlNoPad(e.value),
      });
    }
    return {};
  }

  @override
  Future<Map<String, dynamic>> ackRotation(int keyVersion) async {
    ackCalls.add(keyVersion);
    if (keyVersion > acked) acked = keyVersion;
    return {};
  }

  void complete() {
    active = target!;
    target = null;
    mode = 'idle';
    for (final w in wraps) {
      w['status'] = 'active';
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  List<int>? storedSecrets;
  final oldKey = List<int>.generate(32, (i) => i + 1);

  setUp(() async {
    storedSecrets = null;
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
    SettingsStore.syncSecretsReadOverride = () async => storedSecrets;
    SettingsStore.syncSecretsWriteOverride = (bytes) async {
      storedSecrets = List<int>.from(bytes);
    };
    SyncCrypto.instance.clearMemoryCaches();
    final vault = FakeVaultService(hasVault: true);
    await vault.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
    VaultService.instance = vault;
    await SyncCrypto.instance.init();
    SettingsStore.syncAccountId = SyncCrypto.instance.accountIdBase64Url;
    await SettingsStore.setSyncKeyring(
      activeKey: SyncCrypto.base64UrlNoPad(oldKey),
      activeVersion: 1,
    );
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    SyncCrypto.instance.clearMemoryCaches();
  });

  /// What another device does when it starts a rotation: wrap [key] for
  /// this device under [version].
  Future<Map<String, dynamic>> wrapForThisDevice(
    List<int> key,
    int version, {
    String status = 'pending',
  }) async => {
    'key_version': version,
    'recipient': SyncCrypto.instance.deviceId,
    'status': status,
    'wrap': SyncCrypto.base64UrlNoPad(
      await SyncCrypto.instance.wrapForDevice(
        syncKey: key,
        deviceX25519Pub: SyncCrypto.decodeBase64Url(
          await SyncCrypto.instance.deviceX25519PublicKeyBase64Url,
        ),
        deviceId: SyncCrypto.instance.deviceId,
        keyVersion: version,
      ),
    ),
  };

  test('follows a rotation started elsewhere, then its completion', () async {
    final server = _RotationServer()
      ..mode = 'routine'
      ..target = 2
      ..next = 3;
    final newKey = List<int>.generate(32, (i) => 200 - i);
    server.wraps.add(await wrapForThisDevice(newKey, 2));
    final rotation = SyncRotation(server);

    expect(await rotation.follow(), isTrue);
    expect(SyncCrypto.activeKeyVersion, 1);
    expect(SyncCrypto.pendingKeyVersion, 2);
    expect(SyncCrypto.writeKeyVersion, 2, reason: 'new writes use the target');
    expect(SyncCrypto.instance.getSyncKey(keyVersion: 2), newKey);
    expect(SyncCrypto.instance.getSyncKey(keyVersion: 1), oldKey);
    expect(server.ackCalls, [2]);

    expect(await rotation.follow(), isFalse, reason: 'nothing new');
    expect(server.ackCalls, [2], reason: 'no repeated acks');

    server.complete();
    expect(await rotation.follow(), isTrue);
    expect(SyncCrypto.activeKeyVersion, 2);
    expect(SyncCrypto.pendingKeyVersion, isNull);
    expect(SyncCrypto.instance.getSyncKey(), newKey);
    expect(
      () => SyncCrypto.instance.getSyncKey(keyVersion: 1),
      throwsA(isA<SyncKeyRotatedError>()),
      reason: 'the old key is gone after completion',
    );
  });

  test('a device that missed the whole rotation catches up', () async {
    final server = _RotationServer()
      ..active = 2
      ..next = 3;
    final newKey = List<int>.generate(32, (i) => i * 3);
    server.wraps.add(await wrapForThisDevice(newKey, 2, status: 'active'));

    expect(await SyncRotation(server).follow(), isTrue);
    expect(SyncCrypto.activeKeyVersion, 2);
    expect(SyncCrypto.instance.getSyncKey(), newKey);
    expect(server.ackCalls, [2]);
  });

  test('no wrap for this device means re-pairing', () async {
    final server = _RotationServer()
      ..active = 2
      ..next = 3;
    await expectLater(
      SyncRotation(server).follow(),
      throwsA(isA<SyncKeyRotatedError>()),
    );
    expect(SyncCrypto.activeKeyVersion, 1, reason: 'keyring untouched');
  });

  test('an aborted rotation drops the target key', () async {
    final server = _RotationServer()
      ..mode = 'routine'
      ..target = 2
      ..next = 3;
    server.wraps.add(await wrapForThisDevice(List<int>.filled(32, 9), 2));
    final rotation = SyncRotation(server);
    await rotation.follow();
    expect(SyncCrypto.pendingKeyVersion, 2);

    server
      ..mode = 'idle'
      ..target = null;
    expect(await rotation.follow(), isTrue);
    expect(SyncCrypto.pendingKeyVersion, isNull);
    expect(SyncCrypto.writeKeyVersion, 1);
  });

  test('starting a rotation wraps a new key for every device', () async {
    final server = _RotationServer()..next = 7;
    server.devices.addAll([
      SyncDeviceSession(
        deviceId: SyncCrypto.instance.deviceId,
        deviceLabel: 'This one',
        createdAt: '',
        lastSeenSeq: 0,
        deviceX25519Pub:
            await SyncCrypto.instance.deviceX25519PublicKeyBase64Url,
      ),
      SyncDeviceSession(
        deviceId: 'revoked-device',
        deviceLabel: 'Lost phone',
        createdAt: '',
        lastSeenSeq: 0,
        revokedAt: '2026-12-01T00:00:00Z',
        deviceX25519Pub:
            await SyncCrypto.instance.deviceX25519PublicKeyBase64Url,
      ),
    ]);

    final target = await SyncRotation(server).start();

    expect(target, 7, reason: 'the version the server will allocate');
    expect(server.startBody!['expected'], 7);
    final deviceWraps = server.startBody!['devices'] as Map<String, List<int>>;
    expect(deviceWraps.keys, [
      SyncCrypto.instance.deviceId,
    ], reason: 'a revoked device never gets the new key');
    expect((server.startBody!['recovery'] as List<int>).length, 105);

    expect(SyncCrypto.pendingKeyVersion, 7);
    final unwrapped = await SyncCrypto.instance.unwrapDeviceWrap(
      wrapBytes: deviceWraps.values.single,
      keyVersion: 7,
    );
    expect(unwrapped, SyncCrypto.instance.getSyncKey(keyVersion: 7));
    expect(unwrapped, isNot(oldKey));
    expect(server.ackCalls, [7]);

    // The keyring survives a relock: versions are stored with the keys.
    final pendingBefore = SettingsStore.syncPendingKey;
    SettingsStore.clearSensitiveCaches();
    await SettingsStore.loadSecureKeys();
    expect(SyncCrypto.activeKeyVersion, 1);
    expect(SyncCrypto.pendingKeyVersion, 7);
    expect(SettingsStore.syncPendingKey, pendingBefore);

    await SyncRotation(server).promotePending();
    expect(SyncCrypto.activeKeyVersion, 7);
    expect(SyncCrypto.pendingKeyVersion, isNull);
  });

  test('a start refused by the server leaves no pending key', () async {
    final server = _RotationServer()..next = 4;
    server.devices.add(
      SyncDeviceSession(
        deviceId: SyncCrypto.instance.deviceId,
        deviceLabel: 'This one',
        createdAt: '',
        lastSeenSeq: 0,
        deviceX25519Pub:
            await SyncCrypto.instance.deviceX25519PublicKeyBase64Url,
      ),
    );
    // Another device started between our read and our start.
    final racing = _RacingServer(server);
    await expectLater(
      SyncRotation(racing).start(),
      throwsA(isA<SyncProtocolError>()),
    );
    expect(SyncCrypto.pendingKeyVersion, isNull);
    expect(SyncCrypto.activeKeyVersion, 1);
  });
}

/// Refuses every start, as when another device won the race.
class _RacingServer extends _RotationServer {
  _RacingServer(_RotationServer base) {
    next = base.next;
    devices.addAll(base.devices);
  }

  @override
  Future<Map<String, dynamic>> startRotation({
    required String mode,
    required int expectedTargetKeyVersion,
    required List<int> recoveryWrap,
    required Map<String, List<int>> deviceWraps,
  }) async {
    throw SyncProtocolError(code: SyncErrorCode.conflict, message: 'conflict');
  }
}
