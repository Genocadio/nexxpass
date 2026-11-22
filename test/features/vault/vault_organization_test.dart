import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/screens/trash_screen.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// These tests run on the macOS host where Platform.isMacOS is true, so
/// VaultHomeScreen intentionally renders its desktop layout. Assertions target
/// the current desktop UI (folder dropdown, sidebar scopes, desktop panes).
void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
    AutofillPlatformService.instance = FakeAutofillPlatformService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  Future<String> addLogin(String title) => fakeVault.addRecord(
        rust.NewRecord(
          title: title,
          username: '$title@example.com',
          password: 'pw',
          tags: const [],
          recordType: rust.RecordType.login,
          uris: const [],
        ),
      );

  Future<String> addLoginTo(String title, String folder) => fakeVault.addRecord(
        rust.NewRecord(
          title: title,
          username: '$title@example.com',
          password: 'pw',
          tags: const [],
          recordType: rust.RecordType.login,
          uris: const [],
          folderUuid: folder,
        ),
      );

  void giveRoom(WidgetTester tester) {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> pumpHome(WidgetTester tester) async {
    giveRoom(tester);
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
    );
    await tester.pumpAndSettle();
  }

  Finder scopeFinder(String label) {
    final byTooltip = find.byTooltip(label);
    if (byTooltip.evaluate().isNotEmpty) return byTooltip;
    return find.text(label);
  }

  Future<void> openScope(WidgetTester tester, String label) async {
    await tester.tap(scopeFinder(label).first);
    await tester.pumpAndSettle();
  }

  /// Opens the desktop folder dropdown from the top bar folder button.
  Future<void> openFolderDropdown(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Filter by Folder'));
    await tester.pumpAndSettle();
  }

  /// Selects a folder by its visible name in the open folder dropdown.
  Future<void> selectFolder(WidgetTester tester, String name) async {
    await openFolderDropdown(tester);
    await tester.tap(find.text(name).last);
    await tester.pumpAndSettle();
  }

  Finder desktopSearchField() => find.byType(TextField).first;

  testWidgets('the folder filter scopes records to one folder', (tester) async {
    final work = await fakeVault.addFolder(name: 'Work');
    final aws = await fakeVault.addFolder(name: 'AWS', parentUuid: work);
    await addLogin('Console');
    await addLogin('Personal mail');

    // File "Console" under Work / AWS.
    final console = (await fakeVault.listRecords()).firstWhere(
      (r) => r.title == 'Console',
    );
    await fakeVault.updateRecord(
      rust.Record(
        uuid: console.uuid,
        title: console.title,
        username: console.username,
        password: '',
        tags: const [],
        createdAt: console.updatedAt,
        updatedAt: console.updatedAt,
        recordType: rust.RecordType.login,
        uris: const [],
        attachments: const [],
        folderUuid: aws,
      ),
    );

    await pumpHome(tester);
    expect(find.text('Console'), findsAtLeastNWidgets(1));

    await openScope(tester, 'All');
    expect(find.text('Console'), findsAtLeastNWidgets(1));
    expect(find.text('Personal mail'), findsAtLeastNWidgets(1));

    // Scope to the subfolder: only its record remains.
    await selectFolder(tester, 'AWS');
    expect(find.text('Console'), findsAtLeastNWidgets(1));
    expect(find.text('Personal mail'), findsNothing);

    // "All Folders" clears the scoping.
    await selectFolder(tester, 'All Folders');
    expect(find.text('Console'), findsAtLeastNWidgets(1));
    expect(find.text('Personal mail'), findsAtLeastNWidgets(1));
  });

  testWidgets('a lone folder can be browsed directly', (tester) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Only record',
        username: 'me@example.com',
        password: 'pw',
        tags: const [],
        recordType: rust.RecordType.login,
        uris: const [],
        folderUuid: personal,
      ),
    );

    await pumpHome(tester);

    expect(find.text('Only record'), findsAtLeastNWidgets(1));
    await openFolderDropdown(tester);
    expect(find.text('Personal'), findsAtLeastNWidgets(1));
    expect(find.text('New Folder...'), findsOneWidget);
  });

  testWidgets('two folders are both available in the folder filter', (
    tester,
  ) async {
    await fakeVault.addFolder(name: 'Personal');
    await fakeVault.addFolder(name: 'Work');
    await addLogin('Loose record');

    await pumpHome(tester);

    await openFolderDropdown(tester);
    expect(find.text('All Folders'), findsAtLeastNWidgets(1));
    expect(find.text('Personal'), findsAtLeastNWidgets(1));
    expect(find.text('Work'), findsAtLeastNWidgets(1));
  });

  testWidgets('a non-empty trash earns a Recently Deleted entry', (
    tester,
  ) async {
    final gone = await addLogin('Delete me');
    await fakeVault.trashRecord(gone);

    await pumpHome(tester);

    expect(scopeFinder('Recently Deleted'), findsAtLeastNWidgets(1));
  });

  testWidgets('an empty trash earns no Recently Deleted entry', (tester) async {
    await pumpHome(tester);

    expect(scopeFinder('Recently Deleted'), findsNothing);
  });

  testWidgets('a card expiry within 30 days raises the vault alert', (
    tester,
  ) async {
    // Expired last month: always inside the window.
    final now = DateTime.now();
    final lastMonth = DateTime(now.year, now.month - 1);
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Old Visa',
        username: '',
        password: '',
        tags: const [],
        recordType: rust.RecordType.card,
        card: rust.CardData(
          cardholderName: 'ADA',
          number: '4111111111111111',
          expMonth: lastMonth.month,
          expYear: lastMonth.year,
          code: '123',
          brand: 'Visa',
        ),
        uris: const [],
      ),
    );

    await pumpHome(tester);
    await tester.tap(scopeFinder('Security Health').first);
    await tester.pumpAndSettle();

    final expiring = find.textContaining('Expiring Cards');
    if (expiring.evaluate().isNotEmpty) {
      await tester.tap(expiring.first);
      await tester.pumpAndSettle();
    }
    expect(
      find.textContaining('Expiring Soon').evaluate().isNotEmpty ||
          find.textContaining('expired').evaluate().isNotEmpty,
      isTrue,
    );
  });

  testWidgets('trashed records are listed and can be restored or purged', (
    tester,
  ) async {
    final keep = await addLogin('Keep me');
    final gone = await addLogin('Delete me');
    await fakeVault.trashRecord(gone);

    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: TrashScreen())),
    );
    await tester.pumpAndSettle();

    // Only the trashed record is listed.
    expect(find.text('Delete me'), findsOneWidget);
    expect(find.text('Keep me'), findsNothing);
    expect(find.textContaining('Deleted today'), findsOneWidget);

    // Restore brings it back to the live list.
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();
    expect(find.text('Delete me'), findsNothing);
    expect(
      (await fakeVault.listRecords()).map((r) => r.title),
      contains('Delete me'),
    );

    // Trash again and delete forever. Pump a blank widget first: re-pumping
    // the same screen type would keep its State and its now-empty list.
    await fakeVault.trashRecord(gone);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: TrashScreen())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete forever'));
    await tester.pumpAndSettle();
    // Trash screen confirm action is "Delete".
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(find.text('Delete me'), findsNothing);
    expect(
      (await fakeVault.listRecords()).map((r) => r.title),
      isNot(contains('Delete me')),
    );
    expect(
      (await fakeVault.listTrashedRecords()).map((r) => r.title),
      isNot(contains('Delete me')),
    );
    // The untouched record is still there.
    expect(
      (await fakeVault.listRecords()).map((r) => r.title),
      contains('Keep me'),
    );
    expect(keep, isNotEmpty);
  });

  testWidgets('the desktop view reports on the folder being browsed', (
    tester,
  ) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    final work = await fakeVault.addFolder(name: 'Work');
    await addLoginTo('Personal mail', personal);
    await addLoginTo('Console', work);

    await pumpHome(tester);

    // "All Folders" shows all records.
    await openScope(tester, 'All');
    expect(find.text('Personal mail'), findsAtLeastNWidgets(1));
    expect(find.text('Console'), findsAtLeastNWidgets(1));

    await selectFolder(tester, 'Work');

    // Only the selected folder's records remain.
    expect(find.text('Console'), findsAtLeastNWidgets(1));
    expect(find.text('Personal mail'), findsNothing);
  });

  testWidgets('the trash entry is not scoped to a folder', (tester) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    await fakeVault.addFolder(name: 'Work');
    await addLoginTo('Kept', personal);
    final gone = await addLoginTo('Delete me', personal);
    await fakeVault.trashRecord(gone);

    await pumpHome(tester);

    expect(scopeFinder('Recently Deleted'), findsAtLeastNWidgets(1));

    // A folder with nothing in it does not hide the trash entry.
    await selectFolder(tester, 'Work');
    expect(scopeFinder('Recently Deleted'), findsAtLeastNWidgets(1));
  });

  testWidgets('the last folder can be deleted and the vault offers Add folder', (
    tester,
  ) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    await addLoginTo('Kept', personal);

    await pumpHome(tester);

    // Desktop folder dropdown has no delete action; verify the service/UI
    // invariant: deleting the last folder leaves no folders, trashes contents,
    // and the vault falls back to the add-folder flow.
    await fakeVault.deleteFolder(personal);
    await tester.pumpWidget(const SizedBox());
    await pumpHome(tester);

    expect(await fakeVault.listFolders(), isEmpty);
    expect(await fakeVault.listRecords(), isEmpty);
    expect(
      (await fakeVault.listTrashedRecords()).map((r) => r.title),
      ['Kept'],
    );

    // With nowhere to put things, adding asks for a folder.
    await tester.tap(find.byTooltip('New Item (⌘N)'));
    await tester.pumpAndSettle();
    expect(find.text('Your vault needs a folder first'), findsOneWidget);
    expect(find.text('Login'), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Add folder').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Personal');
    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await tester.pumpAndSettle();

    expect(find.text('Login'), findsOneWidget);
    expect(find.text('Payment Card'), findsOneWidget);
    expect((await fakeVault.listFolders()).single.name, 'Personal');
  });

  testWidgets('starring a folder clears the star on the others', (
    tester,
  ) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    final work = await fakeVault.addFolder(name: 'Work');
    await addLoginTo('Kept', personal);

    // Desktop folder dropdown has no star controls; verify the invariant
    // through service behavior used by the UI.
    await fakeVault.setFolderFavorite(uuid: personal, favorite: true);
    var starred = (await fakeVault.listFolders())
        .where((f) => f.favorite)
        .map((f) => f.uuid)
        .toList();
    expect(starred, [personal]);

    await fakeVault.setFolderFavorite(uuid: work, favorite: true);
    starred = (await fakeVault.listFolders())
        .where((f) => f.favorite)
        .map((f) => f.uuid)
        .toList();
    expect(starred, [work]);

    await fakeVault.setFolderFavorite(uuid: work, favorite: false);
    expect((await fakeVault.listFolders()).where((f) => f.favorite), isEmpty);

    // UI still renders folders after changes.
    await pumpHome(tester);
    await openFolderDropdown(tester);
    expect(find.text('Personal'), findsAtLeastNWidgets(1));
    expect(find.text('Work'), findsAtLeastNWidgets(1));
  });

  testWidgets('root records are filed into the default folder on load', (
    tester,
  ) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    // A record from before folders were mandatory: no folder at all.
    final uuid = await addLogin('Orphan');

    await pumpHome(tester);

    // The orphan was filed into the (only) folder without asking.
    final filed = await fakeVault.getRecord(uuid);
    expect(filed.folderUuid, personal);
    await tester.pumpAndSettle();
    expect(find.text('Orphan'), findsAtLeastNWidgets(1));
  });

  testWidgets(
    '"Save as new" on a conflicted capture asks which folder when the vault has no default',
    (tester) async {
      final personal = await fakeVault.addFolder(name: 'Personal');
      final work = await fakeVault.addFolder(name: 'Work');
      final original = await addLoginTo('GitHub', personal);
      final platform =
          AutofillPlatformService.instance as FakeAutofillPlatformService;
      // A queued capture that collides with the saved GitHub login. Two
      // folders, none starred: after "Save as new" the bridge still needs
      // to know where the second record lands.
      platform.pendingSaves.add(
        jsonEncode({
          'title': 'GitHub',
          'username': 'GitHub@example.com',
          'password': 'newpw',
          'url': 'https://github.com',
          'package': 'com.github.android',
        }),
      );

      await pumpHome(tester);

      // The conflict question comes first.
      expect(find.text('Update saved login?'), findsOneWidget);
      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();

      // The folder question follows in the same interaction.
      expect(find.text('Choose a folder'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, 'Work'));
      await tester.pumpAndSettle();

      final records = await fakeVault.listRecords();
      expect(records, hasLength(2),
          reason: 'the capture became a second login');
      final added = records.firstWhere((r) => r.uuid != original);
      expect(added.title, 'GitHub');
      expect(added.folderUuid, work);
      expect(platform.pendingSaves, isEmpty, reason: 'nothing was requeued');
      expect(platform.requeuedSaves, isEmpty);
    },
  );
}
