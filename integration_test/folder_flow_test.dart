import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nexxpass/app/app.dart';
import 'package:nexxpass/core/rust/frb_generated.dart';

import '_shared.dart';

/// Pumps frames until [finder] matches, with a real-time bound (Argon2id key
/// derivation takes tens of seconds on an emulator).
Future<void> pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(minutes: 5),
  Duration step = const Duration(milliseconds: 400),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(step);
    if (tester.any(finder)) return;
  }
  fail('Timed out waiting for $finder');
}

/// The label under the folder chip, e.g. `Personal  ·  0`.
String folderPill(WidgetTester tester) {
  final chip = tester.widget<ActionChip>(find.byType(ActionChip));
  return (chip.label as Text).data!;
}

/// Onboarding → a brand new vault, against the real Rust core.
Future<void> createVaultFromScratch(WidgetTester tester) async {
  await tester.pumpWidget(const ProviderScope(child: NexxPassApp()));

  await pumpUntilFound(tester, find.text('Get Started'));
  await tester.tap(find.text('Get Started'));
  await pumpUntilFound(tester, find.text('Choose a master password'));

  Finder field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
  );
  await tester.enterText(field('Master password'), 'MasterPass12345');
  await tester.pump(const Duration(milliseconds: 500));
  await tester.enterText(
    field('Confirm master password'),
    'MasterPass12345',
  );
  await tester.pump(const Duration(milliseconds: 500));

  // Dismiss focus/keyboard so taps land on the form controls.
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump(const Duration(milliseconds: 500));

  final acknowledge = find.byType(Checkbox);
  await tester.ensureVisible(acknowledge);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(acknowledge);
  await tester.pump(const Duration(milliseconds: 300));

  final createButton = find.widgetWithText(FilledButton, 'Create Vault');
  await tester.ensureVisible(createButton);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(createButton);

  // The setup step comes first; its last button opens the vault.
  final done = find.byKey(const Key('quick_setup_done'));
  await pumpUntilFound(tester, done);
  await tester.tap(done);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'On-device folder flow: default folder, delete the last one, add it back',
    (WidgetTester tester) async {
      await RustLib.init();
      await deleteVaultAtAppDocuments();

      await createVaultFromScratch(tester);

      // A fresh vault opens straight into its seeded default folder.
      await pumpUntilFound(tester, find.textContaining('Personal'));
      expect(folderPill(tester), startsWith('Personal'));

      // The last folder can be deleted, and the confirm says so.
      await tester.tap(find.byType(ActionChip));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete folder'));
      await tester.pumpAndSettle();
      expect(find.text('Delete "Personal"?'), findsOneWidget);
      expect(
        find.textContaining('This folder is empty and will be deleted.'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      // …and the vault drops into its "Add folder" state: the pill is the
      // whole dashboard.
      expect(folderPill(tester), 'Add folder');
      expect(find.text('No folders yet.'), findsNothing);
      expect(find.text('No items yet.'), findsNothing);

      // Adding anything is gated: the sheet asks for a folder first.
      await tester.tap(find.byTooltip('Add item'));
      await tester.pumpAndSettle();
      expect(find.text('Your vault needs a folder first'), findsOneWidget);
      expect(find.text('Login'), findsNothing);

      // Making a folder there carries straight into the add sheet. Scoped
      // to the sheet so the finder cannot trip over anything else.
      final gateAddFolder = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.widgetWithText(FilledButton, 'Add folder'),
      );
      await tester.tap(gateAddFolder);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Work');
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      expect(find.text('Login'), findsOneWidget);
      expect(find.text('Payment Card'), findsOneWidget);

      // The vault is back to a normal state, on the folder just created.
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(folderPill(tester), startsWith('Work'));
    },
  );
}
