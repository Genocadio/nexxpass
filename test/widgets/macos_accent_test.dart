import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/app/theme.dart';
import 'package:nexxpass/app/tokens.dart';
import 'package:nexxpass/features/settings/providers/settings_provider.dart';
import 'package:nexxpass/widgets/macos_ui_ref_kit.dart';

/// The macOS screens draw their accent from the theme, so the colour picked
/// in Settings reaches buttons, switches and selected rows.
void main() {
  Future<(Color, Color, Color)> accentUnder(
    WidgetTester tester,
    Brightness brightness,
    Color? accent,
  ) async {
    late (Color, Color, Color) out;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(brightness: brightness, accentColor: accent),
        home: Builder(
          builder: (context) {
            out = (
              MacosUiTokens.accentOf(context),
              MacosUiTokens.onAccentOf(context),
              MacosUiTokens.selectedPillFillOf(context),
            );
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pumpAndSettle(); // MaterialApp animates theme changes
    return out;
  }

  testWidgets('a picked accent is the Mac accent', (tester) async {
    final blue = resolveAccentColor('blue');
    for (final b in Brightness.values) {
      final (accent, onAccent, pill) = await accentUnder(tester, b, blue);
      expect(accent, blue);
      expect(onAccent, Colors.white);
      expect(pill.toARGB32() & 0x00FFFFFF, blue.toARGB32() & 0x00FFFFFF);
    }
  });

  testWidgets('the default accent stays the brand ink', (tester) async {
    for (final b in Brightness.values) {
      final isDark = b == Brightness.dark;
      final (accent, onAccent, _) = await accentUnder(
        tester,
        b,
        resolveAccentColor('monochrome'),
      );
      expect(accent, AppPalette.ink(isDark));
      expect(onAccent, AppPalette.onAccent(isDark));
    }
  });
}
