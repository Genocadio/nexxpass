import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/settings/screens/settings_screen.dart';
import 'package:nexxpass/features/settings/widgets/import_data_dialog.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUp(() {
    fakeVault = FakeVaultService(hasVault: true);
    fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
  });

  Widget buildTestApp(Widget child) {
    return ProviderScope(child: MaterialApp(home: child));
  }

  /// The dialog is a tall overlay; give it room so its action row is hittable.
  void giveRoom(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
  }

  testWidgets('Settings screen contains Import data option and opens dialog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(buildTestApp(const SettingsScreen()));
    await tester.pumpAndSettle();

    final categoryTile = find.widgetWithText(ListTile, 'Import & Export');
    await tester.scrollUntilVisible(categoryTile, 100);
    await tester.tap(categoryTile);
    await tester.pumpAndSettle();

    final importTile = find.widgetWithText(ListTile, 'Import data');
    await tester.scrollUntilVisible(importTile, 100);
    expect(importTile, findsOneWidget);
    expect(
      find.text('Bitwarden, Chrome/Browser CSV, 1Password (.1pux), NexxPass'),
      findsOneWidget,
    );

    // Tap import tile
    await tester.tap(importTile);
    await tester.pumpAndSettle();

    // Verify dialog opens
    expect(find.byType(ImportDataDialog), findsOneWidget);
    expect(find.text('Import Vault Data'), findsOneWidget);
  });

  testWidgets('ImportDataDialog renders the file-first import flow', (
    tester,
  ) async {
    // A vault with nowhere to file records shows the "add folder" gate
    // instead, so give this one the folder the flow expects.
    await fakeVault.addFolder(name: 'Personal');
    await tester.pumpWidget(
      buildTestApp(const Scaffold(body: ImportDataDialog())),
    );
    await tester.pumpAndSettle();

    // Pick state: single call-to-action, no import action until a file exists.
    expect(find.text('Choose Export File'), findsOneWidget);
    if (!kIsWeb && Platform.isMacOS) {
      expect(find.text('From Another App'), findsNothing);
    } else {
      expect(find.text('From Another App'), findsOneWidget);
    }
    expect(find.text('Import Vault'), findsNothing);
    expect(find.text('Paste Content'), findsNothing);
    expect(find.text('File Upload'), findsNothing);
  });

  testWidgets('the dialog opens on a compact choice prompt — the file '
      'picker only ever opens when asked', (tester) async {
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');
    await tester.pumpWidget(
      buildTestApp(const Scaffold(body: ImportDataDialog())),
    );
    await tester.pumpAndSettle();

    // Both sources plus Cancel are offered up front. Nothing opened the
    // platform picker behind the user's back — in this headless environment
    // that would have surfaced as the picker error banner or a spinner.
    expect(find.text('Choose Export File'), findsOneWidget);
    if (!kIsWeb && Platform.isMacOS) {
      expect(find.text('From Another App'), findsNothing);
    } else {
      expect(find.text('From Another App'), findsOneWidget);
    }
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Opening picker…'), findsNothing);
    expect(find.textContaining('Could not open the file picker'), findsNothing);

    // The prompt is a compact chooser (header + two options + Cancel), not a
    // full-height window: on a 1400px-tall screen the dialog card must stay
    // well under half of it.
    final card = find.byKey(const Key('import-dialog-card'));
    expect(card, findsOneWidget);
    expect(tester.getSize(card).height, lessThan(500));
  });

  testWidgets('a vault with no folders keeps the dialog full-height for the '
      'folder gate', (tester) async {
    giveRoom(tester);
    // No folder exists yet, so the body is the folder gate — a state that
    // keeps the full height budget; only the pick prompt is compact.
    await tester.pumpWidget(
      buildTestApp(const Scaffold(body: ImportDataDialog())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Add a folder first'), findsOneWidget);
    expect(find.text('Choose Export File'), findsNothing);
    final card = find.byKey(const Key('import-dialog-card'));
    expect(tester.getSize(card).height, greaterThan(600));
  });

  testWidgets('"From Another App" feeds the system transfer result into the '
      'same scan pipeline as a file', (tester) async {
    if (!kIsWeb && Platform.isMacOS) {
      // macOS doesn't expose the system credential transfer option.
      return;
    }
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');

    // The platform channel answers the credential-transfer import with a
    // CXF document, as if another provider had just exported one.
    const cxf =
        '{"version":{"major":1,"minor":0},'
        '"exporterRpId":"peer.example.com",'
        '"exporterDisplayName":"Peer Manager","timestamp":0,'
        '"accounts":[]}';
    const platform = MethodChannel('com.nexxserve.nexxpass/platform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(platform, (call) async {
      if (call.method == 'importFromProvider') return cxf;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platform, null));

    List<int>? scannedPayload;
    rust.ImportFormat? scannedFormat;
    fakeVault.onScanImport = (payload, format) async {
      scannedPayload = payload;
      scannedFormat = format;
      return rust.ImportScan(
        format: 'Cxf',
        totalFound: 1,
        duplicateCount: 0,
        folderNames: const [],
        candidates: [
          rust.ImportCandidate(
            index: 0,
            title: 'Transferred Site',
            username: 'alice@example.com',
            recordType: 'login',
          ),
        ],
      );
    };
    List<rust.ImportPlanEntry>? appliedPlan;
    fakeVault.onApplyImport = (payload, format, plan) async {
      appliedPlan = plan;
      return const rust.ImportResult(
        totalFound: 1,
        importedCount: 1,
        mergedCount: 0,
        skippedCount: 0,
        errors: [],
      );
    };

    await tester.pumpWidget(
      buildTestApp(const Scaffold(body: ImportDataDialog())),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('From Another App'));
    await tester.pumpAndSettle();

    // The transferred document reaches the scanner byte-for-byte; with a
    // single folder and nothing to deduplicate, the shared pipeline writes
    // it straight away — the transport is the only thing that differs from
    // a picked file.
    expect(scannedPayload, utf8.encode(cxf));
    expect(scannedFormat, rust.ImportFormat.autoDetect);
    expect(appliedPlan, hasLength(1));
    expect(appliedPlan!.single.index, 0);
    expect(appliedPlan!.single.action, rust.ImportAction.insert);
    expect(find.text('Import Complete'), findsOneWidget);
  });

  // ── Duplicate review (scan → merge/skip → apply) ────────────────────────

  const existing = rust.ExistingImportMatch(
    uuid: 'uuid-already-there',
    title: 'GitHub',
    username: 'alice@example.com',
    url: 'https://github.com',
    createdAt: 1600000000,
    updatedAt: 1700000000,
  );

  rust.ImportScan duplicateScan({List<String> folderNames = const []}) =>
      rust.ImportScan(
        format: 'AutoDetect',
        totalFound: 2,
        duplicateCount: 1,
        folderNames: folderNames,
        candidates: [
          rust.ImportCandidate(
            index: 0,
            title: 'GitHub',
            username: 'alice@example.com',
            url: 'https://github.com',
            recordType: 'login',
            createdAt: 1700000000,
            updatedAt: 1700000000,
            existing: existing,
          ),
          rust.ImportCandidate(
            index: 1,
            title: 'Brand New Site',
            username: 'bob@example.com',
            recordType: 'login',
          ),
        ],
      );

  testWidgets('a duplicate is offered as old-vs-new before anything is '
      'written', (tester) async {
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');
    fakeVault.onScanImport = (payload, format) async => duplicateScan();

    List<rust.ImportPlanEntry>? capturedPlan;
    fakeVault.onApplyImport = (payload, format, plan) async {
      capturedPlan = plan;
      return const rust.ImportResult(
        totalFound: 2,
        importedCount: 1,
        mergedCount: 1,
        skippedCount: 0,
        errors: [],
      );
    };

    await tester.pumpWidget(
      buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import Vault'));
    await tester.pumpAndSettle();

    // Both sides of the pair, with their own dates, and no write yet.
    expect(find.text('Duplicate 1 of 1'), findsOneWidget);
    expect(find.text('Already in your vault'), findsOneWidget);
    expect(find.text('From this export'), findsOneWidget);
    expect(find.textContaining('Updated '), findsWidgets);
    expect(find.text('GitHub'), findsNWidgets(2));
    expect(find.text('Skip all remaining duplicates'), findsOneWidget);
    expect(find.text('Import Complete'), findsNothing);
    expect(capturedPlan, isNull);

    await tester.tap(find.widgetWithText(FilledButton, 'Merge'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(capturedPlan, hasLength(2));
    expect(capturedPlan![0].index, 0);
    expect(capturedPlan![0].action, rust.ImportAction.merge);
    expect(capturedPlan![0].mergeUuid, 'uuid-already-there');
    expect(capturedPlan![1].index, 1);
    expect(capturedPlan![1].action, rust.ImportAction.insert);
  });

  testWidgets('skip-all checkbox sends every remaining duplicate to skip', (
    tester,
  ) async {
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');
    fakeVault.onScanImport = (payload, format) async => duplicateScan();

    List<rust.ImportPlanEntry>? capturedPlan;
    fakeVault.onApplyImport = (payload, format, plan) async {
      capturedPlan = plan;
      return const rust.ImportResult(
        totalFound: 2,
        importedCount: 1,
        mergedCount: 0,
        skippedCount: 1,
        errors: [],
      );
    };

    await tester.pumpWidget(
      buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import Vault'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Skip all remaining duplicates'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip all remaining duplicates'));
    await tester.pumpAndSettle();

    // The pair is no longer shown; the bottom action becomes an import.
    expect(find.text('Merge'), findsNothing);
    expect(find.text('Skip'), findsNothing);
    expect(
      find.widgetWithText(FilledButton, 'Import 1 records'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Import 1 records'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(capturedPlan, hasLength(2));
    expect(capturedPlan![0].action, rust.ImportAction.skip);
    expect(capturedPlan![0].mergeUuid, isNull);
    expect(capturedPlan![1].action, rust.ImportAction.insert);
  });

  testWidgets('update-all checkbox folds every remaining duplicate into a '
      'merge', (tester) async {
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');
    fakeVault.onScanImport = (payload, format) async => duplicateScan();

    List<rust.ImportPlanEntry>? capturedPlan;
    fakeVault.onApplyImport = (payload, format, plan) async {
      capturedPlan = plan;
      return const rust.ImportResult(
        totalFound: 2,
        importedCount: 1,
        mergedCount: 1,
        skippedCount: 0,
        errors: [],
      );
    };

    await tester.pumpWidget(
      buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import Vault'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Update all remaining duplicates'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update all remaining duplicates'));
    await tester.pumpAndSettle();

    // The per-pair review is replaced by the bulk choice: a summary of what
    // the update will do, and an import of everything at once.
    expect(find.text('Merge'), findsNothing);
    expect(find.text('Skip'), findsNothing);
    expect(
      find.textContaining('newer fields into what you already have'),
      findsOneWidget,
    );
    expect(
      find.textContaining('will be updated from the export'),
      findsNWidgets(2),
    );
    expect(
      find.widgetWithText(FilledButton, 'Import 2 records'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Import 2 records'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(capturedPlan, hasLength(2));
    expect(capturedPlan![0].action, rust.ImportAction.merge);
    expect(capturedPlan![0].mergeUuid, 'uuid-already-there');
    expect(capturedPlan![1].action, rust.ImportAction.insert);
  });

  testWidgets('an export with no duplicates imports without asking', (
    tester,
  ) async {
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');
    List<rust.ImportPlanEntry>? capturedPlan;
    fakeVault.onApplyImport = (payload, format, plan) async {
      capturedPlan = plan;
      return const rust.ImportResult(
        totalFound: 1,
        importedCount: 1,
        mergedCount: 0,
        skippedCount: 0,
        errors: [],
      );
    };

    await tester.pumpWidget(
      buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import Vault'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(find.text('Duplicate 1 of 1'), findsNothing);
    expect(capturedPlan, hasLength(1));
    expect(capturedPlan![0].action, rust.ImportAction.insert);
  });

  // ── Destination folder ───────────────────────────────────────────────────

  testWidgets('with no folder yet the import asks for one first', (
    tester,
  ) async {
    giveRoom(tester);

    await tester.pumpWidget(
      buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
    );
    await tester.pumpAndSettle();

    // Nothing can be imported into a vault that has nowhere to put records.
    expect(find.text('Add a folder first'), findsOneWidget);
    expect(find.text('Import Vault'), findsNothing);
    expect(fakeVault.storedSummaries, isEmpty);

    // The gate creates the folder, and the dialog carries on from there.
    await tester.tap(find.widgetWithText(FilledButton, 'Add folder'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Personal');
    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await tester.pumpAndSettle();

    expect(find.text('Add a folder first'), findsNothing);
    expect(find.text('Import Vault'), findsOneWidget);
    final folders = await fakeVault.listFolders();
    expect(folders.single.name, 'Personal');

    await tester.tap(find.text('Import Vault'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(fakeVault.lastAppliedFolderUuid, folders.single.uuid);
    expect(fakeVault.storedSummaries, hasLength(1));
  });

  testWidgets('a lone folder is used without ever asking', (tester) async {
    giveRoom(tester);
    final personal = await fakeVault.addFolder(name: 'Personal');

    await tester.pumpWidget(
      buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import Vault'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(find.text('Choose where these records land'), findsNothing);
    expect(fakeVault.lastAppliedFolderUuid, personal);
    expect(fakeVault.storedSummaries, hasLength(1));
  });

  testWidgets('more than one folder is asked which one, before writing', (
    tester,
  ) async {
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');
    final work = await fakeVault.addFolder(name: 'Work');

    await tester.pumpWidget(
      buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import Vault'));
    await tester.pumpAndSettle();

    // The question comes first, and nothing has been written yet.
    expect(find.text('Choose where these records land'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Personal'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Work'), findsOneWidget);
    expect(fakeVault.storedSummaries, isEmpty);
    expect(fakeVault.lastAppliedFolderUuid, isNull);

    // The default is preselected so Continue is enough for most people.
    final tiles = tester.widgetList<ListTile>(find.byType(ListTile));
    expect(
      tiles
          .firstWhere(
            (t) => t.title is Text && (t.title! as Text).data == 'Personal',
          )
          .selected,
      isTrue,
    );
    expect(
      tiles
          .firstWhere(
            (t) => t.title is Text && (t.title! as Text).data == 'Work',
          )
          .selected,
      isFalse,
    );

    await tester.tap(find.widgetWithText(ListTile, 'Work'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(fakeVault.lastAppliedFolderUuid, work);
    expect(fakeVault.storedSummaries, hasLength(1));
  });

  testWidgets('duplicates are reviewed only after the folder is chosen', (
    tester,
  ) async {
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');
    final work = await fakeVault.addFolder(name: 'Work');
    fakeVault.onScanImport = (payload, format) async => duplicateScan();

    List<rust.ImportPlanEntry>? capturedPlan;
    fakeVault.onApplyImport = (payload, format, plan) async {
      capturedPlan = plan;
      return const rust.ImportResult(
        totalFound: 2,
        importedCount: 1,
        mergedCount: 1,
        skippedCount: 0,
        errors: [],
      );
    };

    await tester.pumpWidget(
      buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Import Vault'));
    await tester.pumpAndSettle();

    // Folder first, conflict second.
    expect(find.text('Choose where these records land'), findsOneWidget);
    expect(find.text('Duplicate 1 of 1'), findsNothing);
    expect(capturedPlan, isNull);

    await tester.tap(find.widgetWithText(ListTile, 'Work'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();

    expect(find.text('Duplicate 1 of 1'), findsOneWidget);
    expect(fakeVault.lastAppliedFolderUuid, isNull); // still nothing written

    await tester.tap(find.widgetWithText(FilledButton, 'Merge'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(fakeVault.lastAppliedFolderUuid, work);
    expect(capturedPlan, hasLength(2));
  });

  // ── Filing mode (create matching folders vs merge into one) ─────────────

  /// One shared drive for the grouping tests: two folders to pick between and
  /// an export that names a folder of its own.
  Future<void> openGroupedImport(
    WidgetTester tester, {
    List<String> folderNames = const ['Clients', 'Finance'],
  }) async {
    await fakeVault.addFolder(name: 'Personal');
    await fakeVault.addFolder(name: 'Work');
    fakeVault.onScanImport = (payload, format) async =>
        duplicateScan(folderNames: folderNames);

    await tester.pumpWidget(
      buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import Vault'));
    await tester.pumpAndSettle();
  }

  testWidgets('an export that groups its records is asked about first', (
    tester,
  ) async {
    giveRoom(tester);
    await openGroupedImport(tester);

    expect(find.text('Choose how these records are filed'), findsOneWidget);
    expect(find.text('Create folders to match the export'), findsOneWidget);
    expect(find.text('Merge everything into one folder'), findsOneWidget);
    expect(find.text('Clients, Finance'), findsOneWidget);

    // "Create folders to match the export" is the preselected mode.
    expect(find.byIcon(Icons.check_circle), findsOneWidget);

    // Nothing has been written yet.
    expect(fakeVault.storedSummaries, isEmpty);
    expect(fakeVault.lastAppliedFolderUuid, isNull);
    expect(fakeVault.lastKeptExportFolders, isTrue);
  });

  testWidgets('the export folders can be folded into one folder', (
    tester,
  ) async {
    giveRoom(tester);
    await openGroupedImport(tester, folderNames: const ['Clients']);

    await tester.tap(find.text('Merge everything into one folder'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ListTile, 'Work'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();

    // Still the duplicate review, still nothing written.
    expect(find.text('Duplicate 1 of 1'), findsOneWidget);
    expect(fakeVault.lastAppliedFolderUuid, isNull);

    await tester.tap(find.widgetWithText(FilledButton, 'Merge'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(fakeVault.lastKeptExportFolders, isFalse);
    expect(fakeVault.lastAppliedFolderUuid, isNotNull);
    expect(fakeVault.storedSummaries, hasLength(1));
  });

  testWidgets('keeping the export folders sends the write down that path', (
    tester,
  ) async {
    giveRoom(tester);
    await openGroupedImport(tester, folderNames: const ['Clients', 'Finance']);

    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Merge'));
    await tester.pumpAndSettle();

    expect(find.text('Import Complete'), findsOneWidget);
    expect(fakeVault.lastKeptExportFolders, isTrue);
    expect(fakeVault.storedSummaries, hasLength(1));
  });

  testWidgets(
    'a lone folder still skips the question when the export is flat',
    (tester) async {
      giveRoom(tester);
      final personal = await fakeVault.addFolder(name: 'Personal');

      await tester.pumpWidget(
        buildTestApp(const ImportDataDialog(initialPayloadBytes: [1, 2, 3])),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import Vault'));
      await tester.pumpAndSettle();

      expect(find.text('Import Complete'), findsOneWidget);
      expect(find.text('Create folders to match the export'), findsNothing);
      expect(fakeVault.lastAppliedFolderUuid, personal);
      expect(fakeVault.lastKeptExportFolders, isTrue);
    },
  );
}
