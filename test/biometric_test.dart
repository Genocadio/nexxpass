import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/errors/vault_errors.dart';
import 'package:nexxpass/app/app.dart';
import 'package:nexxpass/features/biometric/providers/biometric_providers.dart';
import 'package:nexxpass/features/settings/screens/settings_screen.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import 'package:nexxpass/features/autofill/autofill_platform_service.dart';

import 'helpers/autofill_platform_service_fake.dart';
import 'helpers/biometric_unlock_service_fake.dart';
import 'helpers/vault_service_fake.dart';

import 'package:nexxpass/core/utils/platform_ui.dart';
import 'package:nexxpass/widgets/app_switch.dart';
import 'package:nexxpass/widgets/macos_ui_ref_kit.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/system_theme_service.dart';

const _pw = 'testpassword123';

/// The quick-unlock switch is named for Touch ID on macOS and for biometrics
/// everywhere else (see SecuritySettingsScreen).
String get _quickUnlockLabel =>
    isMacOSUi ? 'Unlock with Touch ID' : 'Use biometrics to unlock';

/// Populates the fake vault with an enrolled biometric slot + meta and a fresh
/// master-password unlock timestamp, then locks it. `forceRequireMaster` can
/// override the re-verification policy for the "requires master password"
/// scenario.
Future<FakeVaultService> _prepEnrolledVault({
  bool forceRequireMaster = false,
}) async {
  final vault = FakeVaultService(hasVault: true);
  vault.forceRequireMaster = forceRequireMaster;
  await vault.unlockVault(Uint8List.fromList(_pw.codeUnits));
  final s = await vault.enrollBiometricSlot(Uint8List.fromList(_pw.codeUnits));
  await vault.saveBiometricMeta(
    keyAlias: 'fake-key',
    gcmIv: Uint8List.fromList([7, 7, 7, 7]),
    wrappedSecret: Uint8List.fromList(s),
    enrolledAt: 0,
    backing: 'software',
  );
  await vault.lockVault();
  return vault;
}

ProviderScope _app(FakeBiometricUnlockService bio) {
  return ProviderScope(
    overrides: [biometricUnlockServiceProvider.overrideWithValue(bio)],
    child: const NexxPassApp(),
  );
}

