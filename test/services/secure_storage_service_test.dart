import 'package:flutter_test/flutter_test.dart';

import 'dart:convert';

import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/secure_storage_service.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  List<int>? encryptedSecrets;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.simulateWriteFailure = false;
    SecureStorageService.simulateWriteFailureKeys.clear();
    await SecureStorageService.instance.clear();
    SettingsStore.resetSyncKeysForTesting();
    encryptedSecrets = null;
    SettingsStore.syncSecretsReadOverride = () async => encryptedSecrets;
    SettingsStore.syncSecretsWriteOverride = (bytes) async {
      encryptedSecrets = List<int>.from(bytes);
    };
  });

  tearDown(() {
    SecureStorageService.simulateWriteFailure = false;
    SecureStorageService.simulateWriteFailureKeys.clear();
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
  });

  group('SecureStorageService & vault-protected sync secrets', () {
    test(
      'Writes and reads secure keys via fallback in non-Android environment',
      () async {
        await SecureStorageService.instance.write(
          'test_key',
          'test_secret_value',
        );
        final readVal = await SecureStorageService.instance.read('test_key');
        expect(readVal, 'test_secret_value');

        await SecureStorageService.instance.delete('test_key');
        expect(await SecureStorageService.instance.read('test_key'), isNull);
      },
    );

    test(
      'SettingsStore does not load sync secrets before vault unlock',
      () async {
        SharedPreferences.setMockInitialValues({
          'sync_device_private_key': 'legacy_dev_key_abc',
          'sync_identity_private_key': 'legacy_id_key_xyz',
          'sync_vault_key': 'legacy_vault_key_123',
        });
        await SettingsStore.init();

        expect(SettingsStore.syncDevicePrivateKey, isEmpty);
        expect(SettingsStore.syncIdentityPrivateKey, isEmpty);
        expect(SettingsStore.syncVaultKey, isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('sync_device_private_key'), isTrue);
      },
    );

    test(
      'Migrates legacy keys into the vault secret envelope after unlock',
      () async {
        SharedPreferences.setMockInitialValues({
          'sync_device_private_key': 'legacy_dev_key_abc',
          'sync_identity_private_key': 'legacy_id_key_xyz',
          'sync_vault_key': 'legacy_vault_key_123',
        });
        await SettingsStore.init();
        await SettingsStore.loadSecureKeys();

        expect(SettingsStore.syncDevicePrivateKey, 'legacy_dev_key_abc');
        expect(SettingsStore.syncIdentityPrivateKey, 'legacy_id_key_xyz');
        expect(SettingsStore.syncVaultKey, 'legacy_vault_key_123');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('sync_device_private_key'), isFalse);
        expect(prefs.containsKey('sync_identity_private_key'), isFalse);
        expect(prefs.containsKey('sync_vault_key'), isFalse);
        expect(
          await SecureStorageService.instance.read('sync_vault_key'),
          isNull,
        );
        expect(jsonDecode(utf8.decode(encryptedSecrets!)), {
          'device_private_key': 'legacy_dev_key_abc',
          'identity_private_key': 'legacy_id_key_xyz',
          'vault_key': 'legacy_vault_key_123',
        });
      },
    );

    test(
      'SettingsStore setter persists to the encrypted vault envelope',
      () async {
        await SettingsStore.init();

        final ok = await SettingsStore.setSyncVaultKeySecure(
          'fresh_vault_key_secret',
        );
        expect(ok, isTrue);
        expect(SettingsStore.syncVaultKey, 'fresh_vault_key_secret');

        expect(
          jsonDecode(utf8.decode(encryptedSecrets!))['vault_key'],
          'fresh_vault_key_secret',
        );
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('sync_vault_key'), isFalse);
        expect(
          await SecureStorageService.instance.read('sync_vault_key'),
          isNull,
        );
      },
    );

    test(
      'SyncServerUrl strictly enforces HTTPS and rejects insecure HTTP URLs',
      () async {
        await SettingsStore.init();

        // Setting an HTTPS URL succeeds
        SettingsStore.syncServerUrl = 'https://custom-sync.example.com';
        expect(SettingsStore.syncServerUrl, 'https://custom-sync.example.com');

        // Setting an insecure remote HTTP URL is rejected and defaults to defaultSyncServerUrl
        SettingsStore.syncServerUrl = 'http://insecure-sync.example.com';
        expect(SettingsStore.syncServerUrl, SettingsStore.defaultSyncServerUrl);

        // Validation helper checks
        expect(SettingsStore.isAllowedSyncUrl('https://valid.com'), isTrue);
        expect(SettingsStore.isAllowedSyncUrl('http://insecure.com'), isFalse);
        expect(SettingsStore.isAllowedSyncUrl('ftp://insecure.com'), isFalse);
        expect(SettingsStore.isAllowedSyncUrl(''), isFalse);
      },
    );

    test(
      'Simulated secure write failure fails closed and sets sync error',
      () async {
        await SettingsStore.init();

        SettingsStore.syncSecretsWriteOverride = (_) async {
          throw StateError('simulated encrypted-vault write failure');
        };

        final ok = await SettingsStore.setSyncVaultKeySecure('secret_key_123');
        expect(ok, isFalse);
        expect(SettingsStore.syncVaultKey, isEmpty);
        expect(SyncEngine.instance.stateNotifier.value, SyncState.error);
      },
    );

    test(
      'Sensitive cache clearing wipes keys from memory and reloads on demand',
      () async {
        await SettingsStore.init();

        final ok = await SettingsStore.setSyncVaultKeySecure(
          'persisted_vault_key',
        );
        expect(ok, isTrue);
        expect(SettingsStore.syncVaultKey, 'persisted_vault_key');

        // Clear memory caches (e.g. on vault lock)
        SettingsStore.clearSensitiveCaches();
        expect(SettingsStore.syncVaultKey, isEmpty);

        // Reload from the DEK-encrypted vault envelope (after vault unlock)
        await SettingsStore.loadSecureKeys();
        expect(SettingsStore.syncVaultKey, 'persisted_vault_key');
      },
    );
  });
}
