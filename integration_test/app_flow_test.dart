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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('On-device flow: onboarding -> create vault -> vault home',
      (WidgetTester tester) async {
    await RustLib.init();
    await deleteVaultAtAppDocuments();

    await tester.pumpWidget(const ProviderScope(child: NexxPassApp()));

    // Onboarding branding.
    await pumpUntilFound(tester, find.text('Get Started'));
    expect(find.text('NexxPass'), findsWidgets);
    expect(find.text('Your passwords, protected.'), findsWidgets);

    // Navigate to vault creation.
    await tester.tap(find.text('Get Started'));
    await pumpUntilFound(tester, find.text('Choose a master password'));

    // Fill both password fields with a matching value.
    Finder field(String label) => find.byWidgetPredicate((w) =>
        w is TextField && w.decoration?.labelText == label);
    await tester.enterText(field('Master password'), 'MasterPass12345');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(
        field('Confirm master password'), 'MasterPass12345');
    await tester.pump(const Duration(milliseconds: 500));

    // Dismiss focus/keyboard so taps land on the form controls.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 500));

    // Acknowledge the data-loss warning.
    final acknowledge = find.byType(Checkbox);
    await tester.ensureVisible(acknowledge);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(acknowledge);
    await tester.pump(const Duration(milliseconds: 300));

    // Create the vault (real Argon2id KDF + XChaCha20-Poly1305 in Rust).
    final createButton = find.widgetWithText(FilledButton, 'Create Vault');
    await tester.ensureVisible(createButton);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(createButton);

    // The setup step comes first once creation + unlock complete.
    final done = find.byKey(const Key('quick_setup_done'));
    await pumpUntilFound(tester, done);
    await tester.tap(done);

    // Vault home appears once creation + unlock complete. The default
    // "Personal" folder is seeded at creation, so the empty dashboard is
    // the folder pill plus the centered add action.
    await pumpUntilFound(tester, find.byType(ActionChip));
    expect(find.textContaining('Personal'), findsOneWidget);
    expect(find.text('Add your first item'), findsOneWidget);
  });
}