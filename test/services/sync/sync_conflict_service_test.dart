import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/errors/vault_errors.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/services/sync/sync_conflict_service.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService fakeVault;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SyncConflictStore.instance.init();

    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
  });

  group('SyncConflictStore Tests', () {
    test('Records conflict and notifies listeners', () async {
      expect(SyncConflictStore.instance.activeConflicts, isEmpty);

      await SyncConflictStore.instance.recordConflict(
        originalUuid: 'rec-1',
        originalTitle: 'GitHub',
        conflictedCopyUuid: 'rec-1-copy',
        remoteVersion: 2,
      );

      expect(SyncConflictStore.instance.hasConflict('rec-1'), isTrue);
      final conflict = SyncConflictStore.instance.getConflict('rec-1');
      expect(conflict, isNotNull);
      expect(conflict!.originalTitle, 'GitHub');
      expect(conflict.conflictedCopyUuid, 'rec-1-copy');
      expect(conflict.remoteVersion, 2);
      expect(SyncConflictStore.instance.activeConflicts.length, 1);
    });

    test('Dismisses conflict cleanly', () async {
      await SyncConflictStore.instance.recordConflict(
        originalUuid: 'rec-1',
        originalTitle: 'GitHub',
        conflictedCopyUuid: 'rec-1-copy',
        remoteVersion: 2,
      );
      expect(SyncConflictStore.instance.hasConflict('rec-1'), isTrue);

      await SyncConflictStore.instance.dismissConflict('rec-1');
      expect(SyncConflictStore.instance.hasConflict('rec-1'), isFalse);
      expect(SyncConflictStore.instance.activeConflicts, isEmpty);
    });

    test(
      'resolveKeepCurrent deletes conflicted copy and dismisses conflict',
      () async {
        final origId = await fakeVault.addRecord(
          const rust.NewRecord(
            title: 'Email',
            username: 'user@mail.com',
            password: 'pw1',
            uris: [],
            recordType: rust.RecordType.login,
          ),
        );
        final copyId = await fakeVault.addRecord(
          const rust.NewRecord(
            title: 'Email (Conflicted Copy)',
            username: 'user@mail.com',
            password: 'pw2',
            uris: [],
            recordType: rust.RecordType.login,
          ),
        );

        await SyncConflictStore.instance.recordConflict(
          originalUuid: origId,
          originalTitle: 'Email',
          conflictedCopyUuid: copyId,
          remoteVersion: 3,
        );

        final conflict = SyncConflictStore.instance.getConflict(origId)!;
        await SyncConflictStore.instance.resolveKeepCurrent(conflict);

        expect(SyncConflictStore.instance.hasConflict(origId), isFalse);
        // Original still exists
        final orig = await fakeVault.getRecord(origId);
        expect(orig.title, 'Email');
        // Conflicted copy deleted
        expect(
          () => fakeVault.getRecord(copyId),
          throwsA(isA<RecordNotFoundError>()),
        );
      },
    );

    test('resolveKeepConflicted applies copy fields to original, deletes copy, and dismisses', () async {
      final origId = await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'Email',
          username: 'old@mail.com',
          password: 'pw1',
          notes: 'Old notes',
          uris: [],
          recordType: rust.RecordType.login,
        ),
      );
      final copyId = await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'Email (Conflicted Copy)',
          username: 'new@mail.com',
          password: 'pw2',
          notes: 'New notes from offline edit',
          uris: [],
          recordType: rust.RecordType.login,
        ),
      );

      await SyncConflictStore.instance.recordConflict(
        originalUuid: origId,
        originalTitle: 'Email',
        conflictedCopyUuid: copyId,
        remoteVersion: 3,
      );

      final conflict = SyncConflictStore.instance.getConflict(origId)!;
      await SyncConflictStore.instance.resolveKeepConflicted(conflict);

      expect(SyncConflictStore.instance.hasConflict(origId), isFalse);
      // Original record was updated with the copy's content
      final orig = await fakeVault.getRecord(origId);
      expect(orig.title, 'Email');
      expect(orig.username, 'new@mail.com');
      expect(orig.password, 'pw2');
      expect(orig.notes, 'New notes from offline edit');
      // Conflicted copy was deleted
      expect(
        () => fakeVault.getRecord(copyId),
        throwsA(isA<RecordNotFoundError>()),
      );
    });

    test('resolveKeepBoth keeps both records in vault and dismisses conflict banner', () async {
      final origId = await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'Notes',
          username: 'user1',
          password: 'pw1',
          uris: [],
          recordType: rust.RecordType.login,
        ),
      );
      final copyId = await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'Notes (Conflicted Copy)',
          username: 'user1',
          password: 'pw1',
          uris: [],
          recordType: rust.RecordType.login,
        ),
      );

      await SyncConflictStore.instance.recordConflict(
        originalUuid: origId,
        originalTitle: 'Notes',
        conflictedCopyUuid: copyId,
        remoteVersion: 2,
      );

      final conflict = SyncConflictStore.instance.getConflict(origId)!;
      await SyncConflictStore.instance.resolveKeepBoth(conflict);

      expect(SyncConflictStore.instance.hasConflict(origId), isFalse);
      // Both still exist
      final orig = await fakeVault.getRecord(origId);
      final copy = await fakeVault.getRecord(copyId);
      expect(orig.title, 'Notes');
      expect(copy.title, 'Notes (Conflicted Copy)');
    });
  });
}
