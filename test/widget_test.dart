import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/app/app.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/authentication/screens/create_vault_screen.dart';
import 'package:nexxpass/features/authentication/screens/unlock_screen.dart';
import 'package:nexxpass/features/onboarding/screens/onboarding_screen.dart';
import 'package:nexxpass/features/password_generator/screens/password_generator_screen.dart';
import 'package:nexxpass/features/settings/screens/settings_screen.dart';
import 'package:nexxpass/features/settings/providers/settings_provider.dart';
import 'package:nexxpass/features/vault/providers/vault_provider.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';

import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/clipboard_service.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/widgets/app_logo.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/autofill_platform_service_fake.dart';
import 'helpers/vault_service_fake.dart';

import 'package:nexxpass/core/utils/platform_ui.dart';
import 'package:nexxpass/features/onboarding/screens/quick_setup_screen.dart';

/// SecuritySettingsScreen calls the quick-unlock switch "Touch ID" on macOS.
String get _quickUnlockLabel =>
    isMacOSUi ? 'Unlock with Touch ID' : 'Use biometrics to unlock';

/// Opens the new-record menu through whichever add affordance the current
/// layout uses: the floating dock on mobile, the top-bar button on desktop.
Future<void> _tapAddItem(WidgetTester tester) async {
  final dockAdd = find.byTooltip('Add item');
  final macNew = find.byTooltip('New Item (⌘N)');
  final uiRefNew = find.byTooltip('New item');
  if (dockAdd.evaluate().isNotEmpty) {
    await tester.tap(dockAdd);
  } else if (macNew.evaluate().isNotEmpty) {
    await tester.tap(macNew);
  } else {
    await tester.tap(uiRefNew);
  }
  await tester.pumpAndSettle();
}

Future<void> _proceedFromOnboardingToCreate(WidgetTester tester) async {
  await tester.tap(find.text('New Account'));
  await tester.pumpAndSettle();
  final continueBtn = find.text('Continue');
  if (continueBtn.evaluate().isNotEmpty) {
    await tester.tap(continueBtn);
    await tester.pumpAndSettle();
  }
}

