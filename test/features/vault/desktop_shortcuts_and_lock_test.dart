import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nexxpass/app/router.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/features/authentication/providers/auth_provider.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/system_theme_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

/// Keyboard shortcuts, menu-bar commands and locking in the macOS shell.
/// Every test runs as macOS, whatever machine runs the suite.
final _macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

void main() {
  // These test the full Mac interface: a team-signed copy, so AutoFill and
  // Touch ID unlock are offered (docs/macos-no-devlicense.md).
  setUp(() => SystemThemeService.macTeamSigned.value = true);
  tearDown(() => SystemThemeService.macTeamSigned.value = false);
  TestWidgetsFlutterBinding.ensureInitialized();

  Widget buildTestApp({bool isUnlocked = true}) {
    return ProviderScope(
      overrides: [
        isUnlockedProvider.overrideWith((ref) => isUnlocked),
        appRouterProvider.overrideWithValue(
          GoRouter(
            initialLocation: '/vault',
            routes: [
              GoRoute(
                path: '/vault',
                builder: (context, state) => const VaultHomeScreen(),
              ),
              GoRoute(
                path: '/unlock',
                builder: (context, state) => const Scaffold(
                  body: Center(child: Text('Unlock Screen Mock')),
                ),
              ),
            ],
          ),
        ),
      ],
      child: Consumer(
        builder: (context, ref, _) {
          return MaterialApp.router(routerConfig: ref.watch(appRouterProvider));
        },
      ),
    );
  }

  Future<FakeVaultService> pumpShell(
    WidgetTester tester, {
    Size size = const Size(1200, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final fake = FakeVaultService(hasVault: true);
    await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
    VaultService.instance = fake;
    await tester.pumpWidget(buildTestApp());
    await tester.pumpAndSettle();
    return fake;
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
    await tester.pumpAndSettle();
  }

  testWidgets('the sidebar Lock button locks and routes to /unlock', (
    tester,
  ) async {
    final fake = await pumpShell(tester);
    expect(fake.isUnlocked(), isTrue);

    await tester.tap(find.byTooltip('Lock Vault'));
    await tester.pumpAndSettle();

    expect(fake.isUnlocked(), isFalse);
    expect(find.text('Unlock Screen Mock'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('⌘L shortcut locks vault and navigates to /unlock', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final fake = FakeVaultService(hasVault: true);
    await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
    VaultService.instance = fake;

    await tester.pumpWidget(buildTestApp());
    await tester.pumpAndSettle();

    expect(fake.isUnlocked(), isTrue);

    // Send ⌘L (Meta + L)
    await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
    await tester.pumpAndSettle();

    // Verify locked and on unlock screen
    expect(fake.isUnlocked(), isFalse);
    expect(find.text('Unlock Screen Mock'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('⌘F shortcut focuses search bar and ⌘\\ toggles sidebar', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final fake = FakeVaultService(hasVault: true);
    await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
    VaultService.instance = fake;

    await tester.pumpWidget(buildTestApp());
    await tester.pumpAndSettle();

    // Press ⌘F to focus search field
    await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
    await tester.pumpAndSettle();

    final searchFieldFinder = find.byType(TextField).first;
    final textField = tester.widget<TextField>(searchFieldFinder);
    expect(textField.focusNode?.hasFocus, isTrue);

    // Toggle sidebar using ⌘\ and verify persistence in SettingsStore
    expect(SettingsStore.desktopSidebarCollapsed, isFalse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
    await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
    await tester.pumpAndSettle();
    expect(SettingsStore.desktopSidebarCollapsed, isTrue);

    // Toggle back
    await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
    await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
    await tester.pumpAndSettle();
    expect(SettingsStore.desktopSidebarCollapsed, isFalse);
  }, variant: _macOS);

  testWidgets('⌘, opens Settings and Escape returns to the vault', (
    tester,
  ) async {
    await pumpShell(tester);

    await press(tester, LogicalKeyboardKey.comma);
    expect(find.text('Back to Vault'), findsOneWidget);
    expect(find.text('Import & Export'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Back to Vault'), findsNothing);
    expect(find.text('All Items'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('Settings lists its categories and goes back to the vault', (
    tester,
  ) async {
    await pumpShell(tester);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    for (final c in ['General', 'Security', 'Sync', 'AutoFill', 'About']) {
      expect(find.text(c), findsAtLeastNWidgets(1), reason: c);
    }

    await tester.tap(find.text('Back to Vault'));
    await tester.pumpAndSettle();
    expect(find.text('All Items'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('⌘\\ folds the sidebar to an icon rail and back', (tester) async {
    SettingsStore.desktopSidebarCollapsed = false;
    await pumpShell(tester);

    // Full sidebar: labelled items.
    expect(find.text('All Items'), findsOneWidget);
    expect(find.text('Password Monitor'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.backslash);
    // Rail: the same items, as icons named by their tooltips.
    expect(find.text('All Items'), findsNothing);
    expect(find.byTooltip('All Items'), findsOneWidget);
    expect(find.byTooltip('Password Monitor'), findsOneWidget);
    expect(find.byTooltip('Lock Vault'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.backslash);
    expect(find.text('All Items'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('a narrow window always uses the icon rail', (tester) async {
    SettingsStore.desktopSidebarCollapsed = false;
    await pumpShell(tester, size: const Size(800, 800));

    expect(find.text('All Items'), findsNothing);
    expect(find.byTooltip('All Items'), findsOneWidget);
    expect(find.byTooltip('Settings'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('menu bar commands route views and lock the vault', (
    tester,
  ) async {
    final fake = await pumpShell(tester);

    SystemThemeService.dispatchMenuCommand('about');
    await tester.pumpAndSettle();
    expect(find.text('Zero-Knowledge Vault'), findsOneWidget);

    SystemThemeService.dispatchMenuCommand('import_data');
    await tester.pumpAndSettle();
    expect(find.text('Import data'), findsOneWidget);

    SystemThemeService.dispatchMenuCommand('view_all');
    await tester.pumpAndSettle();
    expect(find.text('All Items'), findsOneWidget);

    SystemThemeService.dispatchMenuCommand('lock_vault');
    await tester.pumpAndSettle();
    expect(fake.isUnlocked(), isFalse);
    expect(find.text('Unlock Screen Mock'), findsOneWidget);
  }, variant: _macOS);
}