void main() {
  // These test the full Mac interface: a team-signed copy, so AutoFill and
  // Touch ID unlock are offered (docs/macos-no-devlicense.md).
  setUp(() => SystemThemeService.macTeamSigned.value = true);
  tearDown(() => SystemThemeService.macTeamSigned.value = false);
  setUp(() {
    AutofillPlatformService.instance = FakeAutofillPlatformService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  group('Biometric unlock (unlock screen)', () {
    testWidgets('auto-unlocks when enrolled and policy allows quick unlock', (
      tester,
    ) async {
      final vault = await _prepEnrolledVault();
      VaultService.instance = vault;

      final bio = FakeBiometricUnlockService(available: true, enrolled: true);
      await bio.enroll(
        secret: Uint8List.fromList(List<int>.generate(32, (i) => 0x40 + i)),
        allowDeviceCredential: false,
      );

      await tester.pumpWidget(_app(bio));
      await tester.pumpAndSettle();

      // Biometric path ran and the vault opened without typing a password —
      // the home dashboard renders its (folder-less, empty) state: the
      // folder pill and the centered button both offer to make the first
      // folder.
      expect(bio.unlockCalls, 1);
      expect(vault.isUnlocked(), isTrue);
      // The vault home renders its dashboard in both the mobile dock layout
      // and the desktop sidebar layout; assert the screen, not layout copy.
      expect(find.byType(VaultHomeScreen), findsOneWidget);
    });

    testWidgets('does not auto-unlock when re-verification is required', (
      tester,
    ) async {
      final vault = await _prepEnrolledVault(forceRequireMaster: true);
      VaultService.instance = vault;

      final bio = FakeBiometricUnlockService(available: true, enrolled: true);

      await tester.pumpWidget(_app(bio));
      await tester.pumpAndSettle();

      expect(bio.unlockCalls, 0);
      expect(vault.isUnlocked(), isFalse);
      // The unlock screen now labels the password field directly instead of
      // showing a separate explanatory paragraph.
      expect(find.text('Master password'), findsOneWidget);
      // A manual quick-unlock button is still available (it is the
      // fingerprint icon in the password field, so it carries a tooltip).
      expect(find.byTooltip('Unlock with biometrics'), findsOneWidget);
    });

    testWidgets('handles Keystore invalidation by tearing enrolment down', (
      tester,
    ) async {
      final vault = await _prepEnrolledVault();
      VaultService.instance = vault;

      final bio = FakeBiometricUnlockService(available: true, enrolled: true);
      bio.failUnlockWithInvalidated = true;
      await bio.enroll(
        secret: Uint8List.fromList(List<int>.generate(32, (i) => 0x40 + i)),
        allowDeviceCredential: false,
      );

      await tester.pumpWidget(_app(bio));
      await tester.pumpAndSettle();

      // Invited to re-enrol; the stale slot and meta were removed and the
      // vault stayed locked.
      expect(vault.hasBiometricSlot, isFalse);
      expect(vault.storedBiometricMeta, isNull);
      expect(bio.enrolled, isFalse);
      expect(vault.isUnlocked(), isFalse);
      // The unlock screen now labels the password field directly instead of
      // showing a separate explanatory paragraph.
      expect(find.text('Master password'), findsOneWidget);
    });
  });

  group('Quick unlock settings', () {
    testWidgets('enabling quick unlock verifies master password and seals', (
      tester,
    ) async {
      final vault = FakeVaultService(hasVault: true);
      await vault.unlockVault(Uint8List.fromList(_pw.codeUnits));
      VaultService.instance = vault;

      final bio = FakeBiometricUnlockService(available: true, enrolled: false);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            biometricUnlockServiceProvider.overrideWithValue(bio),
            biometricAvailableProvider.overrideWith((ref) => true),
          ],
          child: const MaterialApp(home: SecuritySettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text(_quickUnlockLabel),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      // The frosted app bar overlays the top of the scroll view, so drive the
      // switch through its callback instead of tapping a label under it.
      tester
          .widget<AppSwitchListTile>(
            find.widgetWithText(AppSwitchListTile, _quickUnlockLabel),
          )
          .onChanged!(true);
      await tester.pumpAndSettle();

      // Master-password re-entry dialog appears.
      expect(find.text('Confirm Master Password'), findsOneWidget);

      // A wrong password is reported in the dialog, which stays open, and
      // the biometric prompt never shows.
      await tester.enterText(find.byType(TextField).last, 'not-the-password');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Confirm Master Password'), findsOneWidget);
      expect(
        find.text(const InvalidMasterPasswordError().userMessage),
        findsOneWidget,
      );
      expect(bio.enrollCalls, 0);
      expect(vault.hasBiometricSlot, isFalse);

      await tester.enterText(find.byType(TextField).last, _pw);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      // Biometric prompt simulated, secret sealed, meta + slot saved.
      expect(bio.enrollCalls, 1);
      expect(bio.enrolled, isTrue);
      expect(vault.hasBiometricSlot, isTrue);
      expect(vault.storedBiometricMeta, isNotNull);
      // Toggle now reflects enrolled state.
      final toggle = tester.widget<AppSwitchListTile>(
        find.widgetWithText(AppSwitchListTile, _quickUnlockLabel),
      );
      expect(toggle.value, isTrue);
    });

    testWidgets('disabling quick unlock destroys the key and clears state', (
      tester,
    ) async {
      final vault = FakeVaultService(hasVault: true);
      await vault.unlockVault(Uint8List.fromList(_pw.codeUnits));
      final s = await vault.enrollBiometricSlot(
        Uint8List.fromList(_pw.codeUnits),
      );
      await vault.saveBiometricMeta(
        keyAlias: 'fake-key',
        gcmIv: Uint8List.fromList([1, 1, 1]),
        wrappedSecret: Uint8List.fromList(s),
        enrolledAt: 0,
        backing: 'software',
      );
      VaultService.instance = vault;

      final bio = FakeBiometricUnlockService(available: true, enrolled: true);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            biometricUnlockServiceProvider.overrideWithValue(bio),
            biometricEnrolledProvider.overrideWith((ref) => true),
          ],
          child: const MaterialApp(home: SecuritySettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text(_quickUnlockLabel),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      // Same as above: invoke the switch callback rather than tapping through
      // the floating frosted header.
      tester
          .widget<AppSwitchListTile>(
            find.widgetWithText(AppSwitchListTile, _quickUnlockLabel),
          )
          .onChanged!(false);
      await tester.pumpAndSettle();

      expect(bio.destroyCalls, 1);
      expect(bio.enrolled, isFalse);
      expect(vault.hasBiometricSlot, isFalse);
      expect(vault.storedBiometricMeta, isNull);
      // Toggle now reflects enrolled state.
      final toggle = tester.widget<AppSwitchListTile>(
        find.widgetWithText(AppSwitchListTile, _quickUnlockLabel),
      );
      expect(toggle.value, isFalse);
    });
  });

  group('Apple Watch unlock (macOS)', () {
    final macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

    setUp(() => SettingsStore.watchUnlock = false);

    Future<FakeVaultService> enrolledVault() async {
      final vault = FakeVaultService(hasVault: true);
      await vault.unlockVault(Uint8List.fromList(_pw.codeUnits));
      final s = await vault.enrollBiometricSlot(
        Uint8List.fromList(_pw.codeUnits),
      );
      await vault.saveBiometricMeta(
        keyAlias: 'fake-key',
        gcmIv: Uint8List.fromList([1, 1, 1]),
        wrappedSecret: Uint8List.fromList(s),
        enrolledAt: 0,
        backing: 'software',
      );
      VaultService.instance = vault;
      return vault;
    }

    Future<void> pumpPane(
      WidgetTester tester,
      FakeBiometricUnlockService bio, {
      required bool enrolled,
    }) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            biometricUnlockServiceProvider.overrideWithValue(bio),
            biometricAvailableProvider.overrideWith((ref) => true),
            biometricEnrolledProvider.overrideWith((ref) => enrolled),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SecuritySettingsScreen(showAppBar: false)),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    AppSwitch watchSwitch(WidgetTester tester) => tester.widget<AppSwitch>(
      find.descendant(
        of: find.widgetWithText(MacosSettingsRow, 'Also allow Apple Watch'),
        matching: find.byType(AppSwitch),
      ),
    );

    testWidgets('refuses when no Watch can approve', (tester) async {
      await enrolledVault();
      final bio = FakeBiometricUnlockService(available: true, enrolled: true);
      await pumpPane(tester, bio, enrolled: true);

      watchSwitch(tester).onChanged!(true);
      await tester.pumpAndSettle();
      expect(find.textContaining('No Apple Watch can approve'), findsOneWidget);
      expect(bio.enrollCalls, 0);
      expect(SettingsStore.watchUnlock, isFalse);
      expect(watchSwitch(tester).value, isFalse);
    }, variant: macOS);

    testWidgets(
      'with Touch ID on, turning it on enrolls again with the Watch',
      (tester) async {
        final vault = await enrolledVault();
        final bio = FakeBiometricUnlockService(available: true, enrolled: true)
          ..watchAvailable = true;
        await pumpPane(tester, bio, enrolled: true);

        watchSwitch(tester).onChanged!(true);
        await tester.pumpAndSettle();
        expect(find.text('Confirm Master Password'), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, _pw);
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();

        expect(bio.enrollCalls, 1);
        expect(bio.lastAllowWatch, isTrue);
        expect(SettingsStore.watchUnlock, isTrue);
        expect(watchSwitch(tester).value, isTrue);
        expect(vault.hasBiometricSlot, isTrue);
        expect(vault.storedBiometricMeta, isNotNull);
      },
      variant: macOS,
    );

    testWidgets('a cancelled re-enrolment turns quick unlock off cleanly', (
      tester,
    ) async {
      final vault = await enrolledVault();
      final bio = FakeBiometricUnlockService(available: true, enrolled: true)
        ..watchAvailable = true
        ..failEnrollWithCancelled = true;
      await pumpPane(tester, bio, enrolled: true);

      watchSwitch(tester).onChanged!(true);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, _pw);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();

      // The slot secret was replaced, so the old key opens nothing: quick
      // unlock is removed rather than left half-working.
      expect(bio.destroyCalls, 1);
      expect(vault.hasBiometricSlot, isFalse);
      expect(vault.storedBiometricMeta, isNull);
      expect(SettingsStore.watchUnlock, isFalse);
      expect(
        find.textContaining('Touch ID unlock was turned off'),
        findsOneWidget,
      );
    }, variant: macOS);

    testWidgets('with Touch ID off, it is saved for the next enrolment', (
      tester,
    ) async {
      final vault = FakeVaultService(hasVault: true);
      await vault.unlockVault(Uint8List.fromList(_pw.codeUnits));
      VaultService.instance = vault;
      final bio = FakeBiometricUnlockService(available: true, enrolled: false)
        ..watchAvailable = true;
      await pumpPane(tester, bio, enrolled: false);

      watchSwitch(tester).onChanged!(true);
      await tester.pumpAndSettle();
      expect(find.text('Confirm Master Password'), findsNothing);
      expect(bio.enrollCalls, 0);
      expect(SettingsStore.watchUnlock, isTrue);

      // Turning Touch ID on now seals the key with the Watch allowed.
      tester
          .widget<AppSwitch>(
            find.descendant(
              of: find.widgetWithText(MacosSettingsRow, 'Unlock with Touch ID'),
              matching: find.byType(AppSwitch),
            ),
          )
          .onChanged!(true);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, _pw);
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(bio.enrollCalls, 1);
      expect(bio.lastAllowWatch, isTrue);
    }, variant: macOS);
  });
}
