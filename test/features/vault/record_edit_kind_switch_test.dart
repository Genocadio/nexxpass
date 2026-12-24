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

  testWidgets('can switch item types via top dropdown in Add mode', (
    tester,
  ) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: RecordEditScreen(uuid: null, initialKind: 'login'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Starts on Login mode
    expect(find.text('Login'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Username / Email'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Card number *'), findsNothing);

    // Enter a title
    await tester.enterText(
      find.widgetWithText(TextField, 'Title *'),
      'My Work Account',
    );
    await tester.pumpAndSettle();

    // Tap the kind dropdown pill in the AppBar
    await tester.tap(find.byTooltip('Switch item type'));
    await tester.pumpAndSettle();

    // The popup menu options should appear
    expect(find.text('Card'), findsOneWidget);
    expect(find.text('Wi-Fi'), findsOneWidget);
    expect(find.text('Secure Note'), findsOneWidget);

    // Select Card
    await tester.tap(find.text('Card'));
    await tester.pumpAndSettle();

    // Now in Card mode
    expect(find.text('Card'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Card number *'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Username / Email'), findsNothing);
    // Shared title is preserved
    expect(find.text('My Work Account'), findsOneWidget);

    // Switch to Wi-Fi mode
    await tester.tap(find.byTooltip('Switch item type'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wi-Fi'));
    await tester.pumpAndSettle();

    expect(find.text('Wi-Fi'), findsOneWidget);
    expect(
      find.widgetWithText(TextField, 'Network name (SSID) *'),
      findsOneWidget,
    );
    expect(find.widgetWithText(TextField, 'Card number *'), findsNothing);
    expect(find.text('My Work Account'), findsOneWidget);
  });
}
