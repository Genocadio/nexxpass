import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/errors/vault_errors.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/authentication/screens/unlock_screen.dart';
import 'package:nexxpass/features/settings/screens/settings_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

/// Unlock-attempt throttling, from the user's side.
///
/// The Rust suite proves the backoff itself is enforced; these tests prove the
/// UI does not lie about it. The failure this guards against is subtle and
/// real: a throttled attempt never reached the KDF, so reporting "incorrect
/// password" would send the user off to retype a password that was never
/// checked.
void main() {
  group('UnlockThrottledError.userMessage', () {
    test('renders a wait in seconds under a minute', () {
      expect(
        const UnlockThrottledError(retryAfterSecs: 45).userMessage,
        'Too many failed attempts. Try again in 45 seconds.',
      );
    });

    test('rounds minutes and hours up, so an open window is never "0"', () {
      expect(
        const UnlockThrottledError(retryAfterSecs: 60).userMessage,
        'Too many failed attempts. Try again in 1 minute.',
      );
      expect(
        const UnlockThrottledError(retryAfterSecs: 90).userMessage,
        'Too many failed attempts. Try again in 2 minutes.',
      );
      expect(
        const UnlockThrottledError(retryAfterSecs: 3600).userMessage,
        'Too many failed attempts. Try again in 1 hour.',
      );
      expect(
        const UnlockThrottledError(retryAfterSecs: 3660).userMessage,
        'Too many failed attempts. Try again in 2 hours.',
      );
    });

    test('a sub-second window still reads as a wait, not as zero', () {
      expect(
        const UnlockThrottledError(retryAfterSecs: 0).userMessage,
        'Too many failed attempts. Try again in a moment.',
      );
    });
  });

  group('UnlockScreen', () {
    late FakeVaultService fakeVault;

    setUp(() {
      fakeVault = FakeVaultService(
        hasVault: true,
        unlockPassword: 'masterpassword123',
      );
      VaultService.instance = fakeVault;
    });

    tearDown(() {
      VaultService.instance = RustVaultService();
    });

    Future<void> pumpAndSubmit(WidgetTester tester) async {
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: UnlockScreen())),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'anything');
      await tester.pump();
      await tester.tap(find.byKey(const Key('unlock_submit_button')));
      await tester.pumpAndSettle();
    }

    testWidgets('reports the lockout instead of a wrong password', (
      tester,
    ) async {
      fakeVault.throttleRetryAfterSecs = 90;

      await pumpAndSubmit(tester);

      expect(
        find.text('Too many failed attempts. Try again in 2 minutes.'),
        findsOneWidget,
      );
      expect(
        find.text('Incorrect password. Please try again.'),
        findsNothing,
        reason: 'the attempt was refused before the password was checked',
      );
    });

    testWidgets('still reports a wrong password when the password is wrong', (
      tester,
    ) async {
      // Control for the test above: with no lockout, the same flow must produce
      // the ordinary message. Without this, the assertion above could pass for
      // the wrong reason.
      fakeVault.throttleRetryAfterSecs = 0;

      await pumpAndSubmit(tester);

      expect(
        find.text('Incorrect password. Please try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('Too many failed attempts'), findsNothing);
    });
  });

  group('SettingsScreen lockout policy', () {
    late FakeVaultService fakeVault;

    setUp(() async {
      fakeVault = FakeVaultService(
        hasVault: true,
        unlockPassword: 'masterpassword123',
      );
      await fakeVault.unlockVault(encodeMasterPassword('masterpassword123'));
      VaultService.instance = fakeVault;
    });

    tearDown(() {
      VaultService.instance = RustVaultService();
    });

    void useTallViewport(WidgetTester tester) {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
    }

    Future<void> scrollTo(WidgetTester tester, Finder target) async {
      await tester.scrollUntilVisible(
        target,
        100.0,
        scrollable: find.byType(Scrollable).first,
      );
    }

    testWidgets('shows the policy stored in the vault, not a default', (
      tester,
    ) async {
      await fakeVault.setUnlockPolicy(
        const rust.UnlockPolicyConfig(
          freeAttempts: 5,
          baseDelaySecs: 1,
          maxDelaySecs: 900,
        ),
      );

      useTallViewport(tester);
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: SecuritySettingsScreen())),
      );
      await tester.pumpAndSettle();

      final tile = find.widgetWithText(ListTile, 'Longest lockout wait');
      await scrollTo(tester, tile);

      expect(tile, findsOneWidget);
      expect(
        find.text('Each miss doubles the wait, up to 15 min'),
        findsOneWidget,
      );
    });

    testWidgets('a change is written through to the vault', (tester) async {
      useTallViewport(tester);
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: SecuritySettingsScreen())),
      );
      await tester.pumpAndSettle();

      final tile = find.widgetWithText(ListTile, 'Tries before a lockout');
      await scrollTo(tester, tile);
      expect(tile, findsOneWidget);

      await tester.tap(
        find.descendant(of: tile, matching: find.byType(DropdownButton<int>)),
      );
      await tester.pumpAndSettle();
      // The opened menu renders above the page, so the last match is the item.
      await tester.tap(find.text('10').last);
      await tester.pumpAndSettle();

      // The write went to the vault, and the other knobs were preserved.
      final stored = await fakeVault.unlockPolicy();
      expect(stored.freeAttempts, 10);
      expect(
        stored.baseDelaySecs,
        1,
        reason: 'base delay must be carried over',
      );
      expect(stored.maxDelaySecs, 300);
    });

    testWidgets('a policy write while locked is refused, not silently dropped', (
      tester,
    ) async {
      // The Rust core rejects `set_unlock_policy` without a session so a locked
      // vault cannot have its throttle weakened. The fake mirrors that, and this
      // pins the contract so the two cannot drift apart.
      await fakeVault.lockVault();
      await expectLater(
        fakeVault.setUnlockPolicy(
          const rust.UnlockPolicyConfig(
            freeAttempts: 64,
            baseDelaySecs: 1,
            maxDelaySecs: 86400,
          ),
        ),
        throwsA(isA<VaultLockedError>()),
      );
      // And the stored policy is untouched.
      final stored = await fakeVault.unlockPolicy();
      expect(stored.freeAttempts, 3);
      expect(stored.maxDelaySecs, 300);
    });
  });
}
