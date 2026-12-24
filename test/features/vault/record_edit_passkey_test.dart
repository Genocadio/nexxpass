import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/services/qr_scanner.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/qr_scanner_fake.dart';
import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// P0 regressions: an edit must never strip a passkey credential or rewrite
/// a standalone passkey into a login. `update_record` writes exactly what it
/// is handed, so every save path has to carry the payload through.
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
    TotpService.instance = FakeTotpService();
    QrScanner.instance = FakeQrScanner();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    TotpService.instance = RustTotpService();
    QrScanner.instance = const CameraQrScanner();
  });

  Future<void> pumpEditor(WidgetTester tester, {String? uuid}) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RecordEditScreen(
            uuid: uuid,
            initialKind: uuid == null ? 'login' : null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  Future<String> seedStandalonePasskey() async {
    final uuid = 'pk-standalone';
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
        favorite: true,
        archived: false,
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
    final uuid = 'login-with-passkey';
    await fakeVault.seedRecord(
      rust.Record(
        uuid: uuid,
        title: 'Example login',
        username: 'ada@example.com',
        password: 'hunter2',
        url: 'https://example.com',
        createdAt: 1,
        updatedAt: 1,
        recordType: rust.RecordType.login,
        passkey: passkey,
        favorite: false,
        archived: false,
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

  testWidgets('editing a standalone passkey keeps its type and credential', (
    tester,
  ) async {
    final uuid = await seedStandalonePasskey();

    await pumpEditor(tester, uuid: uuid);

    // The passkey form: no login credentials, credential facts instead.
    expect(find.text('Edit passkey'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Username / Email'), findsNothing);
    expect(find.widgetWithText(TextField, 'Password'), findsNothing);
    expect(find.text('Relying party'), findsOneWidget);
    expect(find.text('Example (example.com)'), findsOneWidget);
    expect(find.text('ada@example.com'), findsOneWidget);
    expect(find.text('cred-abc'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Title *'),
      'Example renamed',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = await fakeVault.getRecord(uuid);
    expect(saved.title, 'Example renamed');
    expect(saved.recordType, rust.RecordType.passkey);
    expect(saved.passkey, isNotNull);
    expect(saved.passkey!.credentialId, 'cred-abc');
    expect(saved.passkey!.privateKey, 'cHJpdmF0ZXNlY3JldA');
    // The favourite flag is not modelled by the form; it must survive.
    expect(saved.favorite, isTrue);
    await unmount(tester);
  });

  testWidgets('editing a login that holds a passkey keeps the credential', (
    tester,
  ) async {
    final uuid = await seedLoginWithPasskey();

    await pumpEditor(tester, uuid: uuid);

    expect(find.text('Edit login'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Username / Email'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Title *'),
      'Example login v2',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = await fakeVault.getRecord(uuid);
    expect(saved.title, 'Example login v2');
    expect(saved.recordType, rust.RecordType.login);
    expect(saved.username, 'ada@example.com');
    expect(saved.password, 'hunter2');
    expect(saved.passkey, isNotNull);
    expect(saved.passkey!.credentialId, 'cred-abc');
    await unmount(tester);
  });

  testWidgets(
    'linking 2FA to a login that holds a passkey leaves the credential intact',
    (tester) async {
      final uuid = await seedLoginWithPasskey();

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: RecordEditScreen(uuid: null, initialKind: 'authenticator'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Link to an existing entry'));
      await tester.pumpAndSettle();
      expect(find.text('Link 2FA to…'), findsOneWidget);
      await tester.tap(find.text('Example login'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Authenticator key *'),
        'JBSWY3DPEHPK3PXP',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final saved = await fakeVault.getRecord(uuid);
      expect(saved.totpSecret, 'JBSWY3DPEHPK3PXP');
      expect(saved.recordType, rust.RecordType.login);
      expect(saved.passkey, isNotNull);
      expect(saved.passkey!.credentialId, 'cred-abc');
      expect(saved.username, 'ada@example.com');
      expect(saved.password, 'hunter2');
      await unmount(tester);
    },
  );
}
