import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';

Uint8List hexToBytes(String hex) {
  final result = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < result.length; i++) {
    result[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return result;
}

String bytesToHex(List<int> bytes) {
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Protocol v1 Phase 1 Crypto Conformance Tests', () {
    setUp(() {
      SettingsStore.syncSecretsReadOverride = () async => null;
      SettingsStore.syncSecretsWriteOverride = (_) async {};
      SettingsStore.syncVaultKey = '';
      SettingsStore.syncAccountId = '';
      SettingsStore.syncIdentityPrivateKey = '';
      SettingsStore.syncDevicePrivateKey = '';
      SettingsStore.syncRegisteredOnServer = false;
    });

    tearDown(() {
      SettingsStore.syncSecretsReadOverride = null;
      SettingsStore.syncSecretsWriteOverride = null;
    });

    test('Vector conformance: wrap_device matches protocol-v1.json verbatim', () async {
      final accountId = hexToBytes(
        "a91437c31ae621041752d833d9ad92adfd848c98d19d796885221d40144c4aba",
      );
      final syncKeyV1 = hexToBytes(
        "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f",
      );
      final ephemScalar = hexToBytes(
        "a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf",
      );
      final deviceX25519Pub = hexToBytes(
        "675dd574ed7789310b3d2e7681f3790b466c773b1521fecf36577958371ea52f",
      );
      final nonce = hexToBytes(
        "000000000000000000000000000000000000000000000000",
      );
      final deviceId = "1f2e3d4c-5b6a-4978-8394-a5b6c7d8e9f0";

      final wrapBytes = await SyncCrypto.instance.wrapSyncKey(
        syncKey: syncKeyV1,
        recipientX25519Pub: deviceX25519Pub,
        accountId: accountId,
        keyVersion: 1,
        recipientDeviceId: deviceId,
        customEphemScalar: ephemScalar,
        customNonce: nonce,
      );

      const expectedHex =
          "01605a725d2a4adfeeb1a29e17edd621c1b7593ee8cdbc44ac6c4ab6e2f805d23c00000000000000000000000000000000000000000000000047b17c9d20a8b9b2e88bf13999ef230f389b320f0d8e37898b7ea4364bcdd861bf45b7cbd88a90c4f53a375b52b652cd";
      expect(bytesToHex(wrapBytes), expectedHex);

      // Unwrap with recipient device scalar
      final deviceScalar = hexToBytes(
        "606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f",
      );
      final x25519 = X25519();
      final deviceKeyPair = await x25519.newKeyPairFromSeed(deviceScalar);

      final unwrappedKey = await SyncCrypto.instance.unwrapSyncKey(
        wrapBytes: wrapBytes,
        recipientKeyPair: deviceKeyPair,
        accountId: accountId,
        keyVersion: 1,
        recipientDeviceId: deviceId,
      );
      expect(bytesToHex(unwrappedKey), bytesToHex(syncKeyV1));
    });

    test('Vector conformance: wrap_recovery matches protocol-v1.json verbatim', () async {
      final accountId = hexToBytes(
        "a91437c31ae621041752d833d9ad92adfd848c98d19d796885221d40144c4aba",
      );
      final syncKeyV1 = hexToBytes(
        "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f",
      );
      final ephemScalar = hexToBytes(
        "a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf",
      );
      final identityX25519Pub = hexToBytes(
        "c91a3f9f804968438d1252a3272d5c1b0886c9b0e7401a086095a7354207a316",
      );
      final nonce = hexToBytes(
        "000000000000000000000000000000000000000000000000",
      );

      final wrapBytes = await SyncCrypto.instance.wrapSyncKey(
        syncKey: syncKeyV1,
        recipientX25519Pub: identityX25519Pub,
        accountId: accountId,
        keyVersion: 1,
        recipientDeviceId: null,
        customEphemScalar: ephemScalar,
        customNonce: nonce,
      );

      const expectedHex =
          "01605a725d2a4adfeeb1a29e17edd621c1b7593ee8cdbc44ac6c4ab6e2f805d23c00000000000000000000000000000000000000000000000020642668e08c92cb1257062b985f049b951ce881e7f1012797d3b571cbf893ccf7368907cfd77b1958cd12f61e1b5e88";
      expect(bytesToHex(wrapBytes), expectedHex);

      // Unwrap with recipient identity scalar
      final identityScalar = hexToBytes(
        "f1eebed7ac7a0f3afbf166f9da47dac85d913c57e5e8aceffaf7b31ed2decc54",
      );
      final x25519 = X25519();
      final identityKeyPair = await x25519.newKeyPairFromSeed(identityScalar);

      final unwrappedKey = await SyncCrypto.instance.unwrapSyncKey(
        wrapBytes: wrapBytes,
        recipientKeyPair: identityKeyPair,
        accountId: accountId,
        keyVersion: 1,
        recipientDeviceId: null,
      );
      expect(bytesToHex(unwrappedKey), bytesToHex(syncKeyV1));
    });

    test(
      'K_v is generated via CSPRNG and decoupled from identity seed',
      () async {
        await SyncCrypto.instance.init();
        final kv1 = SyncCrypto.instance.getSyncKey(keyVersion: 1);
        expect(kv1.length, 32);

        // Verify K_v is persisted in SettingsStore
        expect(SettingsStore.syncVaultKey, isNotEmpty);
        expect(SyncCrypto.decodeBase64Url(SettingsStore.syncVaultKey), kv1);

        // Identity private key seed should NOT equal K_v
        final identitySeed = SyncCrypto.decodeBase64Url(
          SettingsStore.syncIdentityPrivateKey,
        );
        expect(kv1, isNot(equals(identitySeed)));

        // Calling getSyncKey again retrieves the same persisted CSPRNG key
        final kvAgain = SyncCrypto.instance.getSyncKey(keyVersion: 1);
        expect(kvAgain, kv1);
      },
    );

    test('account_id is decoupled from identity public key', () async {
      await SyncCrypto.instance.init();
      final accountId = SyncCrypto.instance.accountId;
      expect(accountId.length, 32);

      final idPub = await SyncCrypto.instance.identityPublicKey;
      // account_id must NOT be simply sha256(identity_pub)
      final shaPub = SyncCrypto.decodeBase64Url(
        SyncCrypto.base64UrlNoPad(
          hexToBytes(SyncCrypto.sha256Hex(idPub.bytes)),
        ),
      );
      expect(accountId, isNot(equals(shaPub)));
    });

    test('Cryptographic tamper resistance: wrap authentication fails on modified ciphertext or AAD', () async {
      await SyncCrypto.instance.init();
      final syncKey = SyncCrypto.instance.getSyncKey();
      final devXPub = SyncCrypto.decodeBase64Url(
        await SyncCrypto.instance.deviceX25519PublicKeyBase64Url,
      );

      final wrap = await SyncCrypto.instance.wrapForDevice(
        syncKey: syncKey,
        deviceX25519Pub: devXPub,
        deviceId: SyncCrypto.instance.deviceId,
        keyVersion: 1,
      );

      // Normal unwrap succeeds
      final unwrapped = await SyncCrypto.instance.unwrapDeviceWrap(
        wrapBytes: wrap,
        keyVersion: 1,
      );
      expect(unwrapped, syncKey);

      // Wrong key version in AAD fails
      expect(
        () => SyncCrypto.instance.unwrapDeviceWrap(
          wrapBytes: wrap,
          keyVersion: 2,
        ),
        throwsA(isA<Exception>()),
      );

      // Tampered ciphertext fails Poly1305 authentication
      final tamperedWrap = Uint8List.fromList(wrap);
      tamperedWrap[70] ^= 0xFF;
      expect(
        () => SyncCrypto.instance.unwrapDeviceWrap(
          wrapBytes: tamperedWrap,
          keyVersion: 1,
        ),
        throwsA(isA<Exception>()),
      );
    });
  });
}
