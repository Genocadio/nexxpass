import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/app/app.dart';
import 'package:nexxpass/app/router.dart';
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/settings/providers/settings_provider.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../helpers/autofill_platform_service_fake.dart';
import '../helpers/vault_service_fake.dart';

/// Behavioural contract for the auto-lock observer:
///
///  * opening / returning never locks by itself (a fresh, full window);
///  * interaction restarts the window, and an expiry mid-touch never locks;
///  * backgrounding locks after the configured delay — immediately at 0;
///  * a background longer than the window ends in a lock that survives
///    resume (the timer fires during the background period).
///
/// Note: auto-lock duration is measured with Dart timers, which the test
/// binding advances with `tester.pump`, so every wait here is a pump.
void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
        Uint8List.fromList('testpassword123'.codeUnits));
    VaultService.instance = fakeVault;
    AutofillPlatformService.instance = FakeAutofillPlatformService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  Future<void> pumpApp(WidgetTester tester, int timeoutSec) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          autoLockTimeoutProvider.overrideWith(
            (ref) => PersistedNotifier(timeoutSec, (_) {}),
          ),
        ],
        child: const NexxPassApp(),
      ),
    );
    await tester.pumpAndSettle();
    // The router opens on /onboarding; the vault exists and is already
    // unlocked, so go straight to the vault home.
    ProviderScope.containerOf(tester.element(find.byType(NexxPassApp)))
        .read(appRouterProvider)
        .go('/vault');
    await tester.pumpAndSettle();
    expect(find.byType(VaultHomeScreen), findsOneWidget);
    expect(fakeVault.isUnlocked(), isTrue);

    // The user arriving at the vault is an interaction: it starts the
    // inactivity window from a known point instead of whenever the widget
    // happened to construct (pumping the onboarding animation burns fake
    // time). An empty area, so nothing but the root listener sees it.
    await tester.tapAt(const Offset(400, 500));
    await tester.pump();
  }

  void goBackground(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  }

  void goForeground(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  testWidgets(
      'opening the vault does not lock it before the timeout; idling does',
      (tester) async {
    await pumpApp(tester, 2);

    // No lock on open: a full window starts with the app.
    await tester.pump(const Duration(seconds: 1));
    expect(fakeVault.isUnlocked(), isTrue);

    // The window runs out with no interaction at all.
    await tester.pump(const Duration(seconds: 2));
    expect(fakeVault.isUnlocked(), isFalse);

    // Let the freshly-pushed unlock screen finish its own deferred work.
    await tester.pumpAndSettle();
  });

  testWidgets(
      'interaction keeps the vault unlocked; stopping lets it lock',
      (tester) async {
    await pumpApp(tester, 2);

    // Keep touching across a span longer than the timeout: every interaction
    // restarts the window, so nothing may lock in between.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tapAt(const Offset(20, 300));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(fakeVault.isUnlocked(), isTrue);

    // Now stop: the untouched window runs out.
    await tester.pump(const Duration(seconds: 3));
    expect(fakeVault.isUnlocked(), isFalse);

    // Let the freshly-pushed unlock screen finish its own deferred work.
    await tester.pumpAndSettle();
  });

  testWidgets('an expiring window never locks while a touch is held',
      (tester) async {
    await pumpApp(tester, 2);

    final gesture = await tester.startGesture(const Offset(20, 300));
    // Hold well past the timeout: the expiry re-arms instead of locking.
    await tester.pump(const Duration(seconds: 3));
    expect(fakeVault.isUnlocked(), isTrue);

    // Lifting restarts the window with a full timeout…
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 1500));
    expect(fakeVault.isUnlocked(), isTrue);

    // …and once it passes untouched, the lock lands.
    await tester.pump(const Duration(seconds: 1));
    expect(fakeVault.isUnlocked(), isFalse);

    // Let the freshly-pushed unlock screen finish its own deferred work.
    await tester.pumpAndSettle();
  });

  testWidgets('backgrounding locks after the configured delay, not instantly',
      (tester) async {
    await pumpApp(tester, 2);

    goBackground(tester);
    await tester.pump(const Duration(milliseconds: 500));
    // With a timeout > 0 the lock is deferred, not immediate.
    expect(fakeVault.isUnlocked(), isTrue);

    await tester.pump(const Duration(seconds: 2));
    expect(fakeVault.isUnlocked(), isFalse);

    goForeground(tester);
    await tester.pumpAndSettle();
    expect(find.text('Enter your master password to unlock your vault.'),
        findsOneWidget);
    // Drain the window armed on resume so no timer outlives the test.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'returning within the window keeps the vault unlocked and restarts it',
      (tester) async {
    await pumpApp(tester, 2);

    goBackground(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(fakeVault.isUnlocked(), isTrue);

    goForeground(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(fakeVault.isUnlocked(), isTrue);

    // A fresh, full window from the moment of return — not the remainder
    // of the pre-background one.
    await tester.pump(const Duration(milliseconds: 1500));
    expect(fakeVault.isUnlocked(), isTrue);

    await tester.pump(const Duration(seconds: 1));
    expect(fakeVault.isUnlocked(), isFalse);
    // Drain: nothing may be left pending after the lock.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'a background longer than the window locks, and resume stays locked',
      (tester) async {
    await pumpApp(tester, 2);

    goBackground(tester);
    // The background timer keeps counting while the app is away…
    await tester.pump(const Duration(seconds: 5));
    expect(fakeVault.isUnlocked(), isFalse);

    // …so by the time the user returns, the lock has already happened.
    goForeground(tester);
    await tester.pumpAndSettle();
    expect(fakeVault.isUnlocked(), isFalse);
    expect(find.text('Enter your master password to unlock your vault.'),
        findsOneWidget);
    // Drain the window armed on resume so no timer outlives the test.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'a lock suppressed by an autofill unlock session is retried, not dropped',
      (tester) async {
    final platform =
        AutofillPlatformService.instance as FakeAutofillPlatformService;
    await pumpApp(tester, 2);

    // An autofill unlock session is in flight, so the background window
    // running out must NOT lock (and, crucially, must not be forgotten).
    platform.autofillUnlock = true;
    goBackground(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(fakeVault.isUnlocked(), isTrue,
        reason: 'the lock is suppressed while the autofill session is live');

    // Suppression used to disable auto-lock for the rest of the episode: the
    // retry must land as soon as the session is gone.
    platform.autofillUnlock = false;
    await tester.pump(const Duration(seconds: 6));
    expect(fakeVault.isUnlocked(), isFalse);

    goForeground(tester);
    await tester.pumpAndSettle();
    // Drain the window armed on resume so no timer outlives the test.
    await tester.pump(const Duration(seconds: 3));
  });
}
