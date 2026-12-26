import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/widgets/filled_button_spinner.dart';
import 'package:nexxpass/widgets/rounded_spinner.dart';

/// WCAG relative luminance of an sRGB colour.
double _luminance(Color color) {
  double channel(double v) =>
      v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}

double _contrast(Color a, Color b) {
  final hi = _luminance(a).clamp(0.0, 1.0);
  final lo = _luminance(b).clamp(0.0, 1.0);
  final lighter = hi > lo ? hi : lo;
  final darker = hi > lo ? lo : hi;
  return (lighter + 0.05) / (darker + 0.05);
}

/// The invariant [FilledButtonSpinner] exists to hold: a busy filled button is
/// always disabled, so Material 3 paints its background with `onSurface` at
/// 12% — a pale grey, not `primary`. The arc therefore has to be `primary`.
/// `onPrimary` (white) is the trap: it is what a filled button's contents use
/// when the button is *enabled*, and on that grey it is about 1.3:1 — the
/// invisible-spinner bug reached from the other direction.
void main() {
  Future<ColorScheme> pumpSpinner(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1E3A8A)),
        ),
        home: const Scaffold(body: Center(child: FilledButtonSpinner())),
      ),
    );
    return Theme.of(tester.element(find.byType(FilledButtonSpinner)))
        .colorScheme;
  }

  /// What Material 3 paints a disabled [FilledButton]'s background with,
  /// composited over the surface behind it.
  Color busyFilledButtonSurface(ColorScheme scheme) => Color.alphaBlend(
    scheme.onSurface.withValues(alpha: 0.12),
    scheme.surface,
  );

  testWidgets('the arc is painted in a colour that survives the busy button', (
    tester,
  ) async {
    final scheme = await pumpSpinner(tester);

    final spinner = tester.widget<RoundedSpinner>(find.byType(RoundedSpinner));
    expect(spinner.color, scheme.primary);
  });

  testWidgets('the arc clears 3:1 against the surface it actually sits on', (
    tester,
  ) async {
    final scheme = await pumpSpinner(tester);
    final busySurface = busyFilledButtonSurface(scheme);

    final ratio = _contrast(scheme.primary, busySurface);
    expect(
      ratio,
      greaterThanOrEqualTo(3.0),
      reason:
          'a busy filled button is disabled, so the arc sits on '
          '$busySurface, not on primary. Got ${ratio.toStringAsFixed(2)}:1',
    );
  });

  testWidgets('the arc is not painted in onPrimary, which is invisible here', (
    tester,
  ) async {
    final scheme = await pumpSpinner(tester);
    final busySurface = busyFilledButtonSurface(scheme);

    final spinner = tester.widget<RoundedSpinner>(find.byType(RoundedSpinner));
    expect(spinner.color, isNot(scheme.onPrimary));
    expect(
      _contrast(scheme.onPrimary, busySurface),
      lessThan(3.0),
      reason: 'guards the premise: white on a disabled filled button really is',
    );
  });

  testWidgets('the default size matches the buttons it is dropped into', (
    tester,
  ) async {
    await pumpSpinner(tester);
    expect(
      tester.getSize(find.byType(FilledButtonSpinner)),
      const Size(20, 20),
    );
  });
}
