import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' as crypt;
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/services/browser_extension_bridge.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../helpers/vault_service_fake.dart';

Future<crypt.SecretKey> _doClientHandshake(String browser) async {
  final ecdh = crypt.X25519();
  final hkdf = crypt.Hkdf(hmac: crypt.Hmac.sha256(), outputLength: 32);
  final clientPair = await ecdh.newKeyPair();
  final clientPub = await clientPair.extractPublicKey();

  final resp = await BrowserExtensionBridge.handleRequest({
    'version': '1.0',
    'id': 'hs-$browser',
    'action': 'handshake',
    '_callerBrowser': browser,
    'params': {'clientPublicKey': base64Encode(clientPub.bytes)},
    'timestamp': DateTime.now().millisecondsSinceEpoch,
    'nonce': 'nonce-hs-$browser',
    'signature': '',
  });

  expect(resp['success'], isTrue);
  final data = (resp['data'] as Map).cast<String, dynamic>();
  final serverPubRaw = base64Decode(data['serverPublicKey'] as String);
  expect(serverPubRaw.length, equals(32));

  final serverPub = crypt.SimplePublicKey(
    serverPubRaw,
    type: crypt.KeyPairType.x25519,
  );
  final shared = await ecdh.sharedSecretKey(
    keyPair: clientPair,
    remotePublicKey: serverPub,
  );
  return hkdf.deriveKey(
    secretKey: shared,
    nonce: base64Decode(data['hkdfSalt'] as String),
    info: utf8.encode('nexxpass-ipc-v2'),
  );
}

Future<Map<String, dynamic>> _encrypt(
  crypt.SecretKey key,
  Map<String, dynamic> payload,
  String aad,
) async {
  final aes = crypt.AesGcm.with256bits();
  final iv = List<int>.generate(12, (i) => i + 1);
  final box = await aes.encrypt(
    utf8.encode(jsonEncode(payload)),
    secretKey: key,
    nonce: iv,
    aad: utf8.encode(aad),
  );
  return {
    'iv': base64Encode(box.nonce),
    'ct': base64Encode(box.cipherText),
    'tag': base64Encode(box.mac.bytes),
  };
}

