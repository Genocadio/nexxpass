import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/app/theme.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/settings/providers/settings_provider.dart';
import 'package:nexxpass/features/settings/screens/preferences_settings_screen.dart';
import 'package:nexxpass/services/system_theme_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexxpass/core/utils/platform_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
  });

  group('macOS System Theme & Color Tests', () {
    test('SystemThemeService parses hex color correctly', () {
      expect(
        SystemThemeService.parseHexColor('#007AFF'),
        const Color(0xFF007AFF),
      );
      expect(
        SystemThemeService.parseHexColor('#FF007AFF'),
        const Color(0xFF007AFF),
      );
      expect(
        SystemThemeService.parseHexColor('007AFF'),
        const Color(0xFF007AFF),
      );
      expect(SystemThemeService.parseHexColor('invalid'), isNull);
    });

    test('resolveAccentColor maps named tokens accurately', () {
      expect(resolveAccentColor('blue'), const Color(0xFF007AFF));
      expect(resolveAccentColor('purple'), const Color(0xFFAF52DE));
      expect(resolveAccentColor('pink'), const Color(0xFFFF2D55));
      expect(resolveAccentColor('red'), const Color(0xFFFF3B30));
      expect(resolveAccentColor('orange'), const Color(0xFFFF9500));
      expect(resolveAccentColor('yellow'), const Color(0xFFFFCC00));
      expect(resolveAccentColor('green'), const Color(0xFF34C759));
      expect(resolveAccentColor('graphite'), const Color(0xFF8E8E93));
      expect(resolveAccentColor('obsidian'), const Color(0xFF111114));
      // System default on macOS resolves to blue
      expect(
        resolveAccentColor('system', isMac: true),
        const Color(0xFF007AFF),
      );
      // System default on non-mac resolves to obsidian
      expect(
        resolveAccentColor('system', isMac: false),
        const Color(0xFF111114),
      );
    });

    test('AppTheme defaults to macOS system blue on macOS and applies button styling', () {
      final isMac = isMacOSUi;
      final theme = AppTheme.build(
        brightness: Brightness.light,
        accentColor: const Color(0xFF007AFF),
      );

      expect(theme.colorScheme.primary, const Color(0xFF007AFF));
      expect(theme.colorScheme.onPrimary, Colors.white);

      if (isMac) {
        expect(theme.platform, TargetPlatform.macOS);
        expect(theme.textTheme.bodyMedium?.fontFamily, '.AppleSystemUIFont');
        expect(
          theme.textTheme.bodyMedium?.fontFamilyFallback,
          contains('SF Pro Text'),
        );
      }

      final buttonStyle = theme.filledButtonTheme.style;
      expect(buttonStyle, isNotNull);

      // On macOS, buttons have 8px rounded rectangle styling
      if (isMac) {
        final shape = buttonStyle!.shape?.resolve({});
        expect(shape, isA<RoundedRectangleBorder>());
        final rounded = shape as RoundedRectangleBorder;
        expect(rounded.borderRadius, BorderRadius.circular(8));
      }
    });

    test(
      'AppTheme supports custom accent colors in both light and dark modes',
      () {
        const purple = Color(0xFFAF52DE);
        final lightTheme = AppTheme.build(
          brightness: Brightness.light,
          accentColor: purple,
        );
        final darkTheme = AppTheme.build(
          brightness: Brightness.dark,
          accentColor: purple,
        );

        expect(lightTheme.colorScheme.primary, purple);
        expect(darkTheme.colorScheme.primary, purple);
        expect(lightTheme.textSelectionTheme.cursorColor, purple);
        expect(darkTheme.textSelectionTheme.cursorColor, purple);
      },
    );

    testWidgets(
      'PreferencesSettingsScreen displays accent color section and updates provider',
      (tester) async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: PreferencesSettingsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('ACCENT COLOR'), findsOneWidget);
        expect(find.text('System accent color'), findsOneWidget);
        expect(find.text('PALETTE SWATCHES'), findsOneWidget);

        // Default is the NexxPass brand (black / white), not the OS accent
        expect(container.read(accentColorSettingProvider), 'monochrome');

        // Tap Purple swatch
        final purpleChip = find.byTooltip('Purple');
        await tester.ensureVisible(purpleChip);
        await tester.pumpAndSettle();
        expect(purpleChip, findsOneWidget);
        await tester.tap(purpleChip);
        await tester.pumpAndSettle();

        expect(container.read(accentColorSettingProvider), 'purple');
        expect(SettingsStore.accentColorSetting, 'purple');
        expect(container.read(accentColorProvider), const Color(0xFFAF52DE));

        // Tap System accent color tile to switch back
        final systemRadio = find.byWidgetPredicate(
          (w) => w is Radio<String> && w.value == 'system',
        );
        await tester.ensureVisible(systemRadio);
        await tester.pumpAndSettle();
        await tester.tap(systemRadio);
        await tester.pumpAndSettle();

        expect(container.read(accentColorSettingProvider), 'system');
        expect(SettingsStore.accentColorSetting, 'system');
      },
    );

    testWidgets(
      'PreferencesSettingsScreen renders macOS Startup & Background controls and syncs state',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: PreferencesSettingsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('STARTUP & BACKGROUND (MACOS)'), findsOneWidget);
        expect(find.text('Open NexxPass at Login'), findsOneWidget);
        expect(find.text('Keep Running in Background'), findsOneWidget);
        expect(find.text('Open macOS Login Items Settings…'), findsOneWidget);

        // Both default to true
        expect(container.read(launchAtLoginProvider), isTrue);
        expect(container.read(keepInBackgroundProvider), isTrue);

        // Toggle "Open NexxPass at Login" off via UI tap
        await tester.tap(find.text('Open NexxPass at Login'));
        await tester.pumpAndSettle();
        expect(container.read(launchAtLoginProvider), isFalse);
        expect(SettingsStore.launchAtLogin, isFalse);

        // Simulate native macOS Menu Bar ("Open at Login") toggling it back on
        SystemThemeService.launchAtLoginNotifier.value = true;
        await tester.pumpAndSettle();
        expect(container.read(launchAtLoginProvider), isTrue);
        expect(SettingsStore.launchAtLogin, isTrue);

        // Toggle "Keep Running in Background" off via UI tap
        await tester.tap(find.text('Keep Running in Background'));
        await tester.pumpAndSettle();
        expect(container.read(keepInBackgroundProvider), isFalse);
        expect(SettingsStore.keepInBackground, isFalse);

        // Simulate native macOS Menu Bar toggling "Keep Running in Background" back on
        SystemThemeService.keepInBackgroundNotifier.value = true;
        await tester.pumpAndSettle();
        expect(container.read(keepInBackgroundProvider), isTrue);
        expect(SettingsStore.keepInBackground, isTrue);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  });
}
