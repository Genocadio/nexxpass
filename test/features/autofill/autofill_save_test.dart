import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_bridge.dart';
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService fakeVault;
  late FakeAutofillPlatformService fakePlatform;

  Future<Map> sendSave(Map<String, Object?> args) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final response = await messenger.handlePlatformMessage(
      kAutofillBridgeChannel.name,
      kAutofillBridgeChannel.codec.encodeMethodCall(
        MethodCall('saveCredential', args),
      ),
      (ByteData? data) {},
    );
    return kAutofillBridgeChannel.codec.decodeEnvelope(response!) as Map;
  }

  setUp(() {
    fakeVault = FakeVaultService(hasVault: true);
    VaultService.instance = fakeVault;
    fakePlatform = FakeAutofillPlatformService();
    AutofillPlatformService.instance = fakePlatform;
    registerAutofillBridgeHandler();
  });

  tearDown(() {
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  group('Autofill Save Credential Bridge Tests', () {
    test('rejects save when vault is locked', () async {
      // Vault is locked by default
      expect(fakeVault.isUnlocked(), isFalse);

      final decoded = await sendSave({
        'title': 'Example',
        'username': 'user@example.com',
        'password': 'supersecretpassword',
        'url': 'https://example.com',
        'package': 'com.example.app',
      });

      expect(decoded['success'], isFalse);
      expect(decoded['error'], contains('locked'));
    });

    test('creates new record when vault is unlocked and no duplicate exists',
        () async {
      await fakeVault.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
      expect(fakeVault.isUnlocked(), isTrue);

      final decoded = await sendSave({
        'title': 'GitHub',
        'username': 'octocat',
        'password': 'github-password-456',
        'url': 'https://github.com',
        'package': 'com.github.android',
      });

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

    test(
        'same-site duplicate is reported for confirmation, not written until confirmed',
        () async {
      await fakeVault.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));

      // Add initial record
      await fakeVault.addRecord(
        rust.NewRecord(
          title: 'google.com',
          username: 'test@gmail.com',
          password: 'old-password-123',
          url: 'https://google.com',
          tags: ['web'],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],),
      );
      expect((await fakeVault.listRecords()).length, 1);

      final capture = {
        'title': 'google.com',
        'username': 'test@gmail.com',
        'password': 'new-updated-password-999',
        'url': 'https://google.com',
        'package': 'com.android.chrome',
      };

      // First attempt: the bridge must refuse to write and ask for a decision.
      final conflict = await sendSave(capture);
      expect(conflict['success'], isFalse);
      expect(conflict['needsConfirmation'], isTrue);

      final existing = conflict['existing'] as Map;
      expect(existing['title'], 'google.com');
      expect(existing['username'], 'test@gmail.com');
      expect(existing['uuid'], isNotEmpty);

      final echoed = conflict['capture'] as Map;
      expect(echoed['password'], 'new-updated-password-999');

      // Nothing was written yet.
      final untouched = await fakeVault.listRecords();
      expect(untouched.length, 1);
      expect(
        (await fakeVault.getRecord(untouched.first.uuid)).password,
        'old-password-123',
      );

      // Confirmed "update": overwrites the record in place.
      final updated = await sendSave({...capture, 'action': 'update'});
      expect(updated['success'], isTrue);
      expect(updated['updated'], isTrue);

      final records = await fakeVault.listRecords();
      expect(records.length, 1);
      final saved = await fakeVault.getRecord(records.first.uuid);
      expect(saved.password, 'new-updated-password-999');
      expect(saved.title, 'google.com');
      expect(saved.url, 'https://google.com');
    });

    test('"save as new" keeps both the original and the captured record',
        () async {
      await fakeVault.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));

      await fakeVault.addRecord(
        rust.NewRecord(
          title: 'google.com',
          username: 'test@gmail.com',
          password: 'old-password-123',
          url: 'https://google.com',
          tags: ['web'],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],),
      );

      final capture = {
        'title': 'google.com',
        'username': 'test@gmail.com',
        'password': 'rotated-password-456',
        'url': 'https://google.com',
        'package': 'com.android.chrome',
      };

      final conflict = await sendSave(capture);
      expect(conflict['needsConfirmation'], isTrue);

      final created = await sendSave({...capture, 'action': 'new'});
      expect(created['success'], isTrue);
      expect(created['updated'], isFalse);

      final records = await fakeVault.listRecords();
      expect(records.length, 2);

      final original = await fakeVault.getRecord(records.first.uuid);
      expect(original.password, 'old-password-123');
    });

    test(
        'pending drain reports conflicts without writing, resolveAutofillSave confirms them',
        () async {
      await fakeVault.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));

      await fakeVault.addRecord(
        rust.NewRecord(
          title: 'google.com',
          username: 'test@gmail.com',
          password: 'old-password-123',
          url: 'https://google.com',
          tags: ['web'],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],),
      );

      // Queue a capture taken while the vault was locked.
      fakePlatform.pendingSaves.add(
        jsonEncode({
          'title': 'google.com',
          'username': 'test@gmail.com',
          'password': 'drained-password-789',
          'url': 'https://google.com',
          'package': 'com.android.chrome',
          'timestamp': 0,
        }),
      );

      final pending = await processPendingAutofillSaves();
      expect(pending.savedCount, 0);
      expect(pending.conflicts, hasLength(1));

      final conflict = pending.conflicts.first;
      expect(conflict.existing['title'], 'google.com');
      expect(conflict.capture['password'], 'drained-password-789');

      // The drain must not have written anything on its own.
      final records = await fakeVault.listRecords();
      expect(records.length, 1);
      expect(
        (await fakeVault.getRecord(records.first.uuid)).password,
        'old-password-123',
      );

      // The UI confirms the update in place.
      final result =
          await resolveAutofillSave(conflict.capture, action: 'update');
      expect(result['success'], isTrue);
      expect(result['updated'], isTrue);

      final after = await fakeVault.listRecords();
      expect(after.length, 1);
      expect(
        (await fakeVault.getRecord(after.first.uuid)).password,
        'drained-password-789',
      );
    });

    test('drain writes non-conflicting captures immediately', () async {
      await fakeVault.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));

      fakePlatform.pendingSaves.add(
        jsonEncode({
          'title': 'GitHub',
          'username': 'octocat',
          'password': 'fresh-password',
          'url': 'https://github.com',
          'package': 'com.github.android',
          'timestamp': 0,
        }),
      );

      final pending = await processPendingAutofillSaves();
      expect(pending.savedCount, 1);
      expect(pending.conflicts, isEmpty);

      final records = await fakeVault.listRecords();
      expect(records.length, 1);
      expect(records.first.title, 'GitHub');
    });
  });
}
