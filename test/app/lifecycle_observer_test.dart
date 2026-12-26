import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/app/app.dart';
import 'package:nexxpass/app/auto_lock_guard.dart';
import 'package:nexxpass/app/router.dart';
import 'package:nexxpass/features/authentication/providers/auth_provider.dart';
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/settings/providers/settings_provider.dart';
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/system_theme_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../helpers/autofill_platform_service_fake.dart';
import '../helpers/vault_service_fake.dart';

/// Behavioural contract for the auto-lock observer:
///
///  * opening / returning never locks by itself (a fresh, full window);
///  * interaction restarts the window, and an expiry mid-touch never locks;
///  * backgrounding locks after the configured delay — immediately at 0;
///  * a background longer than the window ends in a lock that survives
///    resume (the timer fires during the background period);
///  * an editor holding unsaved work is never auto-locked out from under
///    its author, but closing it hands locking straight back.
///
/// Note: auto-lock duration is measured with Dart timers, which the test
/// binding advances with `tester.pump`, so every wait here is a pump.
void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    VaultService.instance = fakeVault;
    AutofillPlatformService.instance = FakeAutofillPlatformService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
    // Handshake state is app-global; never let one test's registration be
    // read by the next one as if the screen behind it were still mounted.
    unsavedEditsQuery = null;
    noteUserInteraction = null;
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
    },
  );

  testWidgets('interaction keeps the vault unlocked; stopping lets it lock', (
    tester,
  ) async {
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

  testWidgets('an expiring window never locks while a touch is held', (
    tester,
  ) async {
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

  testWidgets('backgrounding locks after the configured delay, not instantly', (
    tester,
  ) async {
    await pumpApp(tester, 2);

    goBackground(tester);
    await tester.pump(const Duration(milliseconds: 500));
    // With a timeout > 0 the lock is deferred, not immediate.
    expect(fakeVault.isUnlocked(), isTrue);

    await tester.pump(const Duration(seconds: 2));
    expect(fakeVault.isUnlocked(), isFalse);

    goForeground(tester);
    await tester.pumpAndSettle();
    // The redesigned unlock screen labels the password field directly.
    expect(find.text('Master password'), findsOneWidget);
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
    },
  );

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
      // The redesigned unlock screen labels the password field directly.
      expect(find.text('Master password'), findsOneWidget);
      // Drain the window armed on resume so no timer outlives the test.
      await tester.pump(const Duration(seconds: 3));
    },
  );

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
      expect(
        fakeVault.isUnlocked(),
        isTrue,
        reason: 'the lock is suppressed while the autofill session is live',
      );

      // Suppression used to disable auto-lock for the rest of the episode: the
      // retry must land as soon as the session is gone.
      platform.autofillUnlock = false;
      await tester.pump(const Duration(seconds: 6));
      expect(fakeVault.isUnlocked(), isFalse);

      goForeground(tester);
      await tester.pumpAndSettle();
      // Drain the window armed on resume so no timer outlives the test.
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets(
    'an editor with unsaved work is never auto-locked out of its form',
    (tester) async {
      await pumpApp(tester, 2);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(NexxPassApp)),
      );

      // Count what the soft keyboard reports to auto-lock. The IME runs in its
      // own window, so a keystroke produces no pointer event in this process —
      // without this hook, typing would leave the inactivity clock running.
      expect(
        noteUserInteraction,
        isNotNull,
        reason: 'the observer must publish its hook for keystrokes to reach it',
      );
      var keystrokes = 0;
      final reportActivity = noteUserInteraction;
      noteUserInteraction = () {
        keystrokes++;
        reportActivity?.call();
      };

      container.read(appRouterProvider).go('/vault/new?type=login');
      await tester.pumpAndSettle();
      expect(find.byType(RecordEditScreen), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'half-written');
      await tester.pump();

      expect(
        unsavedEditsQuery,
        isNotNull,
        reason: 'a mounted editor must publish that it has something to lose',
      );
      expect(unsavedEditsQuery!(), isTrue);
      expect(
        keystrokes,
        greaterThan(0),
        reason: 'typing must count as user activity',
      );

      // Two full timeout windows on the go: the redirect this lock performs is
      // precisely what used to discard the entry.
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 3));
      expect(fakeVault.isUnlocked(), isTrue);
      expect(find.byType(RecordEditScreen), findsOneWidget);
      expect(
        find.text('half-written'),
        findsOneWidget,
        reason: 'the typed text must still be there',
      );

      // Leaving the editor gives the claim back…
      container.read(appRouterProvider).go('/vault');
      await tester.pumpAndSettle();
      expect(
        unsavedEditsQuery,
        isNull,
        reason: 'a screen that is gone may not keep suspending auto-lock',
      );

      // …so an untouched window locks normally again.
      await tester.pump(const Duration(seconds: 3));
      expect(fakeVault.isUnlocked(), isFalse);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets('a reported keystroke restarts the inactivity window', (
    tester,
  ) async {
    await pumpApp(tester, 2);

    // Halfway to the deadline…
    await tester.pump(const Duration(milliseconds: 1500));
    expect(fakeVault.isUnlocked(), isTrue);

    // …the soft keyboard reports a keystroke through the hook the observer
    // registered at startup.
    expect(noteUserInteraction, isNotNull);
    noteUserInteraction!();

    // Well past the original expiry: the window restarted, so nothing locked.
    await tester.pump(const Duration(milliseconds: 1500));
    expect(fakeVault.isUnlocked(), isTrue);

    // And it still runs its full course once the typing stops.
    await tester.pump(const Duration(seconds: 1));
    expect(fakeVault.isUnlocked(), isFalse);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
    'the observer takes its keystroke hook back when it is torn down',
    (tester) async {
      await pumpApp(tester, 2);
      expect(noteUserInteraction, isNotNull);

      // Unmount the whole app. The hook is a closure over the observer, which
      // holds the app's `WidgetRef`: left registered it would keep every element
      // the app ever built reachable and keep reporting keystrokes into an
      // observer whose timers are already cancelled.
      await tester.pumpWidget(const SizedBox());
      expect(
        noteUserInteraction,
        isNull,
        reason: 'a disposed observer must stop being reachable from screens',
      );
    },
  );

  testWidgets(
    'external lock from Rust immediately clears UI state and navigates to unlock',
    (tester) async {
      await pumpApp(tester, 60);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(NexxPassApp)),
      );
      container.read(isUnlockedProvider.notifier).state = true;
      expect(find.byType(VaultHomeScreen), findsOneWidget);

      // Simulate Rust lazy deadline expiry or external lock while vault screen is open.
      fakeVault.simulateExternalLock();
      await tester.pumpAndSettle();

      expect(fakeVault.isUnlocked(), isFalse);
      expect(container.read(isUnlockedProvider), isFalse);
      expect(find.text('Master password'), findsOneWidget);
      await tester.pump(const Duration(seconds: 61));
    },
  );

  testWidgets(
    'screen lock event delegates policy decision to Rust and locks open UI',
    (tester) async {
      await pumpApp(tester, 60);
      expect(SystemThemeService.onScreenLocked, isNotNull);

      SystemThemeService.onScreenLocked!();
      await tester.pumpAndSettle();

      expect(fakeVault.isUnlocked(), isFalse);
      expect(find.text('Master password'), findsOneWidget);
      await tester.pump(const Duration(seconds: 61));
    },
  );
}
