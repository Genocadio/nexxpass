import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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

  testWidgets('Settings screen contains Import data option and opens dialog', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(buildTestApp(const SettingsScreen()));
    await tester.pumpAndSettle();

    final importTile = find.widgetWithText(ListTile, 'Import data');
    await tester.scrollUntilVisible(importTile, 100);
    expect(importTile, findsOneWidget);
    expect(
      find.text('Bitwarden, Chrome/Browser CSV, 1Password (.1pux)'),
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
    await tester.pumpWidget(
      buildTestApp(const Scaffold(body: ImportDataDialog())),
    );
    await tester.pumpAndSettle();

    // Pick state: single call-to-action, no import action until a file exists.
    expect(find.text('Choose Export File'), findsOneWidget);
    expect(find.text('Import Vault'), findsNothing);
    expect(find.text('Paste Content'), findsNothing);
    expect(find.text('File Upload'), findsNothing);
  });
}
