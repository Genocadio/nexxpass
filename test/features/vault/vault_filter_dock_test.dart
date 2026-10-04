import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
        Uint8List.fromList('testpassword123'.codeUnits));

    // One of each dock-filterable type the editor or autofill can create.
    await fakeVault.addRecord(rust.NewRecord(
      title: 'GitHub',
      username: 'ada@example.com',
      password: 'pw',
      tags: const [],
      recordType: rust.RecordType.login,
      card: null,
      uris: const [],
    ));
    // A login with 2FA linked to it: filterable as 2FA *and* as a login.
    await fakeVault.addRecord(rust.NewRecord(
      title: 'Dropbox',
      username: 'ada@example.com',
      password: 'pw',
      totpSecret: 'JBSWY3DPEHPK3PXP',
      tags: const [],
      recordType: rust.RecordType.login,
      card: null,
      uris: const [],
    ));
    await fakeVault.addRecord(rust.NewRecord(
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
    ));
    await fakeVault.addRecord(rust.NewRecord(
      title: 'GitHub 2FA',
      username: '',
      password: '',
      totpSecret: 'JBSWY3DPEHPK3PXP',
      tags: const [],
      recordType: rust.RecordType.authenticator,
      card: null,
      uris: const [],
    ));

    VaultService.instance = fakeVault;
    AutofillPlatformService.instance = FakeAutofillPlatformService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: VaultHomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> selectFilter(WidgetTester tester, String label) async {
    await tester.tap(find.byTooltip('Filter records'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  testWidgets('the category filter dropdown filters the list to one record type on tap',
      (tester) async {
    await pumpHome(tester);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub 2FA'), findsOneWidget);

    await selectFilter(tester, 'Cards');

    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('GitHub 2FA'), findsNothing);
  });

  testWidgets('selecting All filter clears it back to everything',
      (tester) async {
    await pumpHome(tester);

    await selectFilter(tester, 'Logins');
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsNothing);

    await selectFilter(tester, 'All');

    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub 2FA'), findsOneWidget);
  });

  testWidgets('a filter with no records says so instead of "no items yet"',
      (tester) async {
    await pumpHome(tester);

    await selectFilter(tester, 'Identities');

    expect(find.text('No results found.'), findsOneWidget);
    expect(find.text('No items yet.'), findsNothing);
  });

  testWidgets('the type filter combines with the search box',
      (tester) async {
    await pumpHome(tester);

    await selectFilter(tester, 'Logins');

    await tester.enterText(find.byType(TextField).at(0), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No results found.'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), 'git');
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('GitHub 2FA'), findsOneWidget);
  });

  testWidgets('the Logins filter includes standalone 2FA entries',
      (tester) async {
    await pumpHome(tester);

    await selectFilter(tester, 'Logins');

    expect(find.text('Dropbox'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('GitHub 2FA'), findsOneWidget);
    expect(find.text('Visa'), findsNothing);
  });

  testWidgets('rows with 2FA wear a clock-ring copy button',
      (tester) async {
    await pumpHome(tester);

    final clocks = find.byTooltip('Copy 2FA code');
    expect(clocks, findsNWidgets(2));

    await selectFilter(tester, 'Cards');
    expect(clocks, findsNothing);
  });

  testWidgets('the single dock offers Vault, Monitor, Add, Generator and Settings',
      (tester) async {
    await pumpHome(tester);

    expect(find.text('Vault'), findsOneWidget);
    expect(find.text('Monitor'), findsOneWidget);
    expect(find.text('Generator'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.byTooltip('Add item'), findsOneWidget);
  });

  testWidgets('switching to the Generator tab shows password generator',
      (tester) async {
    await pumpHome(tester);

    await tester.tap(find.text('Generator'));
    await tester.pumpAndSettle();

    expect(find.text('Regenerate'), findsOneWidget);
    expect(find.text('Options'), findsOneWidget);
  });

  testWidgets('switching to the Monitor tab shows password health dashboard',
      (tester) async {
    await pumpHome(tester);

    await tester.tap(find.text('Monitor'));
    await tester.pumpAndSettle();

    expect(find.text('Security Monitor'), findsOneWidget);
    expect(find.text('/100'), findsOneWidget);
    expect(find.text('Weak Passwords'), findsOneWidget);
    expect(find.text('Reused Passwords'), findsOneWidget);
  });

  testWidgets('switching to the Settings tab shows vault settings',
      (tester) async {
    await pumpHome(tester);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('Change master password'), findsOneWidget);
    expect(find.text('Auto-lock inactivity'), findsOneWidget);
  });

  testWidgets('the add button opens modal with record kinds',
      (tester) async {
    await pumpHome(tester);

    await tester.tap(find.byTooltip('Add item'));
    await tester.pumpAndSettle();

    for (final label in ['Login', 'Payment Card', 'Identity', 'Authenticator (2FA)']) {
      expect(find.text(label), findsOneWidget);
    }

    // Dismiss without choosing.
    await tester.tapAt(const Offset(20, 80));
    await tester.pumpAndSettle();
    expect(find.text('Payment Card'), findsNothing);
  });

  testWidgets('the whole dock fits a 360dp-wide screen without overflowing',
      (tester) async {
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
}
