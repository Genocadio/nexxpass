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

  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
    );
    await tester.pumpAndSettle();
  }

  /// The count printed on a dashboard card: `cardCount('All', '2')`.
  Finder cardCount(String label, String count) => find.descendant(
    of: find.ancestor(of: find.text(label), matching: find.byType(Card)),
    matching: find.text(count),
  );

  /// The label under the folder chip, e.g. `All folders  ·  4`.
  String folderPill(WidgetTester tester) {
    final chip = tester.widget<ActionChip>(find.byType(ActionChip));
    return (chip.label as Text).data!;
  }

  testWidgets('the folder pill scopes a list page to one folder', (
    tester,
  ) async {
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
    // The dashboard carries the records in its Recent strip — the full rows
    // live on the list page behind the cards.
    expect(find.text('Console'), findsOneWidget);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Console'), findsOneWidget);
    expect(find.text('Personal mail'), findsOneWidget);

    // Scope to the subfolder: only its record remains.
    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Work / AWS'));
    await tester.pumpAndSettle();
    expect(find.text('Console'), findsOneWidget);
    expect(find.text('Personal mail'), findsNothing);

    // "All folders" clears the scoping.
    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'All folders'));
    await tester.pumpAndSettle();
    expect(find.text('Console'), findsOneWidget);
    expect(find.text('Personal mail'), findsOneWidget);
  });

  testWidgets('a lone folder opens straight into it and offers no '
      '"All folders" escape', (tester) async {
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

    // The dashboard comes first, wearing the record in its Recent strip —
    // the full list is a page of its own behind the cards.
    expect(find.text('Only record'), findsOneWidget);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Only record'), findsOneWidget);

    // Pinned into the single folder rather than "All folders"…
    expect(find.text('All folders'), findsNothing);

    // …and the menu keeps folder management but drops the dead escape.
    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    expect(find.text('All folders'), findsNothing);
    expect(find.text('Personal'), findsOneWidget);
    expect(find.text('Create new folder'), findsOneWidget);
  });

  testWidgets('two folders open on "All folders" and offer it in the menu', (
    tester,
  ) async {
    await fakeVault.addFolder(name: 'Personal');
    await fakeVault.addFolder(name: 'Work');
    await addLogin('Loose record');

    await pumpHome(tester);

    // Dashboard first — the folder pill is on it, exactly where the list
    // page puts it, and it starts on "All folders".
    expect(folderPill(tester), startsWith('All folders'));

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(folderPill(tester), startsWith('All folders'));

    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'All folders'), findsOneWidget);
    expect(find.text('Personal'), findsOneWidget);
    expect(find.text('Work'), findsOneWidget);
  });

  testWidgets('a non-empty trash earns a card on the dashboard', (
    tester,
  ) async {
    final gone = await addLogin('Delete me');
    await fakeVault.trashRecord(gone);

    await pumpHome(tester);

    expect(find.text('Trash'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);
    // The empty vault shows its few zero-count cards plus the trash door —
    // no placeholder among them.
    expect(find.text('No items yet.'), findsNothing);
    expect(find.byType(Card), findsNWidgets(4));
  });

  testWidgets('an empty trash earns no card on the dashboard', (tester) async {
    await pumpHome(tester);

    expect(find.byIcon(Icons.delete_outline), findsNothing);
    expect(find.text('Trash'), findsNothing);
    // Nothing live: the dashboard shows a few zero-count cards so the shape
    // of the vault is visible, then the action that fills it. The folder
    // pill is the way to make the first folder.
    expect(folderPill(tester), 'Add folder');
    expect(find.byType(Card), findsNWidgets(3));
    expect(find.text('No folders yet.'), findsNothing);
    expect(find.text('No items yet.'), findsNothing);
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

    expect(find.textContaining('card or document reminder'), findsOneWidget);
    expect(find.textContaining('already expired'), findsWidgets);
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
    await tester.tap(find.byIcon(Icons.delete_forever_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete forever'));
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

  testWidgets('the dashboard reports on the folder being browsed', (
    tester,
  ) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    final work = await fakeVault.addFolder(name: 'Work');
    await addLoginTo('Personal mail', personal);
    await addLoginTo('Console', work);

    await pumpHome(tester);

    // Two folders means nothing is pinned: the pill offers "All folders"
    // and every card counts the whole vault.
    expect(folderPill(tester), startsWith('All folders'));
    expect(cardCount('All', '2'), findsOneWidget);

    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Work'));
    await tester.pumpAndSettle();

    // Still the dashboard — only the folder behind it changed, so the pill
    // names it, the strip shows what it holds, and the cards count it.
    expect(folderPill(tester), contains('Work'));
    expect(folderPill(tester), endsWith('1'));
    expect(cardCount('All', '1'), findsOneWidget);
    // An empty scope wears no card at all — zeroes are hidden.
    expect(cardCount('Favorites', '0'), findsNothing);
  });

  testWidgets('the trash card is never scoped to a folder', (tester) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    await fakeVault.addFolder(name: 'Work');
    await addLoginTo('Kept', personal);
    final gone = await addLoginTo('Delete me', personal);
    await fakeVault.trashRecord(gone);

    await pumpHome(tester);

    expect(folderPill(tester), startsWith('All folders'));
    expect(cardCount('All', '1'), findsOneWidget);
    expect(cardCount('Trash', '1'), findsOneWidget);

    // A folder with nothing in it zeroes every other card…
    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Work'));
    await tester.pumpAndSettle();

    // …but Trash keeps its count: it belongs to the vault, not the folder.
    // The emptied folder says so instead of wearing zero-count cards.
    expect(find.text('This folder is empty'), findsOneWidget);
    expect(cardCount('All', '0'), findsNothing);
    expect(cardCount('Trash', '1'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);
  });

  testWidgets('the last folder can be deleted and the vault switches to '
      '"Add folder"', (tester) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    await addLoginTo('Kept', personal);

    await pumpHome(tester);

    // A lone folder holding everything is where the tab opens.
    expect(folderPill(tester), startsWith('Personal'));

    // Deleting it is offered straight from the folder menu, and the confirm
    // says what happens to what was inside.
    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete folder'));
    await tester.pumpAndSettle();
    expect(find.text('Delete "Personal"?'), findsOneWidget);
    expect(
      find.textContaining('will be moved to Recently deleted.'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    // The folder is gone — including the last one — and its record went to
    // Recently deleted rather than dying with it.
    expect(await fakeVault.listFolders(), isEmpty);
    expect(await fakeVault.listRecords(), isEmpty);
    expect(folderPill(tester), 'Add folder');

    // The trashed record is recoverable from Recently deleted.
    expect(
      (await fakeVault.listTrashedRecords()).map((r) => r.title),
      ['Kept'],
    );
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: TrashScreen())),
    );
    await tester.pumpAndSettle();
    expect(find.text('Kept'), findsOneWidget);
    // Pump a blank widget first: re-pumping the same screen type would keep
    // its State and its now-trashed list.
    await tester.pumpWidget(const SizedBox());
    await pumpHome(tester);

    // With nowhere to put things, "Add" asks for a folder instead of
    // offering record kinds…
    await tester.tap(find.byTooltip('Add item'));
    await tester.pumpAndSettle();
    expect(find.text('Your vault needs a folder first'), findsOneWidget);
    expect(find.text('Login'), findsNothing);

    // …and making one there brings the add sheet straight back. The sheet's
    // button sits over the dashboard's own "Add folder" CTA, so pick the
    // one on top.
    await tester.tap(
      find.widgetWithText(FilledButton, 'Add folder').last,
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Personal');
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

    await pumpHome(tester);

    await tester.tap(find.byType(ActionChip));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Set as default folder').first);
    await tester.pumpAndSettle();

    // Only one folder carries the star: the newly starred one.
    final starred = (await fakeVault.listFolders())
        .where((f) => f.favorite)
        .map((f) => f.uuid)
        .toList();
    expect(starred, [personal]);

    // Starring the other one moves the mark rather than doubling it.
    await tester.tap(find.byTooltip('Set as default folder').first);
    await tester.pumpAndSettle();
    final starredAgain = (await fakeVault.listFolders())
        .where((f) => f.favorite)
        .map((f) => f.uuid)
        .toList();
    expect(starredAgain, [work]);
    expect(find.byIcon(Icons.star), findsOneWidget);
    expect(find.byIcon(Icons.star_outline), findsOneWidget);

    // Unstarring the current default leaves no star at all.
    await tester.tap(find.byTooltip('Unset default folder').first);
    await tester.pumpAndSettle();
    expect(
      (await fakeVault.listFolders()).where((f) => f.favorite),
      isEmpty,
    );
    expect(find.byIcon(Icons.star), findsNothing);
    expect(find.byIcon(Icons.star_outline), findsNWidgets(2));
  });

  testWidgets('root records are filed into the default folder on load', (
    tester,
  ) async {
    final personal = await fakeVault.addFolder(name: 'Personal');
    // A record from before folders were mandatory: no folder at all.
    final uuid = await addLogin('Orphan');

    await pumpHome(tester);

    // The orphan was filed into the (only) folder without asking, and the
    // dashboard counts it under that folder's scope.
    final filed = await fakeVault.getRecord(uuid);
    expect(filed.folderUuid, personal);
    await tester.pumpAndSettle();
    expect(cardCount('All', '1'), findsOneWidget);
  });

  testWidgets(
    '"Save as new" on a conflicted capture asks which folder when the '
    'vault has no default',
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
      await tester.tap(find.text('Save as new'));
      await tester.pumpAndSettle();

      // The folder question follows in the same interaction — not a silent
      // requeue that would only ask the conflict question again.
      expect(find.text('Choose a folder'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, 'Work'));
      await tester.pumpAndSettle();

      final records = await fakeVault.listRecords();
      expect(records, hasLength(2), reason: 'the capture became a second login');
      final added = records.firstWhere((r) => r.uuid != original);
      expect(added.title, 'GitHub');
      expect(added.folderUuid, work);
      expect(platform.pendingSaves, isEmpty, reason: 'nothing was requeued');
      expect(platform.requeuedSaves, isEmpty);
    },
  );
}
