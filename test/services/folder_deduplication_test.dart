import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/sync/sync_folder_dedup.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/vault_service_fake.dart';

void main() {
  group('planFolderDeduplication', () {
    test(
      'merges 3 duplicate root folders deterministically (synced first, then smallest UUID)',
      () {
        final plan = planFolderDeduplication(
          const [
            FolderDedupEntry(uuid: '0000-unsynced', name: 'Personal'),
            FolderDedupEntry(
              uuid: '5555-synced',
              name: ' personal ',
              favorite: true,
            ),
            FolderDedupEntry(uuid: '2222-synced', name: 'PERSONAL'),
          ],
          syncedUuids: const {'5555-synced', '2222-synced'},
        );

        expect(plan.hasChanges, isTrue);
        expect(plan.mergedToCanonical, {
          '0000-unsynced': '2222-synced',
          '5555-synced': '2222-synced',
        });
        expect(plan.promoteFavoriteUuids, {'2222-synced'});
        expect(plan.deleteUuids, ['0000-unsynced', '5555-synced']);
      },
    );

    test('does not merge folders with the same name under different parents', () {
      final plan = planFolderDeduplication(const [
        FolderDedupEntry(uuid: 'root-work', name: 'Work'),
        FolderDedupEntry(uuid: 'root-personal', name: 'Personal'),
        FolderDedupEntry(
          uuid: 'child-1',
          name: 'Finance',
          parentUuid: 'root-work',
        ),
        FolderDedupEntry(
          uuid: 'child-2',
          name: 'Finance',
          parentUuid: 'root-personal',
        ),
      ]);

      expect(plan.hasChanges, isFalse);
      expect(plan.deleteUuids, isEmpty);
      expect(plan.reparentFolders, isEmpty);
    });

    test(
      'cascades child merges and reparents unique children when parent duplicates merge',
      () {
        final plan = planFolderDeduplication(const [
          FolderDedupEntry(uuid: 'p-1', name: 'Personal'),
          FolderDedupEntry(uuid: 'p-2', name: 'Personal'),
          FolderDedupEntry(
            uuid: 'c-fin-2',
            name: 'Finance',
            parentUuid: 'p-2',
          ),
          FolderDedupEntry(
            uuid: 'c-fin-1',
            name: 'finance',
            parentUuid: 'p-1',
          ),
          FolderDedupEntry(
            uuid: 'c-travel',
            name: 'Travel',
            parentUuid: 'p-2',
          ),
        ]);

        expect(plan.hasChanges, isTrue);
        expect(plan.mergedToCanonical, {
          'p-2': 'p-1',
          'c-fin-2': 'c-fin-1',
        });
        expect(plan.reparentFolders, {'c-travel': 'p-1'});
        // Deepest duplicates are deleted first.
        expect(plan.deleteUuids, ['c-fin-2', 'p-2']);
      },
    );
  });

  group('SyncEngine.deduplicateFolders', () {
    late VaultService originalVault;
    late FakeVaultService fakeVault;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await SettingsStore.init();
      SettingsStore.syncEnabled = false;

      originalVault = VaultService.instance;
      fakeVault = FakeVaultService();
      VaultService.instance = fakeVault;
      await fakeVault.createVault(Uint8List.fromList('master-pass'.codeUnits));
      await fakeVault.unlockVault(Uint8List.fromList('master-pass'.codeUnits));
    });

    tearDown(() {
      VaultService.instance = originalVault;
    });

    test(
      'heals 3 duplicate Personal folders, preserves all live records and child folders, and is idempotent',
      () async {
        // Seed 3 duplicate root "Personal" folders + nested children.
        await fakeVault.upsertFolder(uuid: 'p-b', name: 'Personal');
        await fakeVault.upsertFolder(uuid: 'p-a', name: 'Personal');
        await fakeVault.upsertFolder(
          uuid: 'p-c',
          name: ' personal ',
          favorite: true,
        );
        await fakeVault.upsertFolder(
          uuid: 'child-travel',
          name: 'Travel',
          parentUuid: 'p-b',
        );
        await fakeVault.upsertFolder(
          uuid: 'child-fin-1',
          name: 'Finance',
          parentUuid: 'p-b',
        );
        await fakeVault.upsertFolder(
          uuid: 'child-fin-2',
          name: 'Finance',
          parentUuid: 'p-c',
        );

        final recA = await fakeVault.addRecord(
          const rust.NewRecord(
            title: 'In A',
            username: 'a@example.com',
            password: 'pwA',
            uris: [],
            recordType: rust.RecordType.login,
            folderUuid: 'p-a',
          ),
        );
        final recB = await fakeVault.addRecord(
          const rust.NewRecord(
            title: 'In B',
            username: 'b@example.com',
            password: 'pwB',
            uris: [],
            recordType: rust.RecordType.login,
            folderUuid: 'p-b',
          ),
        );
        final recC = await fakeVault.addRecord(
          const rust.NewRecord(
            title: 'In C',
            username: 'c@example.com',
            password: 'pwC',
            uris: [],
            recordType: rust.RecordType.login,
            folderUuid: 'p-c',
          ),
        );
        final recFin2 = await fakeVault.addRecord(
          const rust.NewRecord(
            title: 'In Finance 2',
            username: 'f2@example.com',
            password: 'pwF2',
            uris: [],
            recordType: rust.RecordType.login,
            folderUuid: 'child-fin-2',
          ),
        );

        final deletedCount = await SyncEngine.instance.deduplicateFolders(
          force: true,
        );
        expect(deletedCount, 3); // p-b, p-c, child-fin-2

        final folders = await fakeVault.listFolders();
        expect(
          folders.map((f) => f.uuid).toSet(),
          {'p-a', 'child-travel', 'child-fin-1'},
        );

        final personal = folders.firstWhere((f) => f.uuid == 'p-a');
        expect(personal.favorite, isTrue);

        final travel = folders.firstWhere((f) => f.uuid == 'child-travel');
        expect(travel.parentUuid, 'p-a');

        final finance = folders.firstWhere((f) => f.uuid == 'child-fin-1');
        expect(finance.parentUuid, 'p-a');

        // Zero records trashed; all 4 records live and filed in surviving folders.
        expect(await fakeVault.listTrashedRecords(), isEmpty);
        expect((await fakeVault.getRecord(recA)).folderUuid, 'p-a');
        expect((await fakeVault.getRecord(recB)).folderUuid, 'p-a');
        expect((await fakeVault.getRecord(recC)).folderUuid, 'p-a');
        expect((await fakeVault.getRecord(recFin2)).folderUuid, 'child-fin-1');

        // Second run is a clean no-op.
        expect(
          await SyncEngine.instance.deduplicateFolders(force: true),
          0,
        );
      },
    );
  });
}
