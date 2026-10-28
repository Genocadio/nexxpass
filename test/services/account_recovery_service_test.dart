import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as standard_crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/secure_storage_service.dart';
import 'package:nexxpass/services/sync/account_recovery_service.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';

import '../helpers/sync_client_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const testPassword = 'MasterPassword123!';
  const testWrongPassword = 'WrongPassword456!';

  final sampleData = AccountRecoveryData(
    accountId: '2REqc-kK7GUHIFSszFynwvQy7nEHzE8HBSuZovTHtNQ',
    identityPrivateKey: '5bJz5CbJSaX22pzNhwg_ms3ImScI6GeJBxUDEfK8qoI',
    serverUrl: 'https://pass.nexxserve.dev',
    createdAt: 1793033541716,
  );

  setUp(() {
    SecureStorageService.simulateWriteFailure = false;
    SecureStorageService.simulateWriteFailureKeys.clear();
    SettingsStore.syncAccountId = sampleData.accountId;
    SettingsStore.syncIdentityPrivateKey = sampleData.identityPrivateKey;
    SettingsStore.syncServerUrl = sampleData.serverUrl;
    SettingsStore.syncEnabled = true;
  });

  tearDown(() {
    SecureStorageService.simulateWriteFailure = false;
    SecureStorageService.simulateWriteFailureKeys.clear();
  });

  group('AccountRecoveryService - Encrypted Export & Import', () {
    test('Successfully exports and imports recovery data with matching master password', () async {
      final exportedBytes = await AccountRecoveryService.instance.exportEncryptedRecovery(
        masterPassword: testPassword,
        customData: sampleData,
      );

      expect(exportedBytes.length, greaterThan(60));
      // First 8 bytes are 'NXPREC01'
      expect(
        utf8.decode(exportedBytes.sublist(0, 8)),
        'NXPREC01',
      );

      final imported = await AccountRecoveryService.instance.importEncryptedRecovery(
        fileBytes: exportedBytes,
        masterPassword: testPassword,
      );

      expect(imported.accountId, sampleData.accountId);
      expect(imported.identityPrivateKey, sampleData.identityPrivateKey);
      expect(imported.serverUrl, sampleData.serverUrl);
      expect(imported.createdAt, sampleData.createdAt);
      expect(imported.version, 1);
    });

    test('Fails to import when wrong master password is supplied', () async {
      final exportedBytes = await AccountRecoveryService.instance.exportEncryptedRecovery(
        masterPassword: testPassword,
        customData: sampleData,
      );

      expect(
        () async => AccountRecoveryService.instance.importEncryptedRecovery(
          fileBytes: exportedBytes,
          masterPassword: testWrongPassword,
        ),
        throwsA(isA<RecoveryInvalidPasswordException>()),
      );
    });

    test('Rejects corrupted or tampered ciphertext with password/authentication exception', () async {
      final exportedBytes = await AccountRecoveryService.instance.exportEncryptedRecovery(
        masterPassword: testPassword,
        customData: sampleData,
      );

      // Flip a bit in the encrypted payload
      final tampered = Uint8List.fromList(exportedBytes);
      tampered[tampered.length - 10] ^= 0xFF;

      expect(
        () async => AccountRecoveryService.instance.importEncryptedRecovery(
          fileBytes: tampered,
          masterPassword: testPassword,
        ),
        throwsA(isA<RecoveryInvalidPasswordException>()),
      );
    });

    test('Rejects invalid magic header with RecoveryInvalidFormatException', () async {
      final exportedBytes = await AccountRecoveryService.instance.exportEncryptedRecovery(
        masterPassword: testPassword,
        customData: sampleData,
      );

      final badMagic = Uint8List.fromList(exportedBytes);
      badMagic[0] = 0x00; // Invalidate 'N'

      expect(
        () async => AccountRecoveryService.instance.importEncryptedRecovery(
          fileBytes: badMagic,
          masterPassword: testPassword,
        ),
        throwsA(isA<RecoveryInvalidFormatException>()),
      );
    });

    test('Rejects truncated files with RecoveryInvalidFormatException', () async {
      final shortBytes = Uint8List.fromList([1, 2, 3]);

      expect(
        () async => AccountRecoveryService.instance.importEncryptedRecovery(
          fileBytes: shortBytes,
          masterPassword: testPassword,
        ),
        throwsA(isA<RecoveryInvalidFormatException>()),
      );
    });

    test('Detects inner payload tampering if hash does not match decrypted data', () async {
      // Craft an encrypted envelope where the inner data hash does not match data
      final dataJson = jsonEncode(sampleData.toJson());
      final dataBytes = Uint8List.fromList(utf8.encode(dataJson));
      final fakeHash = Uint8List(32); // All zeros, mismatched!

      final innerBuffer = ByteData(4 + 32 + dataBytes.length);
      innerBuffer.setUint32(0, dataBytes.length, Endian.big);
      final innerBytes = innerBuffer.buffer.asUint8List();
      innerBytes.setRange(4, 36, fakeHash);
      innerBytes.setRange(36, 36 + dataBytes.length, dataBytes);

      final pbkdf2 = Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: AccountRecoveryService.pbkdf2Iterations,
        bits: 256,
      );
      final salt = Uint8List(16);
      final nonce = Uint8List(12);
      final derivedKey = await pbkdf2.deriveKey(
        secretKey: SecretKey(utf8.encode(testPassword)),
        nonce: salt,
      );
      final aesGcm = AesGcm.with256bits();
      final aad = Uint8List.fromList(utf8.encode('NexxPass/AccountRecovery/v${AccountRecoveryService.currentFormatVersion}'));
      final secretBox = await aesGcm.encrypt(
        innerBytes,
        secretKey: derivedKey,
        nonce: nonce,
        aad: aad,
      );

      final totalLen = 8 + 1 + 16 + 12 + secretBox.cipherText.length + secretBox.mac.bytes.length;
      final fileBytes = Uint8List(totalLen);
      var offset = 0;
      fileBytes.setRange(offset, offset + 8, AccountRecoveryService.magicBytes);
      offset += 8;
      fileBytes[offset] = AccountRecoveryService.currentFormatVersion;
      offset += 1;
      fileBytes.setRange(offset, offset + 16, salt);
      offset += 16;
      fileBytes.setRange(offset, offset + 12, nonce);
      offset += 12;
      fileBytes.setRange(offset, offset + secretBox.cipherText.length, secretBox.cipherText);
      offset += secretBox.cipherText.length;
      fileBytes.setRange(offset, offset + secretBox.mac.bytes.length, secretBox.mac.bytes);

      expect(
        () async => AccountRecoveryService.instance.importEncryptedRecovery(
          fileBytes: fileBytes,
          masterPassword: testPassword,
        ),
        throwsA(isA<RecoveryTamperedException>()),
      );
    });

    test('Successfully imports legacy Format Version 1 recovery backup (100k PBKDF2 iterations)', () async {
      final dataBytes = Uint8List.fromList(utf8.encode(jsonEncode(sampleData.toJson())));
      final dataHash = Uint8List.fromList(standard_crypto.sha256.convert(dataBytes).bytes);
      final innerBuffer = ByteData(4 + 32 + dataBytes.length);
      innerBuffer.setUint32(0, dataBytes.length, Endian.big);
      final innerBytes = innerBuffer.buffer.asUint8List();
      innerBytes.setRange(4, 36, dataHash);
      innerBytes.setRange(36, 36 + dataBytes.length, dataBytes);

      final pbkdf2 = Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: AccountRecoveryService.legacyPbkdf2Iterations,
        bits: 256,
      );
      final salt = Uint8List(16);
      final nonce = Uint8List(12);
      final derivedKey = await pbkdf2.deriveKey(
        secretKey: SecretKey(utf8.encode(testPassword)),
        nonce: salt,
      );
      final aesGcm = AesGcm.with256bits();
      final aad = Uint8List.fromList(utf8.encode('NexxPass/AccountRecovery/v1'));
      final secretBox = await aesGcm.encrypt(
        innerBytes,
        secretKey: derivedKey,
        nonce: nonce,
        aad: aad,
      );

      final totalLen = 8 + 1 + 16 + 12 + secretBox.cipherText.length + secretBox.mac.bytes.length;
      final fileBytes = Uint8List(totalLen);
      var offset = 0;
      fileBytes.setRange(offset, offset + 8, AccountRecoveryService.magicBytes);
      offset += 8;
      fileBytes[offset] = 1; // legacy format version 1
      offset += 1;
      fileBytes.setRange(offset, offset + 16, salt);
      offset += 16;
      fileBytes.setRange(offset, offset + 12, nonce);
      offset += 12;
      fileBytes.setRange(offset, offset + secretBox.cipherText.length, secretBox.cipherText);
      offset += secretBox.cipherText.length;
      fileBytes.setRange(offset, offset + secretBox.mac.bytes.length, secretBox.mac.bytes);

      final imported = await AccountRecoveryService.instance.importEncryptedRecovery(
        fileBytes: fileBytes,
        masterPassword: testPassword,
      );

      expect(imported.accountId, sampleData.accountId);
    });

    test('applyRecoveryData restores account credentials and initiates sync setup', () async {
      SettingsStore.syncAccountId = '';
      SettingsStore.syncIdentityPrivateKey = '';
      SettingsStore.syncEnabled = false;
      const oldDeviceId = 'old-device-session-uuid-1234';
      SettingsStore.syncDeviceId = oldDeviceId;

      final fakeClient = FakeSyncClient();
      await AccountRecoveryService.instance.applyRecoveryData(
        sampleData,
        syncClient: fakeClient,
      );

      expect(SettingsStore.syncAccountId, sampleData.accountId);
      expect(SettingsStore.syncIdentityPrivateKey, sampleData.identityPrivateKey);
      expect(SettingsStore.syncServerUrl, sampleData.serverUrl);
      expect(SettingsStore.syncEnabled, isTrue);
      expect(fakeClient.registerDeviceCalled, isTrue);
      // Ensures the recovery file is for account and a brand new device session was created
      expect(SettingsStore.syncDeviceId, isNotEmpty);
      expect(SettingsStore.syncDeviceId, isNot(equals(oldDeviceId)));
    });

    test('applyRecoveryData rolls back identity key and fails closed on vault key storage failure', () async {
      SettingsStore.syncAccountId = '';
      SettingsStore.syncIdentityPrivateKey = '';
      SettingsStore.syncVaultKey = '';
      SettingsStore.syncEnabled = false;

      final dataWithVaultKey = AccountRecoveryData(
        accountId: 'recovery-acc-test-id-12345678901234567890',
        identityPrivateKey: 'identity-key-sample-test-12345678901234567890',
        vaultKey: 'vault-key-sample-test-12345678901234567890',
        serverUrl: 'https://pass.nexxserve.dev',
        createdAt: 1793033541716,
      );

      // Simulate failure writing sync_vault_key
      SecureStorageService.simulateWriteFailureKeys.add('sync_vault_key');

      await expectLater(
        () => AccountRecoveryService.instance.applyRecoveryData(dataWithVaultKey),
        throwsA(isA<StateError>()),
      );

      // Verify complete rollback: no partial identity key or account ID is left behind
      expect(SettingsStore.syncAccountId, isEmpty);
      expect(SettingsStore.syncIdentityPrivateKey, isEmpty);
      expect(SettingsStore.syncVaultKey, isEmpty);
      expect(await SecureStorageService.instance.read('sync_identity_private_key'), isNull);
    });

    test('SyncCrypto.clearMemoryCaches zeroes identity seed and drops key pairs', () async {
      await SyncCrypto.instance.init();
      expect(SyncCrypto.instance.hasCachedKeys, isTrue);

      SyncCrypto.instance.clearMemoryCaches();
      // Verifies internal memory caches are dropped
      expect(SyncCrypto.instance.hasCachedKeys, isFalse);
    });
  });
}
