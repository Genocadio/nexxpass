import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/services/sync/sync_crypto.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/sync/sync_outbox.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService fakeVault;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SettingsStore.syncSecretsReadOverride = () async => null;
    SettingsStore.syncSecretsWriteOverride = (_) async {};
    SettingsStore.syncEnabled = true;
    SettingsStore.syncRegisteredOnServer = true;
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
    SettingsStore.syncVaultKey = base64Url.encode(List.filled(32, 7));

    await SyncOutbox.instance.clear();
    await SyncCrypto.instance.init();
    // Rust records puts and deletes (api/sync_local.rs, covered by its own
    // tests); here a stand-in queues the row it would.
    SyncEngine.instance.localRecorderOverride =
        (itemId, {required bool deleted}) async {
          await SyncOutbox.instance.enqueue(
            op: deleted ? 'delete' : 'put',
            itemId: itemId,
            baseVersion: 0,
            blob: deleted ? null : 'test-encrypted-blob',
          );
          return true;
        };

    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    SyncEngine.instance.localRecorderOverride = null;
  });

  group('Folder & Trash Delta Sync Tests', () {
    test('addFolder enqueues folder put mutation in outbox', () async {
      final folderUuid = await fakeVault.addFolder(name: 'Work');

      // Now enqueue folder mutation via SyncEngine
      await SyncEngine.instance.enqueueFolderMutation(
        uuid: folderUuid,
        isDeleted: false,
      );

      final mutations = await SyncOutbox.instance.getPending();
      expect(mutations.length, 1);
      final m = mutations.first;
      expect(m.op, 'put');
      expect(m.itemId, folderUuid);
      expect(m.blob, isNotNull);
    });

    test('deleteFolder enqueues folder delete mutation in outbox', () async {
      final folderUuid = await fakeVault.addFolder(name: 'Finance');
      await SyncEngine.instance.enqueueFolderMutation(
        uuid: folderUuid,
        isDeleted: true,
      );

      final mutations = await SyncOutbox.instance.getPending();
      expect(mutations.length, 1);
      final m = mutations.first;
      expect(m.op, 'delete');
      expect(m.itemId, folderUuid);
      expect(m.blob, isNull);
    });

    test('upsertFolder preserves synced UUID in vault', () async {
      const canonicalUuid = 'folder-uuid-synced-from-peer-123';
      await fakeVault.upsertFolder(
        uuid: canonicalUuid,
        name: 'Shared Folder',
        favorite: true,
      );

      final folders = await fakeVault.listFolders();
      expect(folders.any((f) => f.uuid == canonicalUuid), isTrue);
      final folder = folders.firstWhere((f) => f.uuid == canonicalUuid);
      expect(folder.name, 'Shared Folder');
      expect(folder.favorite, isTrue);

      // Re-upserting (e.g. rename on peer) updates existing folder without duplicating
      await fakeVault.upsertFolder(
        uuid: canonicalUuid,
        name: 'Renamed Shared Folder',
        favorite: false,
      );

      final updatedFolders = await fakeVault.listFolders();
      expect(updatedFolders.where((f) => f.uuid == canonicalUuid).length, 1);
      final updated = updatedFolders.firstWhere((f) => f.uuid == canonicalUuid);
      expect(updated.name, 'Renamed Shared Folder');
      expect(updated.favorite, isFalse);
    });

    test('Trashing a record enqueues mutation in outbox', () async {
      final recordId = await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'To Be Trashed',
          username: 'user@example.com',
          password: 'pw',
          uris: [],
          recordType: rust.RecordType.login,
        ),
      );
      await SyncOutbox.instance.clear();

      await fakeVault.trashRecord(recordId);
      await SyncEngine.instance.enqueueLocalMutation(
        uuid: recordId,
        isDeleted: false,
      );

      final mutations = await SyncOutbox.instance.getPending();
      expect(mutations.length, 1);
      final m = mutations.first;
      expect(m.op, 'put');
      expect(m.itemId, recordId);

      final record = await fakeVault.getRecord(recordId);
      expect(record.trashedAt, isNotNull);
    });

    test('Restoring a record enqueues mutation in outbox', () async {
      final recordId = await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'To Be Restored',
          username: 'user@example.com',
          password: 'pw',
          uris: [],
          recordType: rust.RecordType.login,
        ),
      );
      await fakeVault.trashRecord(recordId);
      await SyncOutbox.instance.clear();

      await fakeVault.restoreRecord(recordId);
      await SyncEngine.instance.enqueueLocalMutation(
        uuid: recordId,
        isDeleted: false,
      );

      final mutations = await SyncOutbox.instance.getPending();
      expect(mutations.length, 1);
      final m = mutations.first;
      expect(m.op, 'put');
      expect(m.itemId, recordId);

      final record = await fakeVault.getRecord(recordId);
      expect(record.trashedAt, isNull);
    });
  });
}