void main() {
  group('NexxPass UI & Navigation Tests', () {
    testWidgets('NexxPass branding is displayed on Onboarding screen', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(const MaterialApp(home: OnboardingScreen()));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(find.text('NexxPass'), findsWidgets);
      expect(find.text('Your passwords, protected.'), findsOneWidget);
      expect(find.text('New Account'), findsOneWidget);
      expect(find.text('Existing Account'), findsOneWidget);
      expect(find.byType(AppLogo), findsOneWidget);
    });

    testWidgets(
      'CreateVaultScreen displays master password fields and data loss warning',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: CreateVaultScreen())),
        );
        await tester.pumpAndSettle();

        expect(find.text('Choose a master password'), findsOneWidget);
        expect(
          find.textContaining('cannot be recovered'),
          findsAtLeastNWidgets(1),
        );
        expect(find.byType(Checkbox), findsOneWidget);
        expect(find.byType(TextField), findsNWidgets(2));
        expect(find.text('Create Vault'), findsAtLeastNWidgets(1));
      },
    );

    testWidgets(
      'UnlockScreen displays master password input and dynamic unlock icon',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: UnlockScreen())),
        );
        await tester.pumpAndSettle();

        expect(find.text('NexxPass'), findsWidgets);
        // The redesigned unlock screen labels the password field directly.
        expect(find.text('Master password'), findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        // When empty and no biometrics, locked icon is displayed
        expect(
          find.byIcon(Icons.lock_outline_rounded),
          findsAtLeastNWidgets(1),
        );

        // When text is entered, unlock icon appears and can be submitted
        await tester.enterText(find.byType(TextField), 'password123');
        await tester.pump();
        expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);
        expect(find.byKey(const Key('unlock_submit_button')), findsOneWidget);
      },
    );

    testWidgets('PasswordGeneratorScreen displays options and controls', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: PasswordGeneratorScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.text('Password Generator'), findsOneWidget);
      expect(find.text('Options'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('Uppercase (A-Z)'), findsOneWidget);
      expect(find.text('Lowercase (a-z)'), findsOneWidget);
      expect(find.text('Digits (0-9)'), findsOneWidget);
      expect(find.text('Symbols (!@#…)'), findsOneWidget);
    });

    testWidgets(
      'SettingsScreen displays categories and navigates to dedicated screens',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: SettingsScreen())),
        );
        await tester.pumpAndSettle();

        expect(find.text('Settings'), findsOneWidget);
        expect(find.text('Security'), findsOneWidget);
        expect(find.text('Import & Export'), findsOneWidget);
        expect(find.text('Autofill'), findsOneWidget);
        expect(find.text('Preferences'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('About'),
          100.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('About'), findsOneWidget);

        // The "Lock Vault Now" tile is intentionally hidden on macOS, where
        // locking is handled by the window/menu-bar close behaviour.
        if (!isMacOSUi) {
          await tester.scrollUntilVisible(
            find.text('Lock Vault Now'),
            100.0,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(find.text('Lock Vault Now'), findsOneWidget);
        }

        // Navigate to Security dedicated screen
        await tester.scrollUntilVisible(
          find.text('Security'),
          -100.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        // The frosted header overlaps the top rows, so use the tile callback
        // rather than a pointer tap that can land on the header.
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'Security'))
            .onTap!();
        await tester.pumpAndSettle();

        expect(find.text('Change master password'), findsOneWidget);
        expect(find.text('Auto-lock inactivity'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text(_quickUnlockLabel),
          100.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text(_quickUnlockLabel), findsOneWidget);

        // Pop back to Settings Hub
        final backButton = find.byTooltip('Back');
        expect(backButton, findsOneWidget);
        await tester.tap(backButton);
        await tester.pumpAndSettle();

        // Navigate to About dedicated screen
        await tester.scrollUntilVisible(
          find.text('About'),
          100.0,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'About'))
            .onTap!();
        await tester.pumpAndSettle();

        expect(find.text('NexxPass'), findsWidgets);
        expect(find.text('Version 0.1.0'), findsOneWidget);
        expect(find.text('Rust Core'), findsOneWidget);
      },
    );
  });

  group('Vault flow tests (with FakeVaultService)', () {
    setUp(() {
      AutofillPlatformService.instance = FakeAutofillPlatformService();
    });

    tearDown(() {
      // Restore the real service so later tests never use the fake.
      VaultService.instance = RustVaultService();
      AutofillPlatformService.instance = const ChannelAutofillPlatformService();
    });

    testWidgets('Create vault flow navigates from onboarding to vault home', (
      WidgetTester tester,
    ) async {
      VaultService.instance = FakeVaultService();
      await tester.pumpWidget(const ProviderScope(child: NexxPassApp()));
      await tester.pumpAndSettle();

      expect(find.text('New Account'), findsOneWidget);

      await _proceedFromOnboardingToCreate(tester);
      expect(find.text('Choose a master password'), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(0), 'testpassword123');
      await tester.enterText(find.byType(TextField).at(1), 'testpassword123');
      await tester.ensureVisible(find.byType(Checkbox));
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();

      // Create → the setup step → the vault.
      expect(find.byType(QuickSetupScreen), findsOneWidget);
      expect(find.text('Your vault is ready'), findsOneWidget);
      await tester.tap(find.byKey(const Key('quick_setup_done')));
      await tester.pumpAndSettle();

      // Landed on the vault home screen, empty vault.
      expect(find.byType(VaultHomeScreen), findsOneWidget);
      // …and the vault starts with its default folder.
      final folders = await VaultService.instance.listFolders();
      expect(folders.map((f) => f.name), ['Personal']);
    });

    testWidgets('Unlock with wrong password shows a generic error', (
      WidgetTester tester,
    ) async {
      final fake = FakeVaultService(hasVault: true);
      VaultService.instance = fake;
      await tester.pumpWidget(const ProviderScope(child: NexxPassApp()));
      await tester.pumpAndSettle();

      // Vault exists, so onboarding redirects to the unlock screen.
      expect(find.text('Master password'), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(0), 'wrongpassword');
      await tester.pump();
      // The unlock action is now the arrow button inside the password field.
      await tester.tap(find.byKey(const Key('unlock_submit_button')));
      await tester.pumpAndSettle();

      expect(
        find.text('Incorrect password. Please try again.'),
        findsOneWidget,
      );
      // Vault must not be unlocked.
      expect(VaultService.instance.isUnlocked(), isFalse);
    });

    testWidgets('Add record from vault home and it appears in the list', (
      WidgetTester tester,
    ) async {
      VaultService.instance = FakeVaultService();
      await tester.pumpWidget(const ProviderScope(child: NexxPassApp()));
      await tester.pumpAndSettle();

      // Reach the vault home through the create-vault flow.
      await _proceedFromOnboardingToCreate(tester);
      await tester.enterText(find.byType(TextField).at(0), 'testpassword123');
      await tester.enterText(find.byType(TextField).at(1), 'testpassword123');
      await tester.ensureVisible(find.byType(Checkbox));
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      // The setup step comes first; its last button opens the vault.
      expect(find.byType(QuickSetupScreen), findsOneWidget);
      await tester.tap(find.byKey(const Key('quick_setup_done')));
      await tester.pumpAndSettle();
      expect(find.byType(VaultHomeScreen), findsOneWidget);

      // Open the new-record editor. The add button opens a menu of record
      // kinds first — Login here — and then the editor shaped for it.
      await _tapAddItem(tester);
      await tester.tap(find.text('Login'));
      await tester.pumpAndSettle();
      // Title, username, password, authenticator key, notes. The URI list is
      // a separate section and starts empty, so a new login has no URI rows
      // yet; the authenticator field is the optional 2FA input.
      expect(find.byType(TextField), findsNWidgets(5));

      await tester.enterText(find.byType(TextField).at(0), 'GitHub');
      await tester.enterText(find.byType(TextField).at(1), 'user@example.com');
      await tester.enterText(find.byType(TextField).at(2), 's3cret-password');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      // Back on the vault home, GitHub is visible (in desktop list + detail,
      // or on mobile dashboard + All list).
      expect(find.text('GitHub'), findsAtLeastNWidgets(1));
      final allCard = find.text('All');
      if (allCard.evaluate().isNotEmpty) {
        await tester.tap(allCard.first);
        await tester.pumpAndSettle();
      }
      expect(find.text('GitHub'), findsAtLeastNWidgets(1));
      expect(find.text('user@example.com'), findsAtLeastNWidgets(1));
    });

    testWidgets('Search field filters the vault record list', (
      WidgetTester tester,
    ) async {
      final fake = FakeVaultService(hasVault: true);
      await fake.unlockVault(Uint8List.fromList('testpassword123'.codeUnits));
      await fake.addRecord(
        rust.NewRecord(
          title: 'GitHub',
          username: 'gh@example.com',
          password: 'pw-gh',
          tags: [],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],
        ),
      );
      await fake.addRecord(
        rust.NewRecord(
          title: 'GitLab',
          username: 'gl@example.com',
          password: 'pw-gl',
          tags: [],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],
        ),
      );
      await fake.addRecord(
        rust.NewRecord(
          title: 'StackOverflow',
          username: 'so@example.com',
          password: 'pw-so',
          tags: [],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],
        ),
      );
      VaultService.instance = fake;

      // Pump the vault home screen directly; records load from the fake.
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
      );
      await tester.pumpAndSettle();

      // On mobile, tap the "All" card to open the list; on macOS desktop the
      // 3-pane list + search toolbar is already open.
      expect(find.text('GitHub'), findsAtLeastNWidgets(1));
      final allCard = find.text('All');
      if (allCard.evaluate().isNotEmpty) {
        await tester.tap(allCard.first);
        await tester.pumpAndSettle();
      }

      expect(find.text('GitHub'), findsAtLeastNWidgets(1));
      expect(find.text('GitLab'), findsAtLeastNWidgets(1));
      expect(find.text('StackOverflow'), findsAtLeastNWidgets(1));

      await tester.enterText(find.byType(TextField).at(0), 'git');
      await tester.pumpAndSettle();

      expect(find.text('GitHub'), findsAtLeastNWidgets(1));
      expect(find.text('GitLab'), findsAtLeastNWidgets(1));
      expect(find.text('StackOverflow'), findsNothing);
    });

    testWidgets('Auto-lock on background navigates to unlock, re-unlock works', (
      WidgetTester tester,
    ) async {
      VaultService.instance = FakeVaultService();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            autoLockTimeoutProvider.overrideWith(
              (ref) => PersistedNotifier(0, (_) {}),
            ),
          ],
          child: const NexxPassApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Reach the vault home.
      await _proceedFromOnboardingToCreate(tester);
      await tester.enterText(find.byType(TextField).at(0), 'testpassword123');
      await tester.enterText(find.byType(TextField).at(1), 'testpassword123');
      await tester.ensureVisible(find.byType(Checkbox));
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      // The setup step comes first; its last button opens the vault.
      expect(find.byType(QuickSetupScreen), findsOneWidget);
      await tester.tap(find.byKey(const Key('quick_setup_done')));
      await tester.pumpAndSettle();
      expect(find.byType(VaultHomeScreen), findsOneWidget);

      // A row that showed a code holds a decrypted secret for as long as the
      // list is on screen; the lock must take that back with everything else
      // the session cached.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(NexxPassApp)),
      );
      container.read(totpSecretsProvider.notifier).state = {
        'some-uuid': 'JBSWY3DPEHPK3PXP',
      };

      // Background the app. Use the explicit state chain the framework expects;
      // the observer locks and redirects to /unlock.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();

      // Locked immediately even though the widget tree updates on resume.
      expect(VaultService.instance.isUnlocked(), isFalse);
      expect(container.read(totpSecretsProvider), isEmpty);

      // Foreground — the redirect target (/unlock) is now rendered.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('Master password'), findsOneWidget);

      // Re-unlock and return to the vault home.
      await tester.enterText(find.byType(TextField).at(0), 'testpassword123');
      await tester.pump();
      await tester.tap(find.byKey(const Key('unlock_submit_button')));
      await tester.pumpAndSettle();

      expect(VaultService.instance.isUnlocked(), isTrue);
      expect(find.byType(VaultHomeScreen), findsOneWidget);
    });
  });

  group('Clipboard auto-clear', () {
    // A tiny mock clipboard driven via the same platform channel the app uses.
    late String? clipboardText;

    void installClipboardMock() {
      clipboardText = null;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText = (call.arguments as Map)['text'] as String?;
          return null;
        }
        if (call.method == 'Clipboard.getData') {
          return clipboardText == null
              ? null
              : <String, dynamic>{'text': clipboardText};
        }
        return null;
      });
      // The custom sensitive-clipboard channel also writes the clipboard.
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.nexxserve.nexxpass/platform'),
        (call) async {
          if (call.method == 'setSensitiveClip') {
            clipboardText = (call.arguments as Map)['text'] as String?;
          } else if (call.method == 'clearSensitiveClip') {
            clipboardText = '';
          }
          return null;
        },
      );
    }

    tearDown(() {
      ClipboardService.instance.cancelPendingClear();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.nexxserve.nexxpass/platform'),
        null,
      );
    });

    testWidgets('timer clears clipboard after the configured timeout', (
      WidgetTester tester,
    ) async {
      installClipboardMock();

      final timeout = ClipboardService.instance.copyWithAutoClear(
        'secret-password',
        clearAfter: const Duration(seconds: 10),
      );
      await tester.pump(Duration.zero);
      expect(timeout, const Duration(seconds: 10));
      expect(clipboardText, 'secret-password');

      // Not yet cleared.
      await tester.pump(const Duration(seconds: 9));
      expect(clipboardText, 'secret-password');

      // Timer fires and clears because the clipboard still holds our value.
      await tester.pump(const Duration(seconds: 2));
      expect(clipboardText, '');
    });

    testWidgets('a new copy cancels the previous clear timer', (
      WidgetTester tester,
    ) async {
      installClipboardMock();

      ClipboardService.instance.copyWithAutoClear(
        'first-copy',
        clearAfter: const Duration(seconds: 10),
      );
      ClipboardService.instance.copyWithAutoClear(
        'second-copy',
        clearAfter: const Duration(seconds: 10),
      );
      await tester.pump(Duration.zero);
      expect(clipboardText, 'second-copy');

      // If the first timer were still alive it would clear at 10s; only the
      // second timer is active, so the clipboard is cleared once.
      await tester.pump(const Duration(seconds: 11));
      expect(clipboardText, '');
    });

    testWidgets('external clipboard overwrite is not cleared', (
      WidgetTester tester,
    ) async {
      installClipboardMock();

      ClipboardService.instance.copyWithAutoClear(
        'my-secret',
        clearAfter: const Duration(seconds: 10),
      );
      await tester.pump(Duration.zero);

      // Simulate the user copying something else in another app.
      await Clipboard.setData(const ClipboardData(text: 'user-external-copy'));
      await tester.pump(Duration.zero);
      expect(clipboardText, 'user-external-copy');

      // The timer fires, but the clipboard no longer holds our value, so it
      // must NOT be wiped.
      await tester.pump(const Duration(seconds: 11));
      expect(clipboardText, 'user-external-copy');
    });

    testWidgets('backgrounding waits for the timeout instead of wiping early', (
      WidgetTester tester,
    ) async {
      installClipboardMock();
      VaultService.instance = FakeVaultService(hasVault: true);
      AutofillPlatformService.instance = FakeAutofillPlatformService();
      addTearDown(() {
        VaultService.instance = RustVaultService();
        AutofillPlatformService.instance =
            const ChannelAutofillPlatformService();
      });

      await tester.pumpWidget(
        ProviderScope(
          // A long auto-lock window so no lock (which clears the clipboard
          // immediately) fires while the test runs.
          overrides: [
            autoLockTimeoutProvider.overrideWith(
              (ref) => PersistedNotifier(3600, (_) {}),
            ),
          ],
          child: const NexxPassApp(),
        ),
      );
      await tester.pumpAndSettle();

      ClipboardService.instance.copyWithAutoClear(
        'secret-password',
        clearAfter: const Duration(seconds: 10),
      );
      await tester.pump(Duration.zero);
      expect(clipboardText, 'secret-password');

      // Switching away must NOT wipe the value: it stays pasteable into the
      // other app for the configured window (a background app cannot write the
      // clipboard on Android 10+, and cancelling the timer here would leave the
      // password there forever).
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(Duration.zero);
      expect(clipboardText, 'secret-password');

      // Returning and letting the timer expire clears it.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 11));
      expect(clipboardText, '');

      // Dispose the app so the auto-lock observer's timers do not outlive the
      // test (the binding rejects pending timers).
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    testWidgets('a clear that expired in the background lands on resume', (
      WidgetTester tester,
    ) async {
      // Model Android 10+: a backgrounded app cannot read the clipboard.
      var backgrounded = false;
      clipboardText = null;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText = (call.arguments as Map)['text'] as String?;
          return null;
        }
        if (call.method == 'Clipboard.getData') {
          if (backgrounded) return null; // unreadable while backgrounded
          return clipboardText == null
              ? null
              : <String, dynamic>{'text': clipboardText};
        }
        return null;
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.nexxserve.nexxpass/platform'),
        (call) async {
          if (call.method == 'setSensitiveClip') {
            clipboardText = (call.arguments as Map)['text'] as String?;
          } else if (call.method == 'clearSensitiveClip') {
            clipboardText = '';
          }
          return null;
        },
      );

      ClipboardService.instance.copyWithAutoClear(
        'secret-password',
        clearAfter: const Duration(seconds: 10),
      );
      await tester.pump(Duration.zero);
      expect(clipboardText, 'secret-password');

      // The timer fires while backgrounded, where the read fails — so the
      // value must be kept, not silently forgotten while it is still present.
      backgrounded = true;
      await tester.pump(const Duration(seconds: 11));
      expect(clipboardText, 'secret-password');

      // Foreground again: the overdue clear completes.
      backgrounded = false;
      await ClipboardService.instance.clearIfExpired();
      await tester.pump(Duration.zero);
      expect(clipboardText, '');
    });

    testWidgets('a copy with no explicit duration honours the setting', (
      WidgetTester tester,
    ) async {
      installClipboardMock();
      // A real preferences instance, so the store is actually writable.
      SharedPreferences.setMockInitialValues({'clipboard_timeout': 120});
      await SettingsStore.init();
      addTearDown(() => SettingsStore.clipboardTimeout = 30);

      // Regression: the Settings dropdown used to be inert — every call
      // site silently passed the 30 s default instead of the chosen value.
      final timeout = ClipboardService.instance.copyWithAutoClear('secret');
      expect(timeout, const Duration(seconds: 120));
      // The 120 s clear timer outlives the test; cancel it here (teardown
      // runs after the binding has already checked for pending timers).
      ClipboardService.instance.cancelPendingClear();
    });
  });

  group('Settings persistence', () {
    testWidgets('persisted settings are loaded on init', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'clipboard_timeout': 90,
        'auto_lock_timeout': 300,
        'flag_secure': false,
        'website_icons': false,
      });
      await SettingsStore.init();

      expect(SettingsStore.clipboardTimeout, 90);
      expect(SettingsStore.autoLockTimeout, 300);
      expect(SettingsStore.flagSecure, isFalse);
      expect(SettingsStore.websiteIcons, isFalse);
    });

    testWidgets('website favicons are off until the user opts in', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await SettingsStore.init();

      // The default comes from the store rather than a hardcoded `true`: the
      // fetch goes to Google's public favicon service, so a fresh install
      // must not phone home just because a record list rendered.
      expect(SettingsStore.websiteIcons, isFalse);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(websiteIconsEnabledProvider), isFalse);

      container.read(websiteIconsEnabledProvider.notifier).state = true;
      expect(
        container.read(websiteIconsEnabledProvider),
        isTrue,
        reason: 'off by default must still mean the toggle works',
      );
    });

    testWidgets('store writes are persisted to SharedPreferences', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await SettingsStore.init();

      SettingsStore.clipboardTimeout = 60;
      SettingsStore.flagSecure = false;
      await tester.pump(Duration.zero);

      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getInt('clipboard_timeout'), 60);
      expect(prefs.getBool('flag_secure'), isFalse);
    });

    testWidgets('settings providers write through to SharedPreferences', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await SettingsStore.init();

      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(clipboardTimeoutProvider.notifier).state = 45;
      container.read(flagSecureEnabledProvider.notifier).state = false;
      await tester.pump(Duration.zero);

      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(prefs.getInt('clipboard_timeout'), 45);
      expect(prefs.getBool('flag_secure'), isFalse);
    });
  });
}
