import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/providers/vault_provider.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );

    // One of each dock-filterable type the editor or autofill can create.
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada@example.com',
        password: 'pw',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );
    // A login with 2FA linked to it: filterable as 2FA *and* as a login.
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Dropbox',
        username: 'ada@example.com',
        password: 'pw',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'Visa',
        username: '',
        password: '',
        tags: const [],
        recordType: rust.RecordType.card,
        card: const rust.CardData(
          cardholderName: 'ADA LOVELACE',
          number: '4111111111111111',
          expMonth: 3,
          expYear: 2029,
          code: '123',
          brand: 'Visa',
        ),
        uris: const [],
      ),
    );
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub 2FA',
        username: '',
        password: '',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        tags: const [],
        recordType: rust.RecordType.authenticator,
        card: null,
        uris: const [],
      ),
    );

    VaultService.instance = fakeVault;
    AutofillPlatformService.instance = FakeAutofillPlatformService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  /// The dashboard is a tall grid: give it a phone-shaped canvas so the
  /// lower cards clear the floating dock.
  void giveRoom(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
    );
    await tester.pumpAndSettle();
  }

  /// Opens the list page behind a dashboard card.
  Future<void> openScope(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).first);
    await tester.pumpAndSettle();
  }

  /// Walks back to the dashboard exactly the way the system back gesture
  /// does — the list page carries no back button of its own.
  Future<void> backToDashboard(WidgetTester tester) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    await navigator.maybePop();
    await tester.pumpAndSettle();
  }

  testWidgets('the dashboard is a grid of cards and lists no records', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    // Landing page: the heading, every scope as a card, and no rows —
    // records only ever appear on a list page.
    final title = tester.widget<Text>(find.text('Your vault'));
    expect(title.textAlign, TextAlign.center);
    for (final card in [
      'All',
      'Favorites',
      'Logins',
      'Cards',
      'Identities',
      '2FA',
      'Secure notes',
      'SSH keys',
      'Wi-Fi',
      'Databases',
      'API',
    ]) {
      expect(find.text(card), findsOneWidget, reason: 'missing $card card');
    }
    expect(find.text('GitHub'), findsNothing);
    // Trash is empty, so it earns no card.
    expect(find.byIcon(Icons.delete_outline), findsNothing);

    // …and a card pushes its own list page.
    await openScope(tester, 'All');
    expect(find.text('GitHub'), findsOneWidget);
  });

  testWidgets('a dashboard card opens a list scoped to one record type', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);
    expect(find.text('GitHub'), findsNothing);

    await openScope(tester, 'Cards');

    // No app bar of its own: the page starts at the search field.
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('GitHub 2FA'), findsNothing);
  });

  testWidgets('the All card clears the scope back to everything', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Logins');
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsNothing);

    await backToDashboard(tester);
    await openScope(tester, 'All');

    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub 2FA'), findsOneWidget);
  });

  testWidgets('back from a list page returns to the dashboard, never exits', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'All');
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('GitHub'), findsOneWidget);

    // The system back gesture runs the same path go_router uses: it lands on
    // the route, the PopScope says "not yet", and the list closes instead of
    // the vault being popped out from under the user.
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    await navigator.maybePop();
    await tester.pumpAndSettle();

    expect(find.text('Your vault'), findsOneWidget);
    expect(find.text('All'), findsOneWidget);
    expect(find.text('GitHub'), findsNothing);
  });

  testWidgets('a scope with no records says so instead of "no items yet"', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Identities');

    expect(find.text('No results found.'), findsOneWidget);
    expect(find.text('No items yet.'), findsNothing);
  });

  testWidgets('the list search box combines with the card scope', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Logins');

    await tester.enterText(find.byType(TextField).at(0), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No results found.'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), 'git');
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('GitHub 2FA'), findsOneWidget);
  });

  testWidgets('the Logins scope includes standalone 2FA entries', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Logins');

    expect(find.text('Dropbox'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('GitHub 2FA'), findsOneWidget);
    expect(find.text('Visa'), findsNothing);
  });

  testWidgets('rows with 2FA wear a clock-ring copy button', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    final clocks = find.byTooltip('Copy 2FA code');
    // The dashboard renders no rows at all.
    expect(clocks, findsNothing);

    await openScope(tester, 'All');
    expect(clocks, findsNWidgets(2));

    await backToDashboard(tester);
    await openScope(tester, 'Cards');
    expect(clocks, findsNothing);
  });

  testWidgets(
    'the single dock offers Vault, Monitor, Add, Generator and Settings',
    (tester) async {
      giveRoom(tester);
      await pumpHome(tester);

      expect(find.text('Vault'), findsOneWidget);
      expect(find.text('Monitor'), findsOneWidget);
      expect(find.text('Generator'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
      expect(find.byTooltip('Add item'), findsOneWidget);
    },
  );

  testWidgets('switching to the Generator tab shows password generator', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.text('Generator'));
    await tester.pumpAndSettle();

    expect(find.text('Regenerate'), findsOneWidget);
    expect(find.text('Options'), findsOneWidget);
  });

  testWidgets('switching to the Monitor tab shows password health dashboard', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.text('Monitor'));
    await tester.pumpAndSettle();

    expect(find.text('Security Monitor'), findsOneWidget);
    expect(find.text('/100'), findsOneWidget);
    expect(find.text('Weak Passwords'), findsOneWidget);
    expect(find.text('Reused Passwords'), findsOneWidget);
  });

  testWidgets('switching to the Settings tab shows vault settings', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('Change master password'), findsOneWidget);
    expect(find.text('Auto-lock inactivity'), findsOneWidget);
  });

  testWidgets('the add button opens modal with record kinds', (tester) async {
    giveRoom(tester);
    // Adding needs somewhere to put things: with no folder the dock offers
    // to make one instead of the record kinds.
    await fakeVault.addFolder(name: 'Personal');
    await pumpHome(tester);

    await tester.tap(find.byTooltip('Add item'));
    await tester.pumpAndSettle();

    for (final label in [
      'Login',
      'Payment Card',
      'Identity',
      'Authenticator (2FA)',
    ]) {
      expect(find.text(label), findsOneWidget);
    }

    // Dismiss without choosing.
    await tester.tapAt(const Offset(20, 80));
    await tester.pumpAndSettle();
    expect(find.text('Payment Card'), findsNothing);
  });

  testWidgets('the whole dock fits a 360dp-wide screen without overflowing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpHome(tester);

    expect(find.text('Vault'), findsOneWidget);
    expect(find.text('Monitor'), findsOneWidget);
    expect(find.text('Generator'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.byTooltip('Add item'), findsOneWidget);
  });

  // ── Live with storage: no refresh affordances ───────────────────────────

  testWidgets('no refresh icon or pull-down anywhere in the vault', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    expect(find.byType(RefreshIndicator), findsNothing);
    expect(find.byIcon(Icons.refresh), findsNothing);

    await openScope(tester, 'Logins');
    expect(find.byType(RefreshIndicator), findsNothing);
    expect(find.byIcon(Icons.refresh), findsNothing);

    await backToDashboard(tester);
    await tester.tap(find.text('Monitor'));
    await tester.pumpAndSettle();

    expect(find.byType(RefreshIndicator), findsNothing);
    expect(find.byIcon(Icons.refresh), findsNothing);
    expect(find.text('Security Monitor'), findsOneWidget);
  });

  testWidgets('the monitor audits again when storage changes underneath it', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.text('Monitor'));
    await tester.pumpAndSettle();

    // Nothing here has sat untouched for 90 days yet.
    expect(find.textContaining('Long Time No Change'), findsNothing);

    // A write anywhere in the app rewrites this provider — the monitor has
    // no button of its own, so that stream is the only trigger.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(VaultHomeScreen)),
    );
    final before = container.read(recordsProvider);
    final staleSec =
        DateTime.now().millisecondsSinceEpoch ~/ 1000 - 200 * 86400;
    container.read(recordsProvider.notifier).state = [
      ...before,
      rust.RecordListItem(
        uuid: 'stale-1',
        title: 'Ancient Login',
        username: 'ada@example.com',
        updatedAt: staleSec,
        recordType: 'login',
        attachmentCount: 0,
      ),
    ];
    await tester.pumpAndSettle();

    expect(find.text('Long Time No Change (1)'), findsOneWidget);
    expect(find.text('Ancient Login'), findsOneWidget);
  });
}
