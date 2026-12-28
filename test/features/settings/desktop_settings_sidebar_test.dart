import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/services/system_theme_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  // These test the full Mac interface: a team-signed copy, so AutoFill and
  // Touch ID unlock are offered (docs/macos-no-devlicense.md).
  setUp(() => SystemThemeService.macTeamSigned.value = true);
  tearDown(() => SystemThemeService.macTeamSigned.value = false);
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
    return const ProviderScope(child: MaterialApp(home: VaultHomeScreen()));
  }

  testWidgets(
    'macOS settings lists its categories and switches the detail pane',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();

      for (final c in [
        'General',
        'Security',
        'Sync',
        'AutoFill',
        'Browsers',
        'Developer',
        'Import & Export',
        'About',
      ]) {
        expect(find.text(c), findsAtLeastNWidgets(1), reason: c);
      }
      // SSH and nxp share the Developer pane instead of an entry each.
      expect(find.text('Command Line'), findsNothing);

      // General opens first.
      expect(find.text('Appearance'), findsOneWidget);

      await tester.tap(find.text('Security').first);
      await tester.pumpAndSettle();
      expect(find.text('Unlock with Touch ID'), findsOneWidget);

      await tester.tap(find.text('About').first);
      await tester.pumpAndSettle();
      expect(find.text('Zero-Knowledge Vault'), findsOneWidget);

      await tester.tap(find.text('Back to Vault'));
      await tester.pumpAndSettle();
      expect(find.text('Back to Vault'), findsNothing);
      expect(find.text('All Items'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'a Mac copy without a certificate hides AutoFill and Touch ID unlock',
    (WidgetTester tester) async {
      SystemThemeService.macTeamSigned.value = false;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();

      expect(find.text('AutoFill'), findsNothing);
      expect(find.text('Browsers'), findsAtLeastNWidgets(1));

      await tester.tap(find.text('Security').first);
      await tester.pumpAndSettle();
      expect(find.text('Unlock with Touch ID'), findsNothing);
      expect(find.text('Also allow Apple Watch'), findsNothing);
      expect(find.text('Master password'), findsOneWidget);

      // The HTTP setting lives with the browser extension now.
      await tester.tap(find.text('Browsers').first);
      // Its browser list spins while it loads, so never settles here.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.scrollUntilVisible(
        find.text('Allow insecure HTTP captures'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Allow insecure HTTP captures'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
