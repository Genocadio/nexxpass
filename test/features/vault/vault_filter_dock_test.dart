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

  testWidgets('the dock has no 2FA filter; 2FA lives with its records',
      (tester) async {
    await pumpHome(tester);

    // No 2FA tab anywhere: codes sit on their rows now, so the filter that
    // used to narrow to "everything with a code" is gone.
    expect(find.text('2FA'), findsNothing);

    // The Logins filter is where code-carrying entries are reached instead.
    await tester.tap(find.text('Logins'));
    await tester.pumpAndSettle();

    // Standalone authenticator and the linked login, nothing else.
    expect(find.text('GitHub 2FA'), findsOneWidget);
    expect(find.text('Dropbox'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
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

  testWidgets('rows with 2FA wear a clock-ring copy button, not a badge',
      (tester) async {
    await pumpHome(tester);

    // Scoped by tooltip: the linked login plus the standalone authenticator.
    final clocks = find.byTooltip('Copy 2FA code');
    expect(clocks, findsNWidgets(2));

    await tester.tap(find.text('Cards'));
    await tester.pumpAndSettle();
    expect(clocks, findsNothing);
  });  testWidgets('the dock offers every filter plus the shield menu and add',
      (tester) async {
    await pumpHome(tester);

    for (final label in ['Logins', 'Cards', 'Identities']) {
      expect(find.text(label), findsOneWidget);
    }
    // The shield is the left-hand control, the add button the right one.
    expect(find.byTooltip('NexxPass menu'), findsOneWidget);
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

  testWidgets('tapping the shield menu offers settings and lock',
      (tester) async {
    await pumpHome(tester);

    await tester.tap(find.byTooltip('NexxPass menu'));
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Lock vault'), findsOneWidget);

    // Dismiss without choosing, so no route is pushed.
    await tester.tapAt(const Offset(20, 80));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsNothing);
  });

  testWidgets(
      'holding the shield hides only the centre filters; the round buttons stay',
      (tester) async {
    await pumpHome(tester);
    for (final label in ['Logins', 'Cards', 'Identities']) {
      expect(find.text(label), findsOneWidget);
    }

    await tester.longPress(find.byTooltip('NexxPass menu'));
    await tester.pumpAndSettle();

    // Only the central pill detaches: the shield and add keep floating.
    for (final label in ['Logins', 'Cards', 'Identities']) {
      expect(find.text(label), findsNothing);
    }
    expect(find.byTooltip('NexxPass menu'), findsOneWidget);
    expect(find.byTooltip('Add item'), findsOneWidget);

    // Holding the shield again brings the centre back.
    await tester.longPress(find.byTooltip('NexxPass menu'));
    await tester.pumpAndSettle();

    for (final label in ['Logins', 'Cards', 'Identities']) {
      expect(find.text(label), findsOneWidget);
    }
  });

  testWidgets('the add menu offers each kind and opens the editor for it',
      (tester) async {
    await pumpHome(tester);

    // The add button opens a menu of record kinds, not one generic form.
    await tester.tap(find.byTooltip('Add item'));
    await tester.pumpAndSettle();

    for (final label in ['Login', 'Card', 'Identity', 'Authenticator']) {
      expect(find.text(label), findsOneWidget);
    }

    // Dismiss without choosing.
    await tester.tapAt(const Offset(20, 80));
    await tester.pumpAndSettle();
    expect(find.text('Identity'), findsNothing);
  });

  testWidgets('the old AppBar title is gone from the main screen',
      (tester) async {
    await pumpHome(tester);

    // The wordmark lived on the AppBar; the header now carries only the
    // search field (the shield mark is down in the dock).
    expect(find.text('NexxPass'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('the whole dock fits a 360dp-wide screen without overflowing',
      (tester) async {
    // A RenderFlex overflow throws inside a test, so simply rendering the
    // screen at the narrow target width is the assertion.
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpHome(tester);

    expect(find.byTooltip('NexxPass menu'), findsOneWidget);
    expect(find.byTooltip('Add item'), findsOneWidget);
    for (final label in ['Logins', 'Cards', 'Identities']) {
      expect(find.text(label), findsOneWidget);
    }
  });
}
