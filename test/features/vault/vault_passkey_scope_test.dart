import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// P2: standalone passkeys are first-class in the vault — their own scope in
/// the sidebar, their own row label, and type-exact filtering (never leaked
/// into the Logins scope, never swallowing other types).
///
/// These are the phone dashboard's scope cards (All, Logins, Passkeys, 2FA):
/// tests run on a phone-sized screen, and a card opens its list, which
/// "Back to dashboard" leaves.
void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );

    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada@example.com',
        password: 'pw',
        tags: const [],
        recordType: rust.RecordType.login,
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
    // A standalone passkey: no username of its own, the credential is the
    // whole record.
    await fakeVault.seedRecord(
      rust.Record(
        uuid: 'pk-1',
        title: 'Example',
        username: '',
        password: '',
        url: 'https://example.com',
        createdAt: 1,
        updatedAt: 1,
        recordType: rust.RecordType.passkey,
        passkey: const rust.PasskeyData(
          credentialId: 'cred-1',
          rpId: 'example.com',
          rpName: 'Example',
          userId: 'dXNlcg',
          userName: 'ada@example.com',
          userDisplayName: 'Ada',
          privateKey: 'cHJpdmF0',
          publicKeyCose: 'cHVibGlj',
          signCount: 0,
          discoverable: true,
          transports: ['internal'],
        ),
        tags: const [],
        uris: const [],
        attachments: const [],
      ),
    );

    VaultService.instance = fakeVault;
    AutofillPlatformService.instance = FakeAutofillPlatformService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  void giveRoom(WidgetTester tester) {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
    );
    await tester.pumpAndSettle();
  }

  Finder scopeFinder(String label) => find.text(label);

  /// Opens a scope card, leaving any list already open first.
  Future<void> openScope(WidgetTester tester, String label) async {
    final back = find.byTooltip('Back to dashboard');
    if (back.evaluate().isNotEmpty) {
      await tester.tap(back.first);
      await tester.pumpAndSettle();
    }
    await tester.tap(scopeFinder(label).last);
    await tester.pumpAndSettle();
  }

  testWidgets('the sidebar earns a Passkeys scope when one exists', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    expect(scopeFinder('Passkeys'), findsAtLeastNWidgets(1));
    // Its neighbours still hold their own scopes.
    expect(scopeFinder('Logins'), findsAtLeastNWidgets(1));
    expect(scopeFinder('Cards'), findsAtLeastNWidgets(1));
  });

  testWidgets('the Passkeys scope lists only passkey records', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Passkeys');

    // The row subtitle is the credential's user name (the list projection),
    // not a generic type label.
    expect(find.text('Example'), findsAtLeastNWidgets(1));
    expect(find.text('ada@example.com'), findsAtLeastNWidgets(1));
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Visa'), findsNothing);
  });

  testWidgets('the Logins scope never absorbs a standalone passkey', (
    tester,
  ) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'Logins');

    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Example'), findsNothing);
    expect(find.text('Visa'), findsNothing);
  });

  testWidgets('the All scope carries every type together', (tester) async {
    giveRoom(tester);
    await pumpHome(tester);

    await openScope(tester, 'All');

    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Visa'), findsAtLeastNWidgets(1));
    expect(find.text('Example'), findsAtLeastNWidgets(1));
  });

  testWidgets(
    'a login record with attached passkey and 2FA counts as 1 in All, but surfaces across Logins, Passkeys, and 2FA',
    (tester) async {
      // Re-seed with ONLY a single unified record: a login carrying both 2FA and passkey
      fakeVault = FakeVaultService(hasVault: true);
      await fakeVault.unlockVault(
        Uint8List.fromList('testpassword123'.codeUnits),
      );
      await fakeVault.seedRecord(
        rust.Record(
          uuid: 'unified-login-1',
          title: 'Google',
          username: 'user@gmail.com',
          password: 'superpassword',
          totpSecret: 'JBSWY3DPEHPK3PXP',
          url: 'https://google.com',
          createdAt: 100,
          updatedAt: 100,
          recordType: rust.RecordType.login,
          passkey: const rust.PasskeyData(
            credentialId: 'cred-google',
            rpId: 'google.com',
            rpName: 'Google',
            userId: 'dXNlcg',
            userName: 'user@gmail.com',
            userDisplayName: 'User',
            privateKey: 'cHJpdmF0',
            publicKeyCose: 'cHVibGlj',
            signCount: 0,
            discoverable: true,
            transports: ['internal'],
          ),
          tags: const [],
          uris: const [],
          attachments: const [],
        ),
      );
      VaultService.instance = fakeVault;

      // Assert stored records is strictly 1 (never 3 separate records created)
      expect(fakeVault.storedSummaries.length, equals(1));

      giveRoom(tester);
      await pumpHome(tester);

      // The dashboard offers All, Logins, Passkeys and 2FA scopes.
      expect(scopeFinder('All'), findsAtLeastNWidgets(1));
      expect(scopeFinder('Logins'), findsAtLeastNWidgets(1));
      expect(scopeFinder('Passkeys'), findsAtLeastNWidgets(1));
      expect(scopeFinder('2FA'), findsAtLeastNWidgets(1));

      // All shows 1 record
      await openScope(tester, 'All');
      expect(find.text('Google'), findsOneWidget);
      expect(find.text('user@gmail.com'), findsOneWidget);
      // Passkey icon indicator is visible on the record row
      expect(find.byIcon(Icons.vpn_key_outlined), findsAtLeastNWidgets(1));

      // Logins shows this record
      await openScope(tester, 'Logins');
      expect(find.text('Google'), findsOneWidget);

      // Passkeys shows this record
      await openScope(tester, 'Passkeys');
      expect(find.text('Google'), findsOneWidget);

      // 2FA shows this record
      await openScope(tester, '2FA');
      expect(find.text('Google'), findsOneWidget);
    },
  );
}
