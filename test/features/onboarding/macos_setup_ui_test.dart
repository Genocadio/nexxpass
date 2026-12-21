import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/authentication/screens/create_vault_screen.dart';
import 'package:nexxpass/features/authentication/screens/unlock_screen.dart';
import 'package:nexxpass/features/onboarding/screens/initial_sync_screen.dart';
import 'package:nexxpass/features/onboarding/screens/link_account_screen.dart';
import 'package:nexxpass/features/onboarding/screens/onboarding_screen.dart';
import 'package:nexxpass/features/settings/screens/sync_setup_wizard_screen.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/widgets/ambient_auth_backdrop.dart';
import 'package:nexxpass/widgets/desktop_title_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  final macOs = TargetPlatformVariant.only(TargetPlatform.macOS);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.init();
    SettingsStore.syncSecretsReadOverride = () async => null;
    SettingsStore.syncSecretsWriteOverride = (_) async {};
    VaultService.instance = FakeVaultService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
  });

  Future<void> verifyScreenOnMac(
    WidgetTester tester, {
    required Widget screen,
    required Brightness brightness,
    Size windowSize = const Size(760, 540),
  }) async {
    await tester.binding.setSurfaceSize(windowSize);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ThemeData(
            brightness: brightness,
            platform: TargetPlatform.macOS,
          ),
          home: screen,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));

    expect(tester.takeException(), isNull);
    expect(find.byType(AmbientAuthBackdrop), findsOneWidget);

    final titleBars = tester.widgetList<DesktopTitleBar>(
      find.byType(DesktopTitleBar),
    );
    expect(titleBars, isNotEmpty);
    for (final bar in titleBars) {
      expect(bar.transparent, isTrue);
    }
  }

  for (final brightness in [Brightness.light, Brightness.dark]) {
    final mode = brightness == Brightness.dark ? 'dark' : 'light';

    testWidgets('all macOS setup & auth screens render cleanly ($mode mode)', (
      tester,
    ) async {
      await verifyScreenOnMac(
        tester,
        screen: const OnboardingScreen(),
        brightness: brightness,
      );
      await verifyScreenOnMac(
        tester,
        screen: const CreateVaultScreen(),
        brightness: brightness,
      );
      await verifyScreenOnMac(
        tester,
        screen: const LinkAccountScreen(enablePolling: false),
        brightness: brightness,
      );
      await verifyScreenOnMac(
        tester,
        screen: InitialSyncScreen(
          syncRunner: () => Completer<SyncState>().future,
        ),
        brightness: brightness,
      );
      await verifyScreenOnMac(
        tester,
        screen: const SyncSetupWizardScreen(),
        brightness: brightness,
      );

      VaultService.instance = FakeVaultService(hasVault: true);
      await verifyScreenOnMac(
        tester,
        screen: const UnlockScreen(),
        brightness: brightness,
      );
    }, variant: macOs);
  }

  testWidgets('macOS onboarding push navigation allows going back cleanly', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final router = GoRouter(
      initialLocation: '/onboarding',
      routes: [
        GoRoute(
          path: '/onboarding',
          builder: (_, _) => const OnboardingScreen(),
        ),
        GoRoute(
          path: '/create-vault',
          builder: (_, _) => const CreateVaultScreen(),
        ),
        GoRoute(
          path: '/link-account',
          builder: (_, _) => const LinkAccountScreen(enablePolling: false),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          theme: ThemeData(platform: TargetPlatform.macOS),
          routerConfig: router,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));

    // New Account (selected by default) -> Continue -> Back to Onboarding
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a master password'), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Existing Account'), findsOneWidget);

    // Select Existing Account -> Continue -> Back to Onboarding
    await tester.tap(find.text('Existing Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Pair with Active Device'), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('New Account'), findsOneWidget);

    router.dispose();
  }, variant: macOs);
}
