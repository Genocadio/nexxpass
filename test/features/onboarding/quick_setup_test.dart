import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/features/biometric/providers/biometric_providers.dart';
import 'package:nexxpass/features/onboarding/screens/quick_setup_screen.dart';
import 'package:nexxpass/features/onboarding/setup_password_hold.dart';
import 'package:nexxpass/services/system_theme_service.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/biometric_unlock_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

const _pw = 'testpassword123';

/// The step after creating a vault: optional items, quick unlock without a
/// second typing, and the typed password never kept longer than needed.
void main() {
  late FakeVaultService vault;
  late FakeBiometricUnlockService bio;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    vault = FakeVaultService(hasVault: true, unlockPassword: _pw);
    await vault.unlockVault(Uint8List.fromList(_pw.codeUnits));
    VaultService.instance = vault;
    bio = FakeBiometricUnlockService(available: true, enrolled: false);
  });

  tearDown(SetupPasswordHold.clear);

  /// Holds the password as the create screen does and returns the bytes,
  /// so a test can check they were zeroed.
  Uint8List holdPassword() {
    final bytes = Uint8List.fromList(_pw.codeUnits);
    SetupPasswordHold.hold(bytes);
    return bytes;
  }

  bool zeroed(Uint8List bytes) => bytes.every((b) => b == 0);

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [biometricUnlockServiceProvider.overrideWithValue(bio)],
        child: const MaterialApp(home: QuickSetupScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('quick unlock uses the password just typed, once', (
    tester,
  ) async {
    final held = holdPassword();
    await open(tester);
    expect(find.text('Your vault is ready'), findsOneWidget);
    expect(find.byKey(const Key('quick_setup_unlock')), findsOneWidget);

    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(find.text('Confirm Master Password'), findsNothing);
    expect(bio.enrollCalls, 1);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    expect(zeroed(held), isTrue, reason: 'used, then zeroed');
  });

  testWidgets('opening another item drops the held password', (tester) async {
    final held = holdPassword();
    await open(tester);
    await tester.tap(find.text('Import'));
    await tester.pumpAndSettle();
    expect(zeroed(held), isTrue);
  });

  testWidgets('leaving the step zeroes the held password', (tester) async {
    final held = holdPassword();
    await open(tester);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(zeroed(held), isTrue);
  });

  testWidgets('without a held password, quick unlock asks for it', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(find.text('Confirm Master Password'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, _pw);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(bio.enrollCalls, 1);
  });

  testWidgets(
    'an unsigned Mac release offers the browser extension, not Touch ID',
    (tester) async {
      SystemThemeService.macTeamSigned.value = false;
      SystemThemeService.macDebugBuild.value = false;
      await open(tester);
      expect(find.byKey(const Key('quick_setup_unlock')), findsNothing);
      expect(find.text('Fill passwords in your browser'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
