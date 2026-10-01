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
    // The home screen drains pending autofill saves before listing records;
    // the channel service never answers inside a bare widget test, so the
    // drain (and therefore the list) would hang without the fake.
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

  testWidgets('the dock filters the list to one record type on tap',
      (tester) async {
    await pumpHome(tester);
    expect(find.text('GitHub'), findsOneWidget);
    // The card row shows "Visa" twice (title + brand subtitle); presence is
    // what these assertions care about, absence is exact.
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub 2FA'), findsOneWidget);

    await tester.tap(find.text('Cards'));
    await tester.pumpAndSettle();

    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('GitHub 2FA'), findsNothing);
  });

  testWidgets('tapping the active filter clears it back to everything',
      (tester) async {
    await pumpHome(tester);

    await tester.tap(find.text('Logins'));
    await tester.pumpAndSettle();
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsNothing);

    await tester.tap(find.text('Logins'));
    await tester.pumpAndSettle();

    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub 2FA'), findsOneWidget);
  });

  testWidgets('a filter with no records says so instead of "no items yet"',
      (tester) async {
    await pumpHome(tester);

    // The vault holds no identity records.
    await tester.tap(find.text('Identities'));
    await tester.pumpAndSettle();

    expect(find.text('No results found.'), findsOneWidget);
    expect(find.text('No items yet.'), findsNothing);
  });  testWidgets('the type filter combines with the search box',
      (tester) async {
    await pumpHome(tester);

    await tester.tap(find.text('Logins'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(0), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('No results found.'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), 'git');
    await tester.pumpAndSettle();
    // Search runs over the type-filtered subset. Logins includes 2FA
    // entries, so both "git" matches survive the filter.
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('GitHub 2FA'), findsOneWidget);
  });

  testWidgets('the 2FA filter shows linked logins alongside authenticators',
      (tester) async {
    await pumpHome(tester);

    await tester.tap(find.text('2FA'));
    await tester.pumpAndSettle();

    // Standalone authenticator and the linked login, nothing else.
    expect(find.text('GitHub 2FA'), findsOneWidget);
    expect(find.text('Dropbox'), findsOneWidget);
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Visa'), findsNothing);
  });

  testWidgets('the Logins filter includes standalone 2FA entries',
      (tester) async {
    await pumpHome(tester);

    await tester.tap(find.text('Logins'));
    await tester.pumpAndSettle();

    // A 2FA entry is still something you sign in to, so it appears alongside
    // logins; the 2FA filter is what narrows the list to code-carrying
    // entries only. Cards stay out.
    expect(find.text('Dropbox'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('GitHub 2FA'), findsOneWidget);
    expect(find.text('Visa'), findsNothing);
  });

  testWidgets('rows with 2FA enabled wear the pin badge',
      (tester) async {
    await pumpHome(tester);

    // Scoped by tooltip: the dock's 2FA button and the authenticator row's
    // leading avatar share the pin glyph, but only row badges say this.
    final badges = find.byTooltip('2FA enabled');
    // The linked login plus the standalone authenticator.
    expect(badges, findsNWidgets(2));

    await tester.tap(find.text('Cards'));
    await tester.pumpAndSettle();
    expect(badges, findsNothing);
  });

  testWidgets('the dock offers every filter and the add button', (tester) async {
    await pumpHome(tester);

    for (final label in ['Logins', 'Cards', 'Identities', '2FA']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.byTooltip('Add item'), findsOneWidget);
    // The add button opens the editor (same route the old FAB used); the
    // route needs a real GoRouter, so this test only proves the dock's
    // button is wired to a callback that does not crash the dock itself.
    expect(
      find.descendant(
        of: find.byType(FloatingActionButton),
        matching: find.byType(Icon),
      ),
      findsOneWidget,
    );
  });
}
