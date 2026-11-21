import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/providers/vault_provider.dart';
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
    // Rows with 2FA now generate their code as they render, not on tap, so
    // anything that pumps the list needs the TOTP fake the way it needs the
    // vault fake — the host test VM cannot load the native library.
    TotpService.instance = FakeTotpService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
    TotpService.instance = RustTotpService();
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

  testWidgets('the dashboard shows non-zero scopes and a recent strip', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    // Landing page: the Recent strip carries every record (four, under the
    // five-card limit), and only scopes holding something earn a card —
    // empty types are hidden rather than shown as zeroes.
    expect(find.text('Recent'), findsOneWidget);
    for (final title in ['GitHub', 'Dropbox', 'Visa', 'GitHub 2FA']) {
      // At least one: the Visa card's brand subtitle repeats its title.
      expect(
        find.text(title),
        findsAtLeastNWidgets(1),
        reason: 'missing $title',
      );
    }
    for (final card in ['All', 'Logins', 'Cards', '2FA']) {
      expect(find.text(card), findsOneWidget, reason: 'missing $card card');
    }
    for (final empty in [
      'Favorites',
      'Identities',
      'Secure notes',
      'SSH keys',
      'Wi-Fi',
      'Databases',
      'API',
    ]) {
      expect(find.text(empty), findsNothing, reason: '$empty should be hidden');
    }
    // Trash is empty, so it earns no card.
    expect(find.byIcon(Icons.delete_outline), findsNothing);

    // …and a card pushes its own list page, where the strip is gone and the
    // rows live.
    await openScope(tester, 'All');
    expect(find.text('Recent'), findsNothing);
    expect(find.text('GitHub'), findsAtLeastNWidgets(1));
  });

  testWidgets('a dashboard card opens a list scoped to one record type', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);
    // On the dashboard the title lives in the Recent strip…
    expect(find.text('GitHub'), findsOneWidget);

    await openScope(tester, 'Cards');

    // …and on the list page only the scoped rows remain.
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

    expect(find.text('All'), findsOneWidget);
    // Back on the dashboard the Recent strip shows the records again.
    expect(find.text('GitHub'), findsOneWidget);
  });

  testWidgets('a filtered list with no matches says so', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'All');
    await tester.enterText(find.byType(TextField).at(0), 'zzz');
    await tester.pumpAndSettle();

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
    // The Recent strip carries no copy clocks — those live on list rows.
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

      expect(find.byTooltip('Vault'), findsOneWidget);
      expect(find.byTooltip('Monitor'), findsOneWidget);
      expect(find.byTooltip('Generator'), findsOneWidget);
      expect(find.byTooltip('Settings'), findsOneWidget);
      expect(find.byTooltip('Add item'), findsOneWidget);
    },
  );

  testWidgets('switching to the Generator tab shows password generator', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.byTooltip('Generator'));
    await tester.pumpAndSettle();

    expect(find.text('Regenerate'), findsOneWidget);
    expect(find.text('Options'), findsOneWidget);
  });

  testWidgets('switching to the Monitor tab shows password health dashboard', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.byTooltip('Monitor'));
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

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('Security'), findsOneWidget);
    expect(find.text('Import & Export'), findsOneWidget);

    await tester.tap(find.text('Security'));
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

    expect(find.byTooltip('Vault'), findsOneWidget);
    expect(find.byTooltip('Monitor'), findsOneWidget);
    expect(find.byTooltip('Generator'), findsOneWidget);
    expect(find.byTooltip('Settings'), findsOneWidget);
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
    await tester.tap(find.byTooltip('Monitor'));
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

    await tester.tap(find.byTooltip('Monitor'));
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
