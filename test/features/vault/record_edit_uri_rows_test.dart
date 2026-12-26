import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
    await fakeVault.addFolder(name: 'Personal');
    VaultService.instance = fakeVault;
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
  });

  Future<void> pumpEditor(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: RecordEditScreen(uuid: null)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('deleting a URI row leaves the remaining rows in sync', (
    tester,
  ) async {
    await pumpEditor(tester);

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'URL or app').first,
      'https://one.example',
    );

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'URL or app').last,
      'https://two.example',
    );

    // Delete the first row.
    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();

    // The row that took its place must show the second row's URL — not the
    // deleted row's text held over in a reused field state.
    expect(
      find.text('https://one.example'),
      findsNothing,
      reason: 'the deleted row still owns the visible text',
    );
    expect(find.text('https://two.example'), findsOneWidget);

    // What is on screen is what gets saved.
    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'Rows');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final records = await fakeVault.listRecords();
    final saved = await fakeVault.getRecord(records.single.uuid);
    expect(saved.uris.map((u) => u.uri).toList(), ['https://two.example']);
  });
}
