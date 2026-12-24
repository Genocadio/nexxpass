import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/password_generator/screens/password_generator_screen.dart';
import 'package:nexxpass/services/clipboard_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

/// Behaves like the Rust generator's validation: with no character class
/// selected it refuses, which is the only way this screen can fail.
class _GeneratorVaultService extends FakeVaultService {
  _GeneratorVaultService() : super(hasVault: true);

  @override
  Future<String> generatePassword(rust.PasswordGeneratorOptions opts) async {
    final anyClass =
        opts.useUppercase ||
        opts.useLowercase ||
        opts.useDigits ||
        opts.useSymbols;
    if (!anyClass) {
      throw StateError('no character class enabled');
    }
    return super.generatePassword(opts);
  }
}

void main() {
  late String? clipboardText;

  setUp(() {
    VaultService.instance = _GeneratorVaultService();
    clipboardText = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardText = (call.arguments as Map)['text'] as String?;
        return null;
      }
      if (call.method == 'Clipboard.getData') {
        return clipboardText == null
            ? null
            : <String, dynamic>{'text': clipboardText};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.nexxserve.nexxpass/platform'),
      (call) async {
        if (call.method == 'setSensitiveClip') {
          clipboardText = (call.arguments as Map)['text'] as String?;
        } else if (call.method == 'clearSensitiveClip') {
          clipboardText = '';
        }
        return null;
      },
    );
  });

  tearDown(() {
    // The copy's auto-clear timer outlives the test otherwise.
    ClipboardService.instance.cancelPendingClear();
    VaultService.instance = RustVaultService();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.nexxserve.nexxpass/platform'),
      null,
    );
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: PasswordGeneratorScreen())),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('opens with a generated password and copies exactly it', (
    tester,
  ) async {
    await pumpScreen(tester);

    // Default options: 20 characters from all four classes.
    expect(find.text('Generated-pw-20'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Copy'));
    await tester.pumpAndSettle();

    // What is on screen is what lands on the clipboard — no error text, no
    // placeholder, ever.
    expect(clipboardText, 'Generated-pw-20');
    expect(find.textContaining('Copied. Clipboard clears in'), findsOneWidget);

    // Drain the confirmation delay and stop the auto-clear timer so neither
    // outlives the test (the binding checks for pending timers first).
    await tester.pump(const Duration(seconds: 5));
    ClipboardService.instance.cancelPendingClear();
  });

  testWidgets('the last selected character class refuses to switch off', (
    tester,
  ) async {
    await pumpScreen(tester);
    expect(find.text('Generated-pw-20'), findsOneWidget);

    // Turn three of the four classes off — allowed, one remains.
    for (final label in [
      'Uppercase (A-Z)',
      'Lowercase (a-z)',
      'Symbols (!@#…)',
    ]) {
      final chip = find.widgetWithText(FilterChip, label);
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, 'Digits (0-9)'))
          .selected,
      isTrue,
    );
    expect(find.text('Generated-pw-20'), findsOneWidget);

    // The last one stays on: no error, the password keeps flowing, and the
    // chip visibly refuses the tap.
    final last = find.widgetWithText(FilterChip, 'Digits (0-9)');
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilterChip>(last).selected,
      isTrue,
      reason: 'the only remaining class stays selected',
    );
    expect(find.text('Generated-pw-20'), findsOneWidget);
    expect(find.text('Enable at least one character class.'), findsNothing);

    // Re-enabling another class works as before.
    final symbols = find.widgetWithText(FilterChip, 'Symbols (!@#…)');
    await tester.ensureVisible(symbols);
    await tester.pumpAndSettle();
    await tester.tap(symbols);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(symbols).selected, isTrue);
  });
}
