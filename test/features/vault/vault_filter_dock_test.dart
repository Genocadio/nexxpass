import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/providers/vault_provider.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:nexxpass/services/system_theme_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// The macOS shell: sidebar scopes and folders, the list pane's search and
/// tools, the monitor and settings. Every test runs as macOS, whatever
/// machine runs the suite.
final _macOS = TargetPlatformVariant.only(TargetPlatform.macOS);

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

  /// Sidebar items are labelled at full width and icon-only (tooltip) when
  /// the window is narrow.
  Finder sidebar(String label) {
    final byText = find.text(label);
    if (byText.evaluate().isNotEmpty) return byText;
    return find.byTooltip(label);
  }

  Future<void> openScope(WidgetTester tester, String label) async {
    await tester.tap(sidebar(label).first);
    await tester.pumpAndSettle();
  }

  Finder searchField() => find.widgetWithText(TextField, 'Search');

  testWidgets('the sidebar shows the scopes that hold something', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    for (final scope in ['All Items', 'Favorites', 'Cards', '2FA Codes']) {
      expect(sidebar(scope), findsAtLeastNWidgets(1), reason: scope);
    }
    expect(sidebar('Password Monitor'), findsAtLeastNWidgets(1));
    // Nothing of these kinds, so no scope for them; trash is empty.
    expect(sidebar('Identities'), findsNothing);
    expect(sidebar('Recently Deleted'), findsNothing);

    for (final title in ['GitHub', 'Dropbox', 'Visa', 'GitHub 2FA']) {
      expect(find.text(title), findsAtLeastNWidgets(1), reason: title);
    }
  }, variant: _macOS);

  testWidgets('a category scopes the list to one record type', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Cards');

    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('GitHub 2FA'), findsNothing);
  }, variant: _macOS);

  testWidgets('All Items clears the scope back to everything', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, '2FA Codes');
    expect(find.text('GitHub 2FA'), findsOneWidget);
    expect(find.text('Visa'), findsNothing);

    await openScope(tester, 'All Items');

    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub 2FA'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('a search with no matches says so', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.enterText(searchField(), 'zzz');
    await tester.pumpAndSettle();

    expect(find.text('No matching records'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('the search combines with the active scope', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, '2FA Codes');

    await tester.enterText(searchField(), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No matching records'), findsOneWidget);

    await tester.enterText(searchField(), 'git');
    await tester.pumpAndSettle();
    expect(find.text('GitHub 2FA'), findsOneWidget);
    // A login matching "git", but outside the 2FA scope.
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Dropbox'), findsNothing);
  }, variant: _macOS);

  testWidgets('rows with 2FA carry a copy-code button', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    final clocks = find.byTooltip('Copy 2FA code');
    expect(clocks, findsNWidgets(2));

    await openScope(tester, 'Cards');
    expect(clocks, findsNothing);
  }, variant: _macOS);

  testWidgets('the shell offers the generator, new item, settings and lock', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    expect(find.byTooltip('Generate password'), findsOneWidget);
    expect(find.byTooltip('New item'), findsOneWidget);
    expect(find.byTooltip('Settings'), findsOneWidget);
    expect(find.byTooltip('Lock Vault'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('the generator opens with its controls', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.byTooltip('Generate password'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Regenerate'), findsOneWidget);
    expect(find.text('Length'), findsOneWidget);
    expect(find.text('Copy Password'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('the monitor shows the vault health breakdown', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Password Monitor');

    expect(find.text('Health breakdown'), findsOneWidget);
    expect(find.text('Weak '), findsOneWidget);
    expect(find.text('Reused '), findsOneWidget);
    expect(find.text('Strengthen'), findsWidgets);
  }, variant: _macOS);

  testWidgets('Settings opens the categories in the window', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    for (final c in ['General', 'Security', 'Sync', 'AutoFill']) {
      expect(find.text(c), findsAtLeastNWidgets(1), reason: c);
    }
    expect(find.text('Import & Export'), findsOneWidget);
    expect(find.text('Back to Vault'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('New item picks a type and opens its editor in the panel', (
    tester,
  ) async {
    giveRoom(tester);
    await fakeVault.addFolder(name: 'Personal');
    await pumpHome(tester);

    final addButton = find.byTooltip('New item');
    final addRect = tester.getRect(addButton);
    await tester.tap(addButton);
    await tester.pumpAndSettle();

    for (final label in ['Login', 'Payment Card', 'Identity', 'Secure Note']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    // The picker drops down from the button rather than covering it.
    expect(
      tester.getRect(find.text('Login')).top,
      greaterThanOrEqualTo(addRect.bottom),
    );

    await tester.tap(find.text('Payment Card'));
    await tester.pumpAndSettle();
    expect(find.text('New Payment Card'), findsOneWidget);
    expect(find.widgetWithText(TextField, '1234 5678 9012 3456'), findsOne);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('New Payment Card'), findsNothing);
  }, variant: _macOS);

  testWidgets('a narrow window keeps every tool on an icon rail', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await pumpHome(tester);

    for (final tip in [
      'All Items',
      'Password Monitor',
      'Settings',
      'Lock Vault',
      'New item',
    ]) {
      expect(find.byTooltip(tip), findsAtLeastNWidgets(1), reason: tip);
    }
    expect(find.text('GitHub'), findsOneWidget);
  }, variant: _macOS);

  testWidgets('no pull-to-refresh anywhere in the vault', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    expect(find.byType(RefreshIndicator), findsNothing);
    await openScope(tester, 'Cards');
    expect(find.byType(RefreshIndicator), findsNothing);
    await openScope(tester, 'Password Monitor');
    expect(find.byType(RefreshIndicator), findsNothing);
  }, variant: _macOS);

  testWidgets('the monitor audits again when storage changes underneath it', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Password Monitor');
    expect(find.text('Ancient Login'), findsNothing);

    // A write anywhere in the app rewrites this provider; the monitor has
    // no button for it, so that stream is the only trigger.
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

    await tester.tap(find.textContaining('Old ').last);
    await tester.pumpAndSettle();
    expect(find.text('Ancient Login'), findsAtLeastNWidgets(1));
  }, variant: _macOS);
}
