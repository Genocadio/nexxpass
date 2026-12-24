import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    // The real app files every record in a folder; seed one so saves pass
    // the editor's folder guard.
    await fakeVault.addFolder(name: 'Personal');
    VaultService.instance = fakeVault;
  });

  Future<void> pumpEditor(
    WidgetTester tester, {
    String? uuid,
    String? initialKind,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RecordEditScreen(uuid: uuid, initialKind: initialKind),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a new card keeps its number, expiry and per-URI modes', (
    tester,
  ) async {
    await pumpEditor(tester, initialKind: 'card');

    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'Visa');
    await tester.enterText(
      find.widgetWithText(TextField, 'Name on card'),
      'ADA LOVELACE',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Card number *'),
      '4111 1111 1111 1111',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Security code'),
      '123',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Brand (optional)'),
      'Visa',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Expiry month'), '3');
    await tester.enterText(
      find.widgetWithText(TextField, 'Expiry year'),
      '2029',
    );

    // One web URI plus one native app URI, each with its own match mode. The
    // card form is taller than the test viewport, so each control is scrolled
    // into view before it is tapped.
    // The card form is several screens tall (expiry, valid-from, PIN, card
    // type, billing address), so a control is dragged into the viewport
    // before it is tapped: `ensureVisible` alone can leave a control under the
    // bottom bar, and the tap then silently misses.
    Future<void> tapVisible(Finder finder) async {
      for (var attempt = 0; attempt < 30; attempt++) {
        final center = tester.getCenter(finder, warnIfMissed: false);
        if (center.dy >= 0 && center.dy <= 520) break;
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -180),
        );
        await tester.pumpAndSettle();
      }
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tapVisible(find.text('Add'));
    await tester.enterText(
      find.widgetWithText(TextFormField, 'URL or app').first,
      'https://shop.example.com',
    );
    await tapVisible(find.text('Add'));
    await tester.enterText(
      find.widgetWithText(TextFormField, 'URL or app').last,
      'androidapp://com.example.shop',
    );
    await tapVisible(find.text('Domain — subdomains included').last);
    await tapVisible(find.text('Exact — whole URL').last);

    await tapVisible(find.text('Save'));

    final records = await fakeVault.listRecords();
    expect(records.length, 1);
    expect(records.single.recordType, 'card');

    final saved = await fakeVault.getRecord(records.single.uuid);
    expect(saved.card!.cardholderName, 'ADA LOVELACE');
    // Spaces are stripped so the stored number matches a captured one.
    expect(saved.card!.number, '4111111111111111');
    expect(saved.card!.expMonth, 3);
    expect(saved.card!.expYear, 2029);
    expect(saved.card!.code, '123');
    expect(saved.card!.brand, 'Visa');
    expect(saved.uris.map((u) => u.matchMode).toList(), ['domain', 'exact']);
    // A card carries no login credentials.
    expect(saved.username, isEmpty);
    expect(saved.password, isEmpty);
  });

  testWidgets('a bad card number is rejected before anything is written', (
    tester,
  ) async {
    await pumpEditor(tester, initialKind: 'card');

    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'Bad');
    await tester.enterText(
      find.widgetWithText(TextField, 'Card number *'),
      '4111',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.textContaining('12-19 digits'), findsOneWidget);
    expect(await fakeVault.listRecords(), isEmpty);
  });

  testWidgets('a card number is required', (tester) async {
    await pumpEditor(tester, initialKind: 'card');

    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'Empty');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Card number is required'), findsOneWidget);
    expect(await fakeVault.listRecords(), isEmpty);
  });

  testWidgets('editing a card loads its fields and leaves the type intact', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Visa',
        username: '',
        password: '',
        url: 'https://shop.example.com',
        tags: const [],
        recordType: rust.RecordType.card,
        card: const rust.CardData(
          cardholderName: 'ADA LOVELACE',
          number: '4111111111111111',
          expMonth: 3,
          expYear: 2029,
          code: '123',
          brand: 'Visa',
        ),
        uris: const [
          rust.RecordUri(
            uri: 'https://shop.example.com',
            matchMode: 'domain',
            pattern: '',
          ),
        ],
      ),
    );

    await pumpEditor(tester, uuid: uuid);

    // A stored card opens straight into the card form, with no kind switcher.
    expect(find.text('Edit card'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, 'Card number *'))
          .controller!
          .text,
      '4111111111111111',
    );

    await tester.enterText(
      find.widgetWithText(TextField, 'Security code'),
      '456',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = await fakeVault.getRecord(uuid);
    expect(saved.recordType, rust.RecordType.card);
    expect(saved.card!.code, '456');
    // The URI list is preserved, not collapsed to the url field.
    expect(saved.uris.single.uri, 'https://shop.example.com');
  });

  testWidgets('the kind from the dock add menu preselects the form', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RecordEditScreen(uuid: null, initialKind: 'card'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The card form is already open — lands directly on Add card.
    expect(find.widgetWithText(TextField, 'Card number *'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Username / Email'), findsNothing);
    expect(find.text('Add card'), findsOneWidget);
  });

  testWidgets('a legacy login with only a url shows one editable URI', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'github.com',
        username: 'ada',
        password: 'hunter2',
        url: 'https://github.com',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpEditor(tester, uuid: uuid);

    expect(find.text('Edit login'), findsOneWidget);
    expect(
      tester
          .widget<TextFormField>(
            find.widgetWithText(TextFormField, 'URL or app'),
          )
          .initialValue,
      'https://github.com',
    );
  });

  testWidgets('saving after the record\'s folder was deleted falls back to '
      'the default folder', (tester) async {
    // The record lives in Work; the editor opens with that selection; Work
    // is deleted while the form is on screen. The save must not write a
    // root record or fail — it re-files into the surviving default.
    final work = await fakeVault.addFolder(name: 'Work');
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Console',
        username: 'ada',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        folderUuid: work,
        uris: const [],
      ),
    );
    final personal = (await fakeVault.listFolders())
        .firstWhere((f) => f.uuid != work)
        .uuid;

    await pumpEditor(tester, uuid: uuid);
    await fakeVault.deleteFolder(work);

    await tester.enterText(
      find.widgetWithText(TextField, 'Title *'),
      'Console renamed',
    );
    await tapSave(tester);

    final saved = await fakeVault.getRecord(uuid);
    expect(saved.title, 'Console renamed');
    expect(
      saved.folderUuid,
      personal,
      reason: 'a deleted folder is replaced by the default, not the root',
    );
  });
}

/// Scrolls the fixed bottom bar's Save button into view and taps it.
Future<void> tapSave(WidgetTester tester) async {
  final finder = find.text('Save');
  for (var attempt = 0; attempt < 30; attempt++) {
    final center = tester.getCenter(finder, warnIfMissed: false);
    if (center.dy >= 0 && center.dy <= 520) break;
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
  }
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}
