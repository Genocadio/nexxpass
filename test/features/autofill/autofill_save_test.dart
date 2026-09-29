import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_bridge.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService fakeVault;

  setUp(() {
    fakeVault = FakeVaultService(hasVault: true);
    VaultService.instance = fakeVault;
    registerAutofillBridgeHandler();
  });

  group('Autofill Save Credential Bridge Tests', () {
    test('rejects save when vault is locked', () async {
      // Vault is locked by default
      expect(fakeVault.isUnlocked(), isFalse);

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final response = await messenger.handlePlatformMessage(
        kAutofillBridgeChannel.name,
        kAutofillBridgeChannel.codec.encodeMethodCall(
          const MethodCall('saveCredential', {
            'title': 'Example',
            'username': 'user@example.com',
            'password': 'supersecretpassword',
            'url': 'https://example.com',
            'package': 'com.example.app',
          }),
        ),
        (ByteData? data) {},
      );

      final decoded =
          kAutofillBridgeChannel.codec.decodeEnvelope(response!) as Map;
      expect(decoded['success'], isFalse);
      expect(decoded['error'], contains('locked'));
    });

    test('creates new record when vault is unlocked and no duplicate exists',
        () async {
      await fakeVault.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
      expect(fakeVault.isUnlocked(), isTrue);

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final response = await messenger.handlePlatformMessage(
        kAutofillBridgeChannel.name,
        kAutofillBridgeChannel.codec.encodeMethodCall(
          const MethodCall('saveCredential', {
            'title': 'GitHub',
            'username': 'octocat',
            'password': 'github-password-456',
            'url': 'https://github.com',
            'package': 'com.github.android',
          }),
        ),
        (ByteData? data) {},
      );

      final decoded =
          kAutofillBridgeChannel.codec.decodeEnvelope(response!) as Map;
      expect(decoded['success'], isTrue);
      expect(decoded['updated'], isFalse);

      final records = await fakeVault.listRecords();
      expect(records.length, 1);
      expect(records.first.title, 'GitHub');
      expect(records.first.username, 'octocat');

      final saved = await fakeVault.getRecord(records.first.uuid);
      expect(saved.password, 'github-password-456');
      expect(saved.url, 'https://github.com');
    });

    test('updates existing record when username and title/domain match',
        () async {
      await fakeVault.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));

      // Add initial record
      await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'google.com',
          username: 'test@gmail.com',
          password: 'old-password-123',
          url: 'https://google.com',
          tags: ['web'],
        ),
      );

      expect((await fakeVault.listRecords()).length, 1);

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final response = await messenger.handlePlatformMessage(
        kAutofillBridgeChannel.name,
        kAutofillBridgeChannel.codec.encodeMethodCall(
          const MethodCall('saveCredential', {
            'title': 'google.com',
            'username': 'test@gmail.com',
            'password': 'new-updated-password-999',
            'url': 'https://google.com',
            'package': 'com.android.chrome',
          }),
        ),
        (ByteData? data) {},
      );

      final decoded =
          kAutofillBridgeChannel.codec.decodeEnvelope(response!) as Map;
      expect(decoded['success'], isTrue);
      expect(decoded['updated'], isTrue);

      final records = await fakeVault.listRecords();
      expect(records.length, 1);

      final updated = await fakeVault.getRecord(records.first.uuid);
      expect(updated.password, 'new-updated-password-999');
    });
  });
}