Future<Map<String, dynamic>> _decrypt(
  crypt.SecretKey key,
  Map<String, dynamic> enc,
  String aad,
) async {
  final aes = crypt.AesGcm.with256bits();
  final box = crypt.SecretBox(
    base64Decode(enc['ct'] as String),
    nonce: base64Decode(enc['iv'] as String),
    mac: crypt.Mac(base64Decode(enc['tag'] as String)),
  );
  final plain = await aes.decrypt(box, secretKey: key, aad: utf8.encode(aad));
  return (jsonDecode(utf8.decode(plain)) as Map).cast<String, dynamic>();
}

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    fakeVault = FakeVaultService();
    await fakeVault.createVault(Uint8List.fromList(utf8.encode('test-pass')));
    await fakeVault.unlockVault(Uint8List.fromList(utf8.encode('test-pass')));
    VaultService.instance = fakeVault;
    BrowserExtensionBridge.revokeSession();
  });

  tearDown(() {
    BrowserExtensionBridge.revokeSession();
  });

  test(
    'E2E P-256 ECDH + AES-256-GCM encrypts unlockVault params and response',
    () async {
      final aesKey = await _doClientHandshake('chrome');
      final id = 'req-1';
      final ts = DateTime.now().millisecondsSinceEpoch;
      final nonce = 'abcdef1234567890';
      final pairingKey = base64Encode(List<int>.generate(32, (i) => i + 10));

      final encParams = await _encrypt(aesKey, {
        'reason': 'popup_unlock',
        'clientPairingKey': pairingKey,
        'pairingNonce': nonce,
      }, '$id|unlockVault|$ts|$nonce');

      final resp = await BrowserExtensionBridge.handleRequest({
        'version': '1.0',
        'id': id,
        'action': 'unlockVault',
        '_callerBrowser': 'chrome',
        'params': const <String, dynamic>{},
        'encryptedParams': encParams,
        'timestamp': ts,
        'nonce': nonce,
        'signature': '',
      });

      expect(resp['success'], isTrue);
      expect(
        resp.containsKey('data'),
        isFalse,
        reason: 'Wire response must not carry plaintext data',
      );
      expect(resp['encryptedData'], isA<Map>());

      final decrypted = await _decrypt(
        aesKey,
        (resp['encryptedData'] as Map).cast<String, dynamic>(),
        '$id|unlockVault',
      );
      expect(decrypted['status'], equals('unlocked'));
      expect((decrypted['encryptedSessionKey'] as String).isNotEmpty, isTrue);
    },
  );

  test('Concurrent Chrome and Firefox sessions stay isolated and targeted revoke only affects one', () async {
    final chromeAes = await _doClientHandshake('chrome');
    final firefoxAes = await _doClientHandshake('firefox');
    final ts = DateTime.now().millisecondsSinceEpoch;

    final chromePairing = base64Encode(List<int>.generate(32, (i) => 1 + i));
    final firefoxPairing = base64Encode(List<int>.generate(32, (i) => 100 + i));

    final chromeResp = await BrowserExtensionBridge.handleRequest({
      'version': '1.0',
      'id': 'c1',
      'action': 'unlockVault',
      '_callerBrowser': 'chrome',
      'params': const <String, dynamic>{},
      'encryptedParams': await _encrypt(chromeAes, {
        'clientPairingKey': chromePairing,
        'pairingNonce': 'n1',
      }, 'c1|unlockVault|$ts|n1'),
      'timestamp': ts,
      'nonce': 'n1',
      'signature': '',
    });
    expect(chromeResp['success'], isTrue);

    final firefoxResp = await BrowserExtensionBridge.handleRequest({
      'version': '1.0',
      'id': 'f1',
      'action': 'unlockVault',
      '_callerBrowser': 'firefox',
      'params': const <String, dynamic>{},
      'encryptedParams': await _encrypt(firefoxAes, {
        'clientPairingKey': firefoxPairing,
        'pairingNonce': 'n2',
      }, 'f1|unlockVault|$ts|n2'),
      'timestamp': ts,
      'nonce': 'n2',
      'signature': '',
    });
    expect(firefoxResp['success'], isTrue);

    // Revoke Firefox only; Chrome must remain decryptable while Firefox requires handshake.
    BrowserExtensionBridge.revokeSession('firefox');

    final firefoxAfter = await BrowserExtensionBridge.handleRequest({
      'version': '1.0',
      'id': 'f2',
      'action': 'unlockVault',
      '_callerBrowser': 'firefox',
      'params': const <String, dynamic>{},
      'encryptedParams': await _encrypt(firefoxAes, {
        'clientPairingKey': firefoxPairing,
        'pairingNonce': 'n3',
      }, 'f2|unlockVault|$ts|n3'),
      'timestamp': ts,
      'nonce': 'n3',
      'signature': '',
    });
    expect(firefoxAfter['success'], isFalse);
    expect(
      (firefoxAfter['error'] as Map)['code'],
      equals('HANDSHAKE_REQUIRED'),
    );

    final chromeAfter = await BrowserExtensionBridge.handleRequest({
      'version': '1.0',
      'id': 'c2',
      'action': 'unlockVault',
      '_callerBrowser': 'chrome',
      'params': const <String, dynamic>{},
      'encryptedParams': await _encrypt(chromeAes, {
        'clientPairingKey': chromePairing,
        'pairingNonce': 'n4',
      }, 'c2|unlockVault|$ts|n4'),
      'timestamp': ts,
      'nonce': 'n4',
      'signature': '',
    });
    expect(chromeAfter['success'], isTrue);
  });

  test('Tampered ciphertext is rejected with HANDSHAKE_REQUIRED', () async {
    final aesKey = await _doClientHandshake('brave');
    final ts = DateTime.now().millisecondsSinceEpoch;
    final enc = await _encrypt(aesKey, {
      'clientPairingKey': base64Encode(List<int>.filled(32, 7)),
    }, 'b1|unlockVault|$ts|nb1');
    final tamperedCt = base64Decode(enc['ct'] as String);
    tamperedCt[0] ^= 0xFF;
    enc['ct'] = base64Encode(tamperedCt);

    final resp = await BrowserExtensionBridge.handleRequest({
      'version': '1.0',
      'id': 'b1',
      'action': 'unlockVault',
      '_callerBrowser': 'brave',
      'params': const <String, dynamic>{},
      'encryptedParams': enc,
      'timestamp': ts,
      'nonce': 'nb1',
      'signature': '',
    });
    expect(resp['success'], isFalse);
    expect((resp['error'] as Map)['code'], equals('HANDSHAKE_REQUIRED'));
  });
}
