import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/autofill/autofill_bridge.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/autofill/screens/autofill_settings_screen.dart';

import '../../helpers/autofill_platform_service_fake.dart';

import 'package:nexxpass/widgets/app_switch.dart';

void main() {
  group('NexxPass Autofill Settings Screen', () {
    tearDown(() {
      // Restore the real service so later tests never use the fake.
      AutofillPlatformService.instance = const ChannelAutofillPlatformService();
    });

    Widget wrap(FakeAutofillPlatformService service) {
      AutofillPlatformService.instance = service;
      return const ProviderScope(
        child: MaterialApp(home: AutofillSettingsScreen()),
      );
    }

    testWidgets('shows NexxPass as the active provider when enabled', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(wrap(FakeAutofillPlatformService(active: true)));
      await tester.pumpAndSettle();

      expect(
        find.text('NexxPass is the active autofill provider.'),
        findsOneWidget,
      );
      expect(find.text('Open Android autofill settings'), findsOneWidget);
      expect(find.text('Suggest credentials in other apps'), findsOneWidget);
    });

    testWidgets('prompts to enable in Android Settings when not active', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(wrap(FakeAutofillPlatformService(active: false)));
      await tester.pumpAndSettle();

      expect(
        find.text('Not active. Enable NexxPass in Android Settings.'),
        findsOneWidget,
      );
      expect(find.text('Enable in Android Settings'), findsOneWidget);
    });

    testWidgets('open settings button opens Android autofill settings', (
      WidgetTester tester,
    ) async {
      final fake = FakeAutofillPlatformService(active: true);
      await tester.pumpWidget(wrap(fake));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Android autofill settings'));
      await tester.pumpAndSettle();

      expect(fake.openSettingsCalls, 1);
    });

    testWidgets('macOS settings omit browser and shortcut information', (
      WidgetTester tester,
    ) async {
      AutofillPlatformService.instance = FakeAutofillPlatformService();
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.macOS),
            home: AutofillSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Auto-fill Passwords & Credentials'), findsOneWidget);
      expect(find.text('Passkeys & FIDO2 WebAuthn Requests'), findsOneWidget);
      expect(find.text('BROWSER EXTENSION & INTEGRATION'), findsNothing);
      expect(find.text('Browser Extension & Native Messaging'), findsNothing);
      expect(find.text('SECURITY & SHORTCUTS'), findsNothing);
      expect(find.text('Phishing Protection & Domain Matching'), findsNothing);
      expect(find.textContaining('Quick Search & Copy'), findsNothing);
    });

    testWidgets('fill toggle persists through the service', (
      WidgetTester tester,
    ) async {
      final fake = FakeAutofillPlatformService(fillEnabled: true);
      await tester.pumpWidget(wrap(fake));
      await tester.pumpAndSettle();

      final toggle = find.byType(AppSwitchListTile).first;
      expect(tester.widget<AppSwitchListTile>(toggle).value, isTrue);

      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(fake.fillEnabled, isFalse);
      expect(fake.openSettingsCalls, 0);
    });

    testWidgets('a browser not handing forms to NexxPass is pointed out', (
      WidgetTester tester,
    ) async {
      final fake = FakeAutofillPlatformService(active: true)
        ..browsers = const [
          BrowserAutofillMode(
            packageName: 'com.android.chrome',
            label: 'Chrome',
            usesAutofillService: false,
          ),
          BrowserAutofillMode(
            packageName: 'com.brave.browser',
            label: 'Brave',
            usesAutofillService: true,
          ),
        ];
      await tester.pumpWidget(wrap(fake));
      await tester.pumpAndSettle();

      expect(find.text("Chrome isn't using NexxPass"), findsOneWidget);
      expect(find.textContaining('Brave'), findsNothing);

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(fake.openedBrowsers, ['com.android.chrome']);
    });

    testWidgets('offer to save persists through the service', (
      WidgetTester tester,
    ) async {
      final fake = FakeAutofillPlatformService()..saveOffers = false;
      await tester.pumpWidget(wrap(fake));
      await tester.pumpAndSettle();

      final toggle = find.byKey(const Key('autofill_save_offers'));
      expect(tester.widget<AppSwitchListTile>(toggle).value, isFalse);

      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(fake.saveOffers, isTrue);
      expect(tester.widget<AppSwitchListTile>(toggle).value, isTrue);
    });

    testWidgets('suggestion style switches between keyboard and below field', (
      WidgetTester tester,
    ) async {
      // The whole settings list on screen at once (it is lazily built).
      tester.view.physicalSize = const Size(1080, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fake = FakeAutofillPlatformService(inlineSuggestions: true);
      await tester.pumpWidget(wrap(fake));
      await tester.pumpAndSettle();

      expect(find.text('Suggestion style'), findsOneWidget);
      expect(find.textContaining('Keyboard toolbar'), findsOneWidget);

      await tester.tap(find.text('Below field'));
      await tester.pumpAndSettle();

      // The native preference follows the choice, and the subtitle explains
      // the dropdown mode.
      expect(fake.inlineSuggestions, isFalse);
      expect(find.textContaining('Below the field'), findsOneWidget);

      await tester.tap(find.text('Keyboard'));
      await tester.pumpAndSettle();

      expect(fake.inlineSuggestions, isTrue);
      expect(find.textContaining('Keyboard toolbar'), findsOneWidget);
    });

    testWidgets('apps go on the one blocklist, picked from installed apps', (
      WidgetTester tester,
    ) async {
      // The whole settings list on screen at once (it is lazily built).
      tester.view.physicalSize = const Size(1080, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SettingsStore.captureBlacklist = const [];
      addTearDown(() => SettingsStore.captureBlacklist = const []);
      final fake = FakeAutofillPlatformService()
        ..installedApps = [
          {'packageName': 'com.mybank.mobile', 'label': 'My Bank'},
        ];
      final previous = AutofillPlatformService.instance;
      AutofillPlatformService.instance = fake;
      addTearDown(() => AutofillPlatformService.instance = previous);
      await tester.pumpWidget(wrap(fake));
      await tester.pumpAndSettle();

      // No second list: Autofill opens the same blocklist as Security.
      expect(find.text('Excluded apps'), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('autofill_blocklist')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('autofill_blocklist')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('blocklist_add_app')));
      await tester.pumpAndSettle();
      expect(find.text('My Bank'), findsOneWidget);
      await tester.tap(find.text('My Bank'));
      await tester.pumpAndSettle();

      expect(SettingsStore.captureBlacklist, ['com.mybank.mobile']);
      expect(find.text('com.mybank.mobile'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove'));
      await tester.pumpAndSettle();
      expect(SettingsStore.captureBlacklist, isEmpty);
    });

    test('former excluded apps move onto the blocklist once', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SettingsStore.captureBlacklist = const ['bank.example'];
      addTearDown(() => SettingsStore.captureBlacklist = const []);
      final fake = FakeAutofillPlatformService()
        ..excludedPackages = ['com.mybank.mobile'];
      final previous = AutofillPlatformService.instance;
      AutofillPlatformService.instance = fake;
      addTearDown(() => AutofillPlatformService.instance = previous);

      await moveExcludedAppsToBlocklist();

      expect(SettingsStore.captureBlacklist, [
        'bank.example',
        'com.mybank.mobile',
      ]);
      expect(fake.excludedPackages, isEmpty, reason: 'old list emptied');
      await moveExcludedAppsToBlocklist();
      expect(SettingsStore.captureBlacklist, hasLength(2));
    });
  });
}
