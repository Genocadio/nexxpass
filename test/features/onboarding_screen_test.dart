import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/onboarding/screens/onboarding_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../helpers/vault_service_fake.dart';

void main() {
  setUp(() {
    VaultService.instance = FakeVaultService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
  });

  testWidgets('onboarding does not overflow a short window', (tester) async {
    // A window this small is what the device log showed: the RenderFlex got
    // 0<=w<=320, 0<=h<=331.5 — a `Column` with fixed children and no way to
    // scroll, so it painted stripes over the content that did not fit.
    await tester.binding.setSurfaceSize(const Size(384, 430));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(const MaterialApp(home: OnboardingScreen()));
    // The screen resolves its vault asynchronously before drawing.
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);

    // The redesigned onboarding scales its content down to fit short windows,
    // so the CTA stays on screen instead of sitting below the fold.
    final cta = find.text('New Account');
    expect(cta, findsOneWidget);
    expect(
      tester.getBottomRight(cta).dy,
      lessThan(430),
      reason: 'the CTA must remain within a 430-tall window',
    );
    // No scrollable is needed (or present): the whole card is scaled to fit.
    expect(
      tester.getBottomRight(find.text('Existing Account')).dy,
      lessThan(430),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('onboarding does not overflow a landscape window', (
    tester,
  ) async {
    // Landscape is the everyday case for the same bug: plenty of width, very
    // little height.
    await tester.binding.setSurfaceSize(const Size(890, 380));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(const MaterialApp(home: OnboardingScreen()));
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.text('New Account'), findsOneWidget);
    expect(find.text('Existing Account'), findsOneWidget);
  });

  testWidgets('onboarding still lays out on a normal phone', (tester) async {
    await tester.binding.setSurfaceSize(const Size(411, 890));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(const MaterialApp(home: OnboardingScreen()));
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    // On macOS the in-UI title bar repeats the app name.
    expect(find.text('NexxPass'), findsWidgets);
    expect(find.text('New Account'), findsOneWidget);
    expect(find.text('Existing Account'), findsOneWidget);
    // Room to spare means the button is held near the bottom, not floated up
    // against the copy it used to sit under.
    expect(tester.getCenter(find.text('New Account')).dy, greaterThan(890 / 2));
  });
}
