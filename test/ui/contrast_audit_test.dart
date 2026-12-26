// Text contrast audit: renders the main screens and toasts in light and dark
// mode, on the Android and macOS layouts, and checks every piece of text
// against the colour actually painted behind it (WCAG contrast ratio).
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/app/theme.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/widgets/app_toast.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/totp_service_fake.dart';
import '../helpers/vault_service_fake.dart';
import 'contrast.dart';
import 'contrast_screens.dart';

/// Some screens animate forever (spinners, shimmer); pump a fixed second.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Pumps [n] frames 100 ms apart (an animation starts on the frame after
/// it is triggered, so one long pump leaves it at its first value).
Future<void> _frames(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Opens every on-screen tooltip in turn and checks its text.
Future<List<String>> _auditTooltips(WidgetTester tester) async {
  final out = <String>[];
  final states = tester
      .stateList<TooltipState>(find.byType(Tooltip, skipOffstage: true))
      .toList();
  for (final state in states) {
    if (!state.mounted) continue;
    state.ensureTooltipVisible();
    await _frames(tester, 4);
    final message = (state.widget.message ?? '').trim();
    for (final f in auditContrast(tester)) {
      out.add('$f  [tooltip "$message"]');
    }
    Tooltip.dismissAllToolTips();
    await tester.pump(const Duration(milliseconds: 200));
  }
  return out.toSet().toList();
}

/// Hovers a mouse over every on-screen clickable element (macOS) and checks
/// the screen in each hover state, tooltips included.
Future<List<String>> _auditHover(WidgetTester tester) async {
  final out = <String>{};
  final view = Offset.zero & tester.view.physicalSize;
  final targets = <Offset>{};
  for (final e in find.byWidgetPredicate((w) => w is InkResponse).evaluate()) {
    final box = e.renderObject;
    if (box is! RenderBox || !box.hasSize || !box.attached) continue;
    final c = box.localToGlobal(box.size.center(Offset.zero));
    if (view.contains(c)) targets.add(c);
  }
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(1, 1));
  for (final c in targets.take(80)) {
    await mouse.moveTo(c);
    // Long enough for hover colours and the tooltip's hover delay + fade.
    await _frames(tester, 8);
    for (final f in auditContrast(tester)) {
      out.add('$f  [hover]');
    }
  }
  await mouse.moveTo(const Offset(1, 1));
  await tester.pump(const Duration(milliseconds: 600));
  Tooltip.dismissAllToolTips();
  await tester.pump(const Duration(seconds: 2));
  await mouse.removePointer();
  return out.toList();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TotpService.instance = FakeTotpService();
  });
  tearDown(() => TotpService.instance = RustTotpService());

  Future<FakeVaultService> seed() async {
    final fake = FakeVaultService(hasVault: true);
    await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
    for (final (title, user, totp) in [
      ('GitHub', 'dev@example.com', 'JBSWY3DPEHPK3PXP'),
      ('AWS Console', 'admin@example.com', null),
    ]) {
      await fake.addRecord(
        rust.NewRecord(
          title: title,
          username: user,
          password: '123',
          totpSecret: totp,
          tags: const [],
          recordType: rust.RecordType.login,
          card: null,
          uris: const [],
        ),
      );
    }
    await fake.addFolder(name: 'Work');
    VaultService.instance = fake;
    return fake;
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.macOS]) {
    for (final brightness in Brightness.values) {
      for (final screen in contrastScreens) {
        testWidgets(
          '${screen.name} is readable (${platform.name}, ${brightness.name})',
          (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            addTearDown(() => debugDefaultTargetPlatformOverride = null);
            final fake = await seed();
            final size = platform == TargetPlatform.macOS
                ? const Size(1280, 800)
                : const Size(412, 915);
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            final theme = AppTheme.build(brightness: brightness);
            await tester.pumpWidget(
              ProviderScope(
                child: MaterialApp(
                  theme: theme,
                  darkTheme: theme,
                  home: screen.build(fake),
                ),
              ),
            );
            await _settle(tester);
            await screen.drive?.call(tester, fake);
            await _settle(tester);
            // Layout overflow is another test's concern; this one is colour.
            while (tester.takeException() != null) {}

            final failures = [
              ...auditContrast(tester),
              ...await _auditTooltips(tester),
              if (platform == TargetPlatform.macOS)
                ...await _auditHover(tester),
            ];
            expect(
              failures,
              isEmpty,
              reason:
                  'Low-contrast text on ${screen.name} '
                  '(${platform.name}, ${brightness.name}):\n'
                  '${failures.join('\n')}',
            );
            AppToast.hide();
            await tester.pump(const Duration(seconds: 6));
            debugDefaultTargetPlatformOverride = null;
          },
        );
      }
    }
  }

  test('contrast ratio matches WCAG reference values', () {
    expect(
      contrastRatio(const Color(0xFF000000), const Color(0xFFFFFFFF)),
      closeTo(21, 0.01),
    );
    expect(
      contrastRatio(const Color(0xFF777777), const Color(0xFFFFFFFF)),
      closeTo(4.48, 0.02),
    );
  });
}
