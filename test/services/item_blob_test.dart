import 'dart:convert';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';

void main() {
  setUp(() async {
    SettingsStore.syncSecretsReadOverride = () async => null;
    SettingsStore.syncSecretsWriteOverride = (_) async {};
    SettingsStore.syncAccountId = 'qRQ3wxrmIQQXUtgz2a2Srf2EjJjRnXlohSIdQBRMSro';
    SettingsStore.syncIdentityPrivateKey =
        'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    await SyncCrypto.instance.init();
  });

  tearDown(() {
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
  });

  test('Decrypt item_blob test vector from protocol-v1.json', () async {
    const syncKeyHex =
        '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f';
    const aadHex =
        '4e657878506173732f53796e63426c6f622f7631a91437c31ae621041752d833d9ad92adfd848c98d19d796885221d40144c4aba0a1b2c3d4e5f46078899aabbccddeeff0000000100000001';
    const envelopeB64u =
        'wMHCw8TFxsfIycrLzM3Oz9DR0tPU1dbXkRuMHlOUpHfeh2qR65zAXLisbXymZFp1vMXico9SS3o3NDzILuoxnuwG45vro5ZVERyp5qaGJSoPavdemkqvlGGR_iGoH4mb5IyOGLZ4SdO9YVh5CBzY2tv-B-x_o3Xqra3B9r1iKP_Y7D_g-CWkxTyMXXMWo-_GfCZi8iTtmxWYQGSakRGq5LxIyZTcVyIvujTHqzlP-NuidHXB37biS0e88QrvuVzUeJvJxPzZSJDfrpmf-rkfPyGfyegBZtmC09zRN6LAs3o_PLXkvpW8FsFhX4iX9QEfN01gkQcPtEl9rjYPusSVgzk3qvYBddd00cZ1C9kw35ChstC4MdVSqeOpjgcZI2n6ofx7mf1rVFS2nDudaWWtkFyT-6L_yevmDwcn___g-RV2q0gobG8Xn91WYOZzjzRfBAqdu-OijJ8KIOFzgWS86X6AV3H0xHlX_TqN_oVgAigqy9XibyURQJu8YXCbVTGeB9P-ARaOQhns59KJoI3XA09zVQTaW5g_CjHpzibBuK1wilgi_JRE8pi7Yy-ySAyqAdCGBNt_h5uUSfFwdkxnIIdWt-c1UJ5OfbIxQT6qZksvy3l6iDq4afC9AznU1hhbavLI5aJ-t_dgvEHIuxWm_HBMjrla2WH-d7tw3UKf7QSwqipJ75TStnk7AlAFkaJv6nmBb2duZh0wOejraXLOeKHorS8iwAx5';

    final envelopeBytes = SyncCrypto.decodeBase64Url(envelopeB64u);
    expect(envelopeBytes.length, 552);

    final nonce = envelopeBytes.sublist(0, 24);
    final cipherTextWithTag = envelopeBytes.sublist(24);
    final cipherText = cipherTextWithTag.sublist(
      0,
      cipherTextWithTag.length - 16,
    );
    final macBytes = cipherTextWithTag.sublist(cipherTextWithTag.length - 16);

    final secretKey = SecretKey(hex.decode(syncKeyHex));
    final algorithm = Xchacha20.poly1305Aead();
    final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));

    final decrypted = await algorithm.decrypt(
      secretBox,
      secretKey: secretKey,
      aad: hex.decode(aadHex),
    );

    final byteData = ByteData.sublistView(Uint8List.fromList(decrypted));
    final jsonLen = byteData.getUint32(0, Endian.little);
    expect(jsonLen, 101);

    final jsonBytes = decrypted.sublist(4, 4 + jsonLen);
    final jsonStr = utf8.decode(jsonBytes);
    expect(
      jsonStr,
      '{"schema":3,"record_type":"login","title":"Example","login":{"username":"demo","password":"hunter2"}}',
    );
  });

  test('SyncCrypto.uuidToBytes parses valid UUID correctly', () {
    const uuid = '0a1b2c3d-4e5f-4607-8899-aabbccddeeff';
    final bytes = SyncCrypto.uuidToBytes(uuid);
    expect(hex.encode(bytes), '0a1b2c3d4e5f46078899aabbccddeeff');
  });

  test('SyncCrypto encryptItemBlob and decryptItemBlob round-trip', () async {
    const testItemId = '6ba7b810-9dad-41d1-80b4-00c04fd430c8';
    final payloadJson = jsonEncode({
      'schema_version': 3,
      'uuid': testItemId,
      'title': 'Test Item Sync',
      'login': {'username': 'nexx', 'password': 'supersecretpassword123'},
    });

    final encryptedB64u = await SyncCrypto.instance.encryptItemBlob(
      jsonBytes: utf8.encode(payloadJson),
      itemId: testItemId,
      newItemVersion: 1,
      keyVersion: 1,
    );

    expect(encryptedB64u, isNotEmpty);
    final decodedBytes = SyncCrypto.decodeBase64Url(encryptedB64u);
    expect(decodedBytes.length >= 552, isTrue);

    final decryptedJsonStr = await SyncCrypto.instance.decryptItemBlob(
      envelopeB64u: encryptedB64u,
      itemId: testItemId,
      version: 1,
      keyVersion: 1,
    );

    expect(decryptedJsonStr, payloadJson);
  });
}
