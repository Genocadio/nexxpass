import 'package:flutter/material.dart';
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
    return ProviderScope(
      child: MaterialApp(
        home: child,
      ),
    );
  }

  testWidgets('Settings screen contains Import data option and opens dialog', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(buildTestApp(const SettingsScreen()));
    await tester.pumpAndSettle();

    final importTile = find.widgetWithText(ListTile, 'Import data');
    await tester.scrollUntilVisible(importTile, 100);
    expect(importTile, findsOneWidget);
    expect(find.text('Bitwarden, Chrome/Browser CSV, 1Password (.1pux)'), findsOneWidget);

    // Tap import tile
    await tester.tap(importTile);
    await tester.pumpAndSettle();

    // Verify dialog opens
    expect(find.byType(ImportDataDialog), findsOneWidget);
    expect(find.text('Import Vault Data'), findsOneWidget);
  });

  testWidgets('ImportDataDialog renders format dropdown and tabs', (tester) async {
    await tester.pumpWidget(buildTestApp(const Scaffold(body: ImportDataDialog())));
    await tester.pumpAndSettle();

    // Format dropdown
    expect(find.text('Auto-Detect'), findsOneWidget);

    // Mode tabs
    expect(find.text('File Upload'), findsOneWidget);
    expect(find.text('Paste Content'), findsOneWidget);
    expect(find.text('Click to select export file'), findsOneWidget);
  });

  testWidgets('Import from pasted text executes and shows success result', (tester) async {
    fakeVault.onImportVaultRecords = (payload, format) async {
      return const rust.ImportResult(
        totalFound: 5,
        importedCount: 5,
        skippedCount: 0,
        errors: [],
      );
    };

    await tester.pumpWidget(buildTestApp(const Scaffold(body: ImportDataDialog())));
    await tester.pumpAndSettle();

    // Switch to "Paste Content" tab
    await tester.tap(find.text('Paste Content'));
    await tester.pumpAndSettle();

    // Enter raw CSV content
    final textField = find.byType(TextField);
    expect(textField, findsOneWidget);
    await tester.enterText(
      textField,
      'name,url,username,password\nGoogle,https://google.com,me@gmail.com,pass123',
    );
    await tester.pumpAndSettle();

    // Tap "Import Vault" button
    final importButton = find.widgetWithText(FilledButton, 'Import Vault');
    expect(importButton, findsOneWidget);
    await tester.tap(importButton);
    await tester.pumpAndSettle();

    // Verify success view
    expect(find.text('Import Complete'), findsOneWidget);
    expect(find.text('Successfully imported 5 record(s) into your vault.'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
  });

  testWidgets('Import displays warnings and error list if present', (tester) async {
    fakeVault.onImportVaultRecords = (payload, format) async {
      return const rust.ImportResult(
        totalFound: 3,
        importedCount: 2,
        skippedCount: 1,
        errors: ['Line 3: missing password field'],
      );
    };

    await tester.pumpWidget(buildTestApp(const Scaffold(body: ImportDataDialog())));
    await tester.pumpAndSettle();

    // Switch to "Paste Content" tab
    await tester.tap(find.text('Paste Content'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'some payload');
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Import Vault'));
    await tester.pumpAndSettle();

    // Verify warnings
    expect(find.text('Successfully imported 2 record(s) into your vault.'), findsOneWidget);
    expect(find.text('Skipped 1 entry/entries.'), findsOneWidget);
    expect(find.text('Warnings & Errors (1):'), findsOneWidget);
    expect(find.text('• Line 3: missing password field'), findsOneWidget);
  });
}
