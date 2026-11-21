import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
    AutofillPlatformService.instance = FakeAutofillPlatformService();
    TotpService.instance = FakeTotpService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
    TotpService.instance = RustTotpService();
  });

  Widget buildApp() {
    return const ProviderScope(
      child: MaterialApp(
        home: VaultHomeScreen(),
      ),
    );
  }

  testWidgets(
    'macOS desktop settings layout renders sidebar categories and switches detail views',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      // Tap Settings circle button in top dock
      final settingsButton = find.byTooltip('Settings (⌘,)');
      expect(settingsButton, findsOneWidget);
      await tester.tap(settingsButton);
      await tester.pumpAndSettle();

      // Verify the top dock button switches to Home / Vault button
      expect(find.byTooltip('Vault (Home)'), findsOneWidget);
      expect(find.text('SETTINGS'), findsOneWidget);
      expect(find.text('Security'), findsWidgets);
      expect(find.text('Backup & Cloud Sync'), findsWidgets);
      expect(find.text('Preferences & Display'), findsWidgets);
      expect(find.text('Import & Export'), findsWidgets);
      expect(find.text('AutoFill & Passkeys'), findsWidgets);
      expect(find.text('About NexxPass'), findsWidgets);

      // Verify default selected is Security settings
      expect(find.text('Change master password'), findsOneWidget);

      // Tap Preferences & Display in settings sidebar
      final preferencesItem = find.widgetWithText(InkWell, 'Preferences & Display');
      await tester.tap(preferencesItem);
      await tester.pumpAndSettle();

      // Preferences view should now be shown in the detail pane
      expect(find.text('System default'), findsOneWidget);
      expect(find.text('THEME & APPEARANCE'), findsOneWidget);

      // Tap About NexxPass in settings sidebar
      final aboutItem = find.widgetWithText(InkWell, 'About NexxPass');
      await tester.tap(aboutItem);
      await tester.pumpAndSettle();

      // About view should now be shown in the detail pane
      expect(find.text('Version 0.1.0'), findsOneWidget);
      expect(find.text('ARCHITECTURE & ENCRYPTION'), findsOneWidget);

      // Tap Home / Vault button in top dock to return to vault
      final homeButton = find.byTooltip('Vault (Home)');
      await tester.tap(homeButton);
      await tester.pumpAndSettle();

      // Should be back to Vault
      expect(find.byTooltip('Vault (Home)'), findsNothing);
      expect(find.byTooltip('Settings (⌘,)'), findsOneWidget);
      expect(find.text('VAULT'), findsOneWidget);
    },
  );
}
