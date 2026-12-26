import 'dart:typed_data';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Protocol v1 Phase 2 Pairing Protocol Conformance', () {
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

    test('SAS verification code vector matches protocol-v1.json (§14)', () {
      final pairingId = "9a8b7c6d-5e4f-4321-9012-3456789abcde";
      final accountId = hexToBytes(
        "a91437c31ae621041752d833d9ad92adfd848c98d19d796885221d40144c4aba",
      );
      final deviceId = "1f2e3d4c-5b6a-4978-8394-a5b6c7d8e9f0";
      final deviceEd25519Pub = hexToBytes(
        "2543b92ff1095511476adc8369db6ddc933665a11978dda1404ee1066ca9559d",
      );
      final deviceX25519Pub = hexToBytes(
        "675dd574ed7789310b3d2e7681f3790b466c773b1521fecf36577958371ea52f",
      );

      final code = SyncCrypto.computePairingVerificationCode(
        pairingId: pairingId,
        accountId: accountId,
        deviceId: deviceId,
        deviceEd25519Pub: deviceEd25519Pub,
        deviceX25519Pub: deviceX25519Pub,
      );

      expect(code, "799256");
    });

    test('Relay encryption roundtrip binds AAD and delivers only K_v wrap (no identity key)', () async {
      await SyncCrypto.instance.init();
      final targetXPub =
          await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      const pairingId = '9a8b7c6d-5e4f-4321-9012-3456789abcde';
      final deviceId = SyncCrypto.instance.deviceId;
      final syncKey = SyncCrypto.instance.getSyncKey(keyVersion: 1);

      // Approver wraps K_v for the new device
      final wrapBytes = await SyncCrypto.instance.wrapForDevice(
        syncKey: syncKey,
        deviceX25519Pub: SyncCrypto.decodeBase64Url(targetXPub),
        deviceId: deviceId,
        keyVersion: 1,
      );
      final wrapB64u = SyncCrypto.base64UrlNoPad(wrapBytes);

      final secret = SyncCrypto.newPairingSecret();
      final payload = {
        'account_id': SyncCrypto.instance.accountIdBase64Url,
        'key_version': 1,
        'wrap': wrapB64u,
      };

      final encrypted = await SyncCrypto.encryptPairingPayloadWithPublicKey(
        remoteX25519PubB64u: targetXPub,
        payload: payload,
        pairingId: pairingId,
        deviceId: deviceId,
        pairingSecret: secret,
      );

      // Verify format: keyed to the QR's pairing secret.
      expect(encrypted, startsWith('x25519s.$pairingId.'));

      // New device decrypts relay payload
      final decrypted = await SyncCrypto.instance
          .decryptPairingPayloadWithPrivateKey(
            encryptedString: encrypted,
            deviceId: deviceId,
            pairingSecret: secret,
          );

      expect(decrypted['account_id'], SyncCrypto.instance.accountIdBase64Url);
      expect(decrypted['key_version'], 1);
      expect(decrypted['wrap'], wrapB64u);
      expect(
        decrypted.containsKey('identity_key'),
        isFalse,
      ); // Identity key is NEVER sent!

      // New device unwraps K_v
      final unwrappedKv = await SyncCrypto.instance.unwrapDeviceWrap(
        wrapBytes: SyncCrypto.decodeBase64Url(decrypted['wrap'] as String),
        keyVersion: 1,
      );
      expect(unwrappedKv, syncKey);
    });

    test('Relay tampering: modified AAD (wrong pairing_id or device_id) fails decryption', () async {
      await SyncCrypto.instance.init();
      final targetXPub =
          await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      const pairingId = '9a8b7c6d-5e4f-4321-9012-3456789abcde';
      final deviceId = SyncCrypto.instance.deviceId;
      final secret = SyncCrypto.newPairingSecret();

      final encrypted = await SyncCrypto.encryptPairingPayloadWithPublicKey(
        remoteX25519PubB64u: targetXPub,
        payload: {'account_id': 'test'},
        pairingId: pairingId,
        deviceId: deviceId,
        pairingSecret: secret,
      );

      // Decrypting with wrong deviceId fails AAD verification
      expect(
        () => SyncCrypto.instance.decryptPairingPayloadWithPrivateKey(
          encryptedString: encrypted,
          deviceId: '00000000-0000-0000-0000-000000000000',
          pairingSecret: secret,
        ),
        throwsA(isA<Exception>()),
      );
    });

    test(
      'Relay forgery: a payload made without the QR secret is refused',
      () async {
        // The server relays the payload and knows the new device's public
        // key, but never sees the secret in the QR: anything it writes, or
        // alters, fails to decrypt.
        await SyncCrypto.instance.init();
        final targetXPub =
            await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
        const pairingId = '9a8b7c6d-5e4f-4321-9012-3456789abcde';
        final deviceId = SyncCrypto.instance.deviceId;
        final qrSecret = SyncCrypto.newPairingSecret();

        final forged = await SyncCrypto.encryptPairingPayloadWithPublicKey(
          remoteX25519PubB64u: targetXPub,
          payload: {'account_id': 'attacker', 'wrap': 'AAAA'},
          pairingId: pairingId,
          deviceId: deviceId,
          pairingSecret: SyncCrypto.newPairingSecret(),
        );
        await expectLater(
          SyncCrypto.instance.decryptPairingPayloadWithPrivateKey(
            encryptedString: forged,
            deviceId: deviceId,
            pairingSecret: qrSecret,
          ),
          throwsA(anything),
        );

        // Flipping one ciphertext byte of a genuine payload fails too.
        final genuine = await SyncCrypto.encryptPairingPayloadWithPublicKey(
          remoteX25519PubB64u: targetXPub,
          payload: {'account_id': 'real'},
          pairingId: pairingId,
          deviceId: deviceId,
          pairingSecret: qrSecret,
        );
        final parts = genuine.split('.');
        final body = SyncCrypto.decodeBase64Url(parts[5]);
        body[0] ^= 0x01;
        parts[5] = SyncCrypto.base64UrlNoPad(body);
        await expectLater(
          SyncCrypto.instance.decryptPairingPayloadWithPrivateKey(
            encryptedString: parts.join('.'),
            deviceId: deviceId,
            pairingSecret: qrSecret,
          ),
          throwsA(anything),
        );
      },
    );

    test('Relay: the old unkeyed format is recognised and refused', () async {
      const old = 'x25519.9a8b7c6d-5e4f-4321-9012-3456789abcde.a.b.c.d';
      expect(SyncCrypto.isOutdatedPairingPayload(old), isTrue);
      await expectLater(
        SyncCrypto.instance.decryptPairingPayloadWithPrivateKey(
          encryptedString: old,
          deviceId: SyncCrypto.instance.deviceId,
          pairingSecret: SyncCrypto.newPairingSecret(),
        ),
        throwsA(isA<FormatException>()),
      );
      expect(SyncCrypto.pairingSecretFromQr(null), isNull);
      expect(SyncCrypto.pairingSecretFromQr('c2hvcnQ'), isNull);
      final secret = SyncCrypto.newPairingSecret();
      expect(
        SyncCrypto.pairingSecretFromQr(SyncCrypto.base64UrlNoPad(secret)),
        secret,
      );
    });
  });
}
