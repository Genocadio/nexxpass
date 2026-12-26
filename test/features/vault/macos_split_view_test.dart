import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/features/vault/screens/trash_screen.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/services/system_theme_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  // These test the full Mac interface: a team-signed copy, so AutoFill and
  // Touch ID unlock are offered (docs/macos-no-devlicense.md).
  setUp(() => SystemThemeService.macTeamSigned.value = true);
  tearDown(() => SystemThemeService.macTeamSigned.value = false);
  const macOs = TargetPlatformVariant({TargetPlatform.macOS});

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<FakeVaultService> seedVault() async {
    final fake = FakeVaultService(hasVault: true);
    await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
    await fake.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'geno@example.com',
        password: '123', // weak
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );
    await fake.addRecord(
      rust.NewRecord(
        title: 'AWS Console',
        username: 'admin@example.com',
        password: '123', // weak + reused
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );
    VaultService.instance = fake;
    return fake;
  }

  testWidgets(
    'Vault, Detail, Password Monitor, and Settings render without overflow in macOS Split View (640x720)',
    (tester) async {
      await seedVault();
      tester.view.physicalSize = const Size(640, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Narrow Split View (< 600px content width): tapping GitHub opens single-pane detail with Back button
      await tester.tap(find.text('GitHub').first);
      await tester.pumpAndSettle();
      expect(find.text('Items'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Return to list
      await tester.tap(find.text('Items'));
      await tester.pumpAndSettle();
      expect(find.text('AWS Console'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Switch to Password Monitor via compact sidebar tooltip
      await tester.tap(find.byTooltip('Password Monitor'));
      await tester.pumpAndSettle();
      expect(find.text('Password Monitor'), findsAtLeastNWidgets(1));
      expect(find.text('Health breakdown'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Switch to Settings via compact sidebar tooltip
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('General'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: macOs,
  );

  testWidgets(
    'Password Monitor renders 2-column summary and table cleanly at wide desktop (1280x800)',
    (tester) async {
      await seedVault();
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Password Monitor'));
      await tester.pumpAndSettle();

      expect(find.text('Password Monitor'), findsAtLeastNWidgets(1));
      expect(find.text('Health breakdown'), findsOneWidget);
      expect(find.text('Sort: Severity'), findsOneWidget);
      expect(find.text('Scan Now'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: macOs,
  );

  testWidgets(
    'Dark mode Split View renders Vault, Monitor, Settings, Trash, and Editor cleanly without overflow',
    (tester) async {
      await seedVault();
      tester.view.physicalSize = const Size(640, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const VaultHomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Password Monitor'));
      await tester.pumpAndSettle();
      expect(find.text('Health breakdown'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      for (final tab in [
        'Security',
        'AutoFill',
        'Browsers',
        'Import & Export',
        'About',
      ]) {
        await tester.tap(find.byTooltip(tab));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
      }

      // TrashScreen in dark mode
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const TrashScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Recently Deleted'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // RecordEditScreen in dark mode
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const RecordEditScreen(uuid: null),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: macOs,
  );
}
