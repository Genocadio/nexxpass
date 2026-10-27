import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/secure_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SecureStorageService.instance.clear();
    SettingsStore.resetSyncKeysForTesting();
  });

  group('SecureStorageService & Keystore Migration', () {
    test('Writes and reads secure keys via fallback in non-Android environment', () async {
      await SecureStorageService.instance.write('test_key', 'test_secret_value');
      final readVal = await SecureStorageService.instance.read('test_key');
      expect(readVal, 'test_secret_value');

      await SecureStorageService.instance.delete('test_key');
      expect(await SecureStorageService.instance.read('test_key'), isNull);
    });

    test('SettingsStore auto-migrates legacy plaintext seeds to Keystore and deletes them from prefs', () async {
      // Simulate legacy app state where keys were in plaintext SharedPreferences
      SharedPreferences.setMockInitialValues({
        'sync_device_private_key': 'legacy_dev_key_abc',
        'sync_identity_private_key': 'legacy_id_key_xyz',
        'sync_vault_key': 'legacy_vault_key_123',
      });

      // Initialize SettingsStore
      await SettingsStore.init();

      // In-memory getters should reflect the values
      expect(SettingsStore.syncDevicePrivateKey, 'legacy_dev_key_abc');
      expect(SettingsStore.syncIdentityPrivateKey, 'legacy_id_key_xyz');
      expect(SettingsStore.syncVaultKey, 'legacy_vault_key_123');

      // The keys should now be in SecureStorageService
      expect(await SecureStorageService.instance.read('sync_device_private_key'), 'legacy_dev_key_abc');
      expect(await SecureStorageService.instance.read('sync_identity_private_key'), 'legacy_id_key_xyz');
      expect(await SecureStorageService.instance.read('sync_vault_key'), 'legacy_vault_key_123');

      // Plaintext SharedPreferences must have had them purged!
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('sync_device_private_key'), isFalse);
      expect(prefs.containsKey('sync_identity_private_key'), isFalse);
      expect(prefs.containsKey('sync_vault_key'), isFalse);
    });

    test('SettingsStore setter persists to secure storage and never writes to plaintext prefs', () async {
      await SettingsStore.init();

      SettingsStore.syncVaultKey = 'fresh_vault_key_secret';
      expect(SettingsStore.syncVaultKey, 'fresh_vault_key_secret');

      // Read from secure storage directly
      expect(await SecureStorageService.instance.read('sync_vault_key'), 'fresh_vault_key_secret');

      // Ensure SharedPreferences does not hold it
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('sync_vault_key'), isFalse);
    });
  });
}
