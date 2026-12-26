import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/settings/providers/settings_provider.dart';
import 'package:nexxpass/features/settings/screens/preferences_settings_screen.dart';
import 'package:nexxpass/features/settings/screens/security_settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexxpass/widgets/app_switch.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
  });

  group('PreferencesSettingsScreen - Theme & UI Settings', () {
    testWidgets(
      'renders theme options and updates themeModeProvider and store',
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

        expect(find.text('THEME & APPEARANCE'), findsOneWidget);
        expect(find.text('System default'), findsOneWidget);
        expect(find.text('Dark mode'), findsOneWidget);
        expect(find.text('Light mode'), findsOneWidget);

        // Default is system
        expect(container.read(themeModeProvider), ThemeMode.system);

        // Tap Light mode
        await tester.tap(find.text('Light mode'));
        await tester.pumpAndSettle();

        expect(container.read(themeModeProvider), ThemeMode.light);
        expect(SettingsStore.themeMode, 'light');

        // Tap Dark mode
        await tester.tap(find.text('Dark mode'));
        await tester.pumpAndSettle();

        expect(container.read(themeModeProvider), ThemeMode.dark);
        expect(SettingsStore.themeMode, 'dark');
      },
    );
  });

  group('SecuritySettingsScreen - Clipboard & Favicon Settings', () {
    testWidgets('renders clipboard auto-clear and website favicon settings', (
      tester,
    ) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: SecuritySettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      final sectionFinder = find.text('CLIPBOARD & DATA PRIVACY');
      await tester.scrollUntilVisible(sectionFinder, 200);
      expect(sectionFinder, findsOneWidget);

      // The list builds rows lazily: scroll to each before checking it.
      final clipFinder = find.text('Clipboard auto-clear');
      await tester.scrollUntilVisible(clipFinder, 200);
      expect(clipFinder, findsOneWidget);

      final iconFinder = find.text('Show website icons');
      await tester.scrollUntilVisible(iconFinder, 200);
      expect(iconFinder, findsOneWidget);

      // Toggle website icons switch
      final iconTile = find.ancestor(
        of: find.text('Show website icons'),
        matching: find.byType(AppSwitchListTile),
      );
      await tester.scrollUntilVisible(iconTile, 200);
      await tester.ensureVisible(iconTile);
      await tester.pumpAndSettle();
      final iconSwitch = find.descendant(
        of: iconTile,
        matching: find.byType(AppSwitch),
      );
      await tester.tap(iconSwitch);
      await tester.pumpAndSettle();

      expect(container.read(websiteIconsEnabledProvider), isTrue);
      expect(SettingsStore.websiteIcons, isTrue);
    });
  });
}
