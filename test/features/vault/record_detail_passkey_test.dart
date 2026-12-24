import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/features/vault/providers/vault_provider.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// P1: the detail screen must present a passkey's credential facts (instead
/// of empty username/password tiles) and offer a detach action that removes
/// the credential and nothing else.
void main() {
  late FakeVaultService fakeVault;

  final passkey = rust.PasskeyData(
    credentialId: 'cred-abc',
    rpId: 'example.com',
    rpName: 'Example',
    userId: 'dXNlcg',
    userName: 'ada@example.com',
    userDisplayName: 'Ada',
    privateKey: 'cHJpdmF0ZXNlY3JldA',
    publicKeyCose: 'cHVibGlja2V5',
    signCount: 0,
    discoverable: true,
    transports: const ['internal'],
  );

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    await fakeVault.addFolder(name: 'Personal');
    VaultService.instance = fakeVault;
    // The login record carries a TOTP secret, and its detail tile renders a
    // live code on init.
    TotpService.instance = FakeTotpService(codes: ['654321']);
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    TotpService.instance = RustTotpService();
  });

  Future<void> pumpDetail(WidgetTester tester, String uuid) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RecordDetailScreen(uuid: uuid)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<String> seedStandalonePasskey() async {
    const uuid = 'pk-standalone';
    await fakeVault.seedRecord(
      rust.Record(
        uuid: uuid,
        title: 'Example',
        username: '',
        password: '',
        url: 'https://example.com',
        createdAt: 1,
        updatedAt: 1,
        recordType: rust.RecordType.passkey,
        passkey: passkey,
        tags: const [],
        uris: [
          rust.RecordUri(
            uri: 'https://example.com',
            matchMode: 'domain',
            pattern: '',
          ),
        ],
        folderUuid: 'folder-1',
        attachments: const [],
      ),
    );
    return uuid;
  }

  Future<String> seedLoginWithPasskey() async {
    const uuid = 'login-with-passkey';
    await fakeVault.seedRecord(
      rust.Record(
        uuid: uuid,
        title: 'Example login',
        username: 'ada@example.com',
        password: 'hunter2',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        url: 'https://example.com',
        createdAt: 1,
        updatedAt: 1,
        recordType: rust.RecordType.login,
        passkey: passkey,
        tags: const [],
        uris: [
          rust.RecordUri(
            uri: 'https://example.com',
            matchMode: 'domain',
            pattern: '',
          ),
        ],
        folderUuid: 'folder-1',
        attachments: const [],
      ),
    );
    return uuid;
  }

  testWidgets('a standalone passkey shows its credential facts, not empty '
      'login fields', (tester) async {
    final uuid = await seedStandalonePasskey();

    await pumpDetail(tester, uuid);

    expect(find.text('Passkey for'), findsOneWidget);
    expect(find.text('Example (example.com)'), findsOneWidget);
    expect(find.text('Passkey user'), findsOneWidget);
    expect(find.text('ada@example.com'), findsOneWidget);
    expect(find.text('Credential ID'), findsOneWidget);
    expect(find.text('cred-abc'), findsOneWidget);
    expect(find.text('This entry is a passkey'), findsOneWidget);

    // No dead login rows: the record has neither.
    expect(find.text('Username'), findsNothing);
    expect(find.text('Password'), findsNothing);
    // A standalone passkey cannot be detached — the entry *is* the credential.
    expect(find.text('Remove passkey'), findsNothing);
  });

  testWidgets(
    'a login that holds a passkey shows facts and the detach action',
    (tester) async {
      final uuid = await seedLoginWithPasskey();

      await pumpDetail(tester, uuid);

      // The login's own fields still come first.
      expect(find.text('Username'), findsOneWidget);
      expect(find.text('ada@example.com'), findsOneWidget);

      // The passkey facts sit below the fold on a record that also has
      // username/password/TOTP rows.
      await tester.scrollUntilVisible(
        find.text('Credential ID'),
        300,
        scrollable: find.byType(Scrollable),
      );
      expect(find.text('Passkey for'), findsOneWidget);
      expect(find.text('Example (example.com)'), findsOneWidget);
      expect(find.text('Credential ID'), findsOneWidget);
      expect(find.text('Remove passkey'), findsOneWidget);
    },
  );

  testWidgets('detaching removes the credential and keeps the login', (
    tester,
  ) async {
    final uuid = await seedLoginWithPasskey();

    await pumpDetail(tester, uuid);

    final detach = find.text('Remove passkey');
    await tester.scrollUntilVisible(
      detach,
      300,
      scrollable: find.byType(Scrollable),
    );
    await tester.ensureVisible(detach);
    await tester.pumpAndSettle();
    await tester.tap(detach);
    await tester.pumpAndSettle();
    expect(find.text('Remove passkey?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();

    expect(find.text('Passkey removed'), findsOneWidget);

    final saved = await fakeVault.getRecord(uuid);
    expect(saved.passkey, isNull);
    expect(saved.recordType, rust.RecordType.login);
    expect(saved.username, 'ada@example.com');
    expect(saved.password, 'hunter2');
    expect(saved.totpSecret, 'JBSWY3DPEHPK3PXP');
    expect(saved.title, 'Example login');
    expect(saved.folderUuid, 'folder-1');
  });

  testWidgets('cancelling the detach dialog keeps the credential', (
    tester,
  ) async {
    final uuid = await seedLoginWithPasskey();

    await pumpDetail(tester, uuid);

    final detach = find.text('Remove passkey');
    await tester.scrollUntilVisible(
      detach,
      300,
      scrollable: find.byType(Scrollable),
    );
    await tester.ensureVisible(detach);
    await tester.pumpAndSettle();
    await tester.tap(detach);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    final saved = await fakeVault.getRecord(uuid);
    expect(saved.passkey, isNotNull);
    expect(saved.passkey!.credentialId, 'cred-abc');
  });

  test('moving a record keeps its passkey; withoutPasskey only drops the '
      'credential', () async {
    final uuid = await seedLoginWithPasskey();
    final rec = await fakeVault.getRecord(uuid);

    final moved = withFolder(rec, 'other-folder');
    expect(moved.passkey?.credentialId, 'cred-abc');
    expect(moved.folderUuid, 'other-folder');

    final detached = withoutPasskey(rec);
    expect(detached.passkey, isNull);
    expect(detached.recordType, rust.RecordType.login);
    expect(detached.username, rec.username);
    expect(detached.password, rec.password);
    expect(detached.totpSecret, rec.totpSecret);
    expect(detached.folderUuid, rec.folderUuid);
  });
}
