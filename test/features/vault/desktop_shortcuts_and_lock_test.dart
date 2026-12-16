import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nexxpass/app/router.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/authentication/providers/auth_provider.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/widgets/desktop_sidebar_surface.dart';
import 'package:nexxpass/services/system_theme_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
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

  testWidgets(
    'Top bar Lock Button locks vault, clears session, and routes to /unlock',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fake = FakeVaultService(hasVault: true);
      await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
      await fake.addRecord(
        rust.NewRecord(
          title: 'GitHub',
          username: 'user@github.com',
          password: 'password123',
          tags: [],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],
        ),
      );
      VaultService.instance = fake;

      await tester.pumpWidget(buildTestApp());
      await tester.pumpAndSettle();

      // Verify vault is initially unlocked
      expect(fake.isUnlocked(), isTrue);

      // Locate Lock Button on top bar (tooltip: 'Lock Vault (⌘L)')
      final lockButtonFinder = find.byTooltip('Lock Vault (⌘L)');
      expect(lockButtonFinder, findsOneWidget);

      // Tap the Lock Button
      await tester.tap(lockButtonFinder);
      await tester.pumpAndSettle();

      // Verify vault is now locked and user routed to /unlock
      expect(fake.isUnlocked(), isFalse);
      expect(find.text('Unlock Screen Mock'), findsOneWidget);
    },
  );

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
  });

  testWidgets('⌘, shortcut toggles Settings view and Escape returns to Vault', (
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

    // Press ⌘, to open Settings
    await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
    await tester.pumpAndSettle();

    // Verify Settings breadcrumb or categories exist
    expect(find.text('Settings'), findsWidgets);

    // Press Escape to return to Vault
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // Verify back on Vault view
    expect(find.byType(TextField), findsWidgets);
  });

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
  });

  testWidgets('vault and settings use the shared desktop sidebar surface', (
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

    expect(find.byType(DesktopSidebarSurface), findsOneWidget);
    expect(find.text('VAULT'), findsOneWidget);

    await tester.tap(find.byTooltip('Settings (⌘,)'));
    await tester.pumpAndSettle();

    expect(find.byType(DesktopSidebarSurface), findsOneWidget);
    expect(find.text('SETTINGS'), findsOneWidget);
    expect(find.text('AutoFill & Passkeys'), findsOneWidget);
  });

  testWidgets(
    'collapsing desktop sidebars keeps a compact centered icon dock',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SettingsStore.desktopSidebarCollapsed = false;
      final fake = FakeVaultService(hasVault: true);
      await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
      VaultService.instance = fake;

      await tester.pumpWidget(buildTestApp());
      await tester.pumpAndSettle();

      var sidebar = find.byType(DesktopSidebarSurface);
      expect(tester.widget<DesktopSidebarSurface>(sidebar).width, 240);
      expect(
        find.descendant(
          of: sidebar,
          matching: find.byType(SingleChildScrollView),
        ),
        findsOneWidget,
      );
      final vaultMenuTop = tester.getRect(find.text('VAULT')).top;
      final vaultMenuBottom = tester
          .getRect(find.text('Security Health'))
          .bottom;
      expect((vaultMenuTop + vaultMenuBottom) / 2, closeTo(429, 24));
      var allTile = find
          .ancestor(
            of: find.descendant(of: sidebar, matching: find.text('All')),
            matching: find.byType(Container),
          )
          .first;
      expect(
        (tester.widget<Container>(allTile).decoration! as BoxDecoration)
            .borderRadius,
        BorderRadius.circular(10),
      );

      await tester.tap(find.byTooltip('Collapse Sidebar (⌘\\)'));
      await tester.pumpAndSettle();

      sidebar = find.byType(DesktopSidebarSurface);
      expect(tester.widget<DesktopSidebarSurface>(sidebar).width, 84);
      expect(
        find.descendant(
          of: sidebar,
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
      expect(find.byTooltip('All'), findsOneWidget);
      expect(find.byTooltip('Security Health'), findsOneWidget);
      allTile = find
          .descendant(
            of: find.byTooltip('All'),
            matching: find.byType(Container),
          )
          .first;
      expect(
        (tester.widget<Container>(allTile).decoration! as BoxDecoration)
            .borderRadius,
        BorderRadius.circular(999),
      );
      expect(find.byTooltip('Expand Sidebar (⌘\\)'), findsOneWidget);

      await tester.tap(find.byTooltip('Settings (⌘,)'));
      await tester.pumpAndSettle();

      sidebar = find.byType(DesktopSidebarSurface);
      expect(tester.widget<DesktopSidebarSurface>(sidebar).width, 84);
      expect(
        find.descendant(
          of: sidebar,
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
      expect(find.byTooltip('AutoFill & Passkeys'), findsOneWidget);
      var securityMaterial = find
          .descendant(
            of: sidebar,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Material &&
                  widget.borderRadius == BorderRadius.circular(999),
            ),
          )
          .first;
      expect(
        tester.widget<Material>(securityMaterial).borderRadius,
        BorderRadius.circular(999),
      );

      await tester.tap(find.byTooltip('Expand Sidebar (⌘\\)'));
      await tester.pumpAndSettle();

      sidebar = find.byType(DesktopSidebarSurface);
      expect(tester.widget<DesktopSidebarSurface>(sidebar).width, 240);
      expect(find.byTooltip('Collapse Sidebar (⌘\\)'), findsOneWidget);
      expect(find.text('AutoFill & Passkeys'), findsOneWidget);
      expect(
        find.descendant(
          of: sidebar,
          matching: find.byType(SingleChildScrollView),
        ),
        findsOneWidget,
      );
      final settingsMenuTop = tester.getRect(find.text('SETTINGS')).top;
      final settingsMenuBottom = tester
          .getRect(find.text('About NexxPass'))
          .bottom;
      expect((settingsMenuTop + settingsMenuBottom) / 2, closeTo(429, 24));
      securityMaterial = find
          .descendant(
            of: sidebar,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Material &&
                  widget.borderRadius == BorderRadius.circular(8),
            ),
          )
          .first;
      expect(
        tester.widget<Material>(securityMaterial).borderRadius,
        BorderRadius.circular(8),
      );

      tester.view.physicalSize = const Size(800, 800);
      await tester.pumpAndSettle();
      sidebar = find.byType(DesktopSidebarSurface);
      expect(tester.widget<DesktopSidebarSurface>(sidebar).width, 84);
      expect(find.byTooltip('Collapse Sidebar (⌘\\)'), findsNothing);
      expect(find.byTooltip('Expand Sidebar (⌘\\)'), findsNothing);
      expect(
        find.descendant(
          of: sidebar,
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Native macOS Application Menu Bar commands route views and lock vault',
    (WidgetTester tester) async {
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

      // 1. Dispatch 'about' menu command -> opens Settings > About NexxPass
      SystemThemeService.dispatchMenuCommand('about');
      await tester.pumpAndSettle();
      expect(find.text('About NexxPass'), findsWidgets);

      // 2. Dispatch 'import_data' menu command -> switches to Import & Export
      SystemThemeService.dispatchMenuCommand('import_data');
      await tester.pumpAndSettle();
      expect(find.text('Import & Export'), findsWidgets);

      // 3. Dispatch 'view_all' -> returns to All Vault Items
      SystemThemeService.dispatchMenuCommand('view_all');
      await tester.pumpAndSettle();
      expect(find.text('All'), findsWidgets);

      // 4. Dispatch 'lock_vault' -> locks vault and routes to /unlock
      SystemThemeService.dispatchMenuCommand('lock_vault');
      await tester.pumpAndSettle();
      expect(fake.isUnlocked(), isFalse);
      expect(find.text('Unlock Screen Mock'), findsOneWidget);
    },
  );
}
