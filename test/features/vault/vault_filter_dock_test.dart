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

/// These tests run on the macOS host where Platform.isMacOS is true, so
/// VaultHomeScreen intentionally renders its desktop layout. Assertions target
/// the current desktop UI (sidebar scopes, desktop search/top bar, panes).
void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );

    // One of each scope-filterable type the editor or autofill can create.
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
    // Rows with 2FA generate their code as they render, so anything that
    // pumps the list needs the TOTP fake the way it needs the vault fake.
    TotpService.instance = FakeTotpService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
    TotpService.instance = RustTotpService();
  });

  void giveRoom(WidgetTester tester) {
    tester.view.physicalSize = const Size(1200, 900);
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

  Finder scopeFinder(String label) {
    final byTooltip = find.byTooltip(label);
    if (byTooltip.evaluate().isNotEmpty) return byTooltip;
    return find.text(label);
  }

  /// Desktop sidebar scopes are icon-only at compact widths (tooltip), and
  /// labeled text items at wider widths.
  Future<void> openScope(WidgetTester tester, String label) async {
    await tester.tap(scopeFinder(label).first);
    await tester.pumpAndSettle();
  }

  /// Desktop search lives in the top bar TextField.
  Finder desktopSearchField() => find.byType(TextField).first;

  testWidgets('the dashboard shows scopes and records for the current view', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    // Scopes holding something are present in the sidebar.
    for (final scope in ['All', 'Logins', 'Cards', '2FA']) {
      expect(
        scopeFinder(scope),
        findsAtLeastNWidgets(1),
        reason: 'missing $scope scope',
      );
    }
    // Trash is empty, so it earns no sidebar trash tool.
    expect(scopeFinder('Recently Deleted'), findsNothing);

    // The default All view lists every record.
    for (final title in ['GitHub', 'Dropbox', 'Visa', 'GitHub 2FA']) {
      expect(
        find.text(title),
        findsAtLeastNWidgets(1),
        reason: 'missing $title',
      );
    }
  });

  testWidgets('a scope opens a list scoped to one record type', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Cards');

    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('GitHub 2FA'), findsNothing);
  });

  testWidgets('the All scope clears the scope back to everything', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Logins');
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsNothing);

    await openScope(tester, 'All');

    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub 2FA'), findsOneWidget);
  });

  testWidgets('selecting a scope updates the current view', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'All');
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('All'), findsAtLeastNWidgets(1));

    await openScope(tester, 'Cards');
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub'), findsNothing);
  });

  testWidgets('a filtered view with no matches says so', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'All');
    await tester.enterText(desktopSearchField(), 'zzz');
    await tester.pumpAndSettle();

    expect(find.text('No matching records'), findsOneWidget);
    expect(find.text('No items in this category'), findsNothing);
  });

  testWidgets('the search box combines with the active scope', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Logins');

    await tester.enterText(desktopSearchField(), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No matching records'), findsOneWidget);

    await tester.enterText(desktopSearchField(), 'git');
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('GitHub 2FA'), findsOneWidget);
    expect(find.text('Dropbox'), findsNothing);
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

    await openScope(tester, 'All');
    expect(clocks, findsNWidgets(2));

    await openScope(tester, 'Cards');
    expect(clocks, findsNothing);
  });

  testWidgets(
    'the desktop shell offers vault scopes, monitor, generator and settings',
    (tester) async {
      giveRoom(tester);
      await pumpHome(tester);

      expect(scopeFinder('All'), findsAtLeastNWidgets(1));
      expect(scopeFinder('Security Health'), findsAtLeastNWidgets(1));
      expect(find.byTooltip('Password Generator (⌘3)'), findsOneWidget);
      expect(find.byTooltip('Settings (⌘,)'), findsOneWidget);
      expect(find.byTooltip('New Item (⌘N)'), findsOneWidget);
    },
  );

  testWidgets('opening the generator shows password generator controls', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.byTooltip('Password Generator (⌘3)'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Regenerate'), findsOneWidget);
    expect(find.text('Length'), findsOneWidget);
  });

  testWidgets('switching to the Monitor shows password health dashboard', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(scopeFinder('Security Health').first);
    await tester.pumpAndSettle();

    expect(find.text('Security Monitor'), findsOneWidget);
    expect(find.text('Weak Passwords'), findsOneWidget);
    expect(find.text('Reused Passwords'), findsOneWidget);
  });

  testWidgets('switching to Settings shows vault settings', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.byTooltip('Settings (⌘,)'));
    await tester.pumpAndSettle();

    expect(find.text('Security'), findsAtLeastNWidgets(1));
    expect(find.text('Import & Export'), findsOneWidget);

    await tester.tap(find.text('Security').first);
    await tester.pumpAndSettle();

    expect(find.text('Change master password'), findsOneWidget);
    expect(find.text('Auto-lock inactivity'), findsOneWidget);
  });

  testWidgets('desktop add dropdown keeps item creation inside the panel', (
    tester,
  ) async {
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');
    await pumpHome(tester);

    final addButton = find.byTooltip('New Item (⌘N)');
    final addButtonRect = tester.getRect(addButton);
    await tester.tap(addButton);
    await tester.pumpAndSettle();

    for (final label in [
      'Login',
      'Payment Card',
      'Identity',
      'Authenticator (2FA)',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Add to Vault'), findsOneWidget);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.credit_card_rounded)).color,
      const Color(0xFF059669),
    );
    expect(
      tester.getRect(find.text('Login')).top,
      greaterThanOrEqualTo(addButtonRect.bottom),
    );

    await tester.tap(find.text('Payment Card'));
    await tester.pumpAndSettle();
    expect(find.text('Add card'), findsOneWidget);
    expect(find.text('Card number *'), findsOneWidget);
    expect(find.byTooltip('Close'), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Add card'), findsNothing);
  });

  testWidgets('the desktop shell renders at a narrow desktop width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpHome(tester);

    expect(scopeFinder('All'), findsAtLeastNWidgets(1));
    expect(scopeFinder('Security Health'), findsAtLeastNWidgets(1));
    expect(find.byTooltip('New Item (⌘N)'), findsOneWidget);
    expect(find.byTooltip('Settings (⌘,)'), findsOneWidget);
  });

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

    await tester.tap(scopeFinder('Security Health').first);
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

    await tester.tap(scopeFinder('Security Health').first);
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

    final staleCategory = find.textContaining('Stale (>90 days)');
    if (staleCategory.evaluate().isNotEmpty) {
      await tester.tap(staleCategory.first);
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('Long Time No Change'), findsWidgets);
    expect(find.text('Ancient Login'), findsAtLeastNWidgets(1));
  });
}
