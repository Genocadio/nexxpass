// Text contrast audit: renders the main screens and toasts in light and dark
// mode, on the Android and macOS layouts, and checks every piece of text
// against the colour actually painted behind it (WCAG contrast ratio).
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/app/theme.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/widgets/app_toast.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/vault_service_fake.dart';
import 'contrast.dart';
import 'contrast_screens.dart';

/// Some screens animate forever (spinners, shimmer); pump a fixed second.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<FakeVaultService> seed() async {
    final fake = FakeVaultService(hasVault: true);
    await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
    for (final (title, user) in [
      ('GitHub', 'dev@example.com'),
      ('AWS Console', 'admin@example.com'),
    ]) {
      await fake.addRecord(
        rust.NewRecord(
          title: title,
          username: user,
          password: '123',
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

            final failures = auditContrast(tester);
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
