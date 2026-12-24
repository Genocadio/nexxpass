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

void main() {
  late FakeVaultService fakeVault;
  late FakeTotpService fakeTotp;
  late FakeQrScanner fakeQr;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    await fakeVault.addFolder(name: 'Personal');
    VaultService.instance = fakeVault;
    fakeTotp = FakeTotpService();
    TotpService.instance = fakeTotp;
    fakeQr = FakeQrScanner();
    QrScanner.instance = fakeQr;
  });

  tearDown(() {
    TotpService.instance = RustTotpService();
    QrScanner.instance = const CameraQrScanner();
  });

  Future<void> pumpEditor(
    WidgetTester tester, {
    String? uuid,
    String? initialKind,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RecordEditScreen(uuid: uuid, initialKind: initialKind),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Leave no editor (and therefore no countdown timer) mounted at the end of
  /// a test that did not save.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  testWidgets('an authenticator-only record stores just its key', (
    tester,
  ) async {
    await pumpEditor(tester, initialKind: 'authenticator');

    // The narrow form: no login credentials, no matching-URI section.
    expect(find.widgetWithText(TextField, 'Username / Email'), findsNothing);
    expect(find.widgetWithText(TextField, 'Password'), findsNothing);
    expect(find.text('Where this record applies'), findsNothing);
    expect(
      find.widgetWithText(TextField, 'Authenticator key *'),
      findsOneWidget,
    );

    await tester.enterText(
      find.widgetWithText(TextField, 'Title (optional)'),
      'GitHub 2FA',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Authenticator key *'),
      'otpauth://totp/GitHub:ada@example.com?secret=JBSWY3DPEHPK3PXP'
      '&issuer=GitHub',
    );
    await tester.pumpAndSettle();
    // The pasted link already renders as a live code with its countdown.
    expect(find.text('123 456'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final records = await fakeVault.listRecords();
    expect(records.single.recordType, 'authenticator');
    final saved = await fakeVault.getRecord(records.single.uuid);
    // The otpauth link round-trips verbatim — issuer, period and all.
    expect(
      saved.totpSecret,
      'otpauth://totp/GitHub:ada@example.com?secret=JBSWY3DPEHPK3PXP'
      '&issuer=GitHub',
    );
    expect(saved.username, isEmpty);
    expect(saved.password, isEmpty);
    expect(saved.uris, isEmpty);
  });

  testWidgets('an authenticator cannot be saved without its key', (
    tester,
  ) async {
    await pumpEditor(tester, initialKind: 'authenticator');

    await tester.enterText(
      find.widgetWithText(TextField, 'Title (optional)'),
      'No key',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('An authenticator needs its key.'), findsOneWidget);
    expect(await fakeVault.listRecords(), isEmpty);
    await unmount(tester);
  });

  testWidgets('a login keeps an optional 2FA key and previews the live code', (
    tester,
  ) async {
    await pumpEditor(tester);

    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'GitHub');
    await tester.enterText(
      find.widgetWithText(TextField, 'Username / Email'),
      'ada',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Password'),
      'hunter2',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Authenticator (2FA)'),
      'JBSWY3DPEHPK3PXP',
    );
    await tester.pumpAndSettle();

    // The field supports the authenticator: the code and its countdown show
    // right there in the form, before anything is saved.
    expect(find.text('123 456'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.textContaining(RegExp(r'^\d+s$')), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final records = await fakeVault.listRecords();
    expect(records.single.recordType, 'login');
    final saved = await fakeVault.getRecord(records.single.uuid);
    expect(saved.totpSecret, 'JBSWY3DPEHPK3PXP');
    // The input went through the validator, not straight to storage.
    expect(fakeTotp.parsedInputs, ['JBSWY3DPEHPK3PXP']);
  });

  testWidgets('a login saved without a 2FA key has none', (tester) async {
    await pumpEditor(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'Plain');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final records = await fakeVault.listRecords();
    final saved = await fakeVault.getRecord(records.single.uuid);
    expect(saved.totpSecret, isNull);
    expect(fakeTotp.parsedInputs, isEmpty);
  });

  testWidgets('a rejected key is reported and nothing is written', (
    tester,
  ) async {
    fakeTotp.rejectWith = 'secret contains characters that are not base32';
    await pumpEditor(tester);

    await tester.enterText(
      find.widgetWithText(TextField, 'Title *'),
      'Bad key',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Authenticator (2FA)'),
      'not!base32',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // The save-time validator's message (the inline preview prefixes it with
    // "Authenticator setup is invalid:", so the plain string is unique).
    expect(
      find.text('secret contains characters that are not base32'),
      findsOneWidget,
    );
    expect(await fakeVault.listRecords(), isEmpty);
    await unmount(tester);
  });

  testWidgets('editing a login shows its stored key and keeps it on save', (
    tester,
  ) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpEditor(tester, uuid: uuid);

    expect(find.text('Edit login'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.widgetWithText(TextField, 'Authenticator (2FA)'),
          )
          .controller!
          .text,
      'JBSWY3DPEHPK3PXP',
    );
    // The stored key renders its live code on open.
    expect(find.text('123 456'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Password'),
      'rotated',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = await fakeVault.getRecord(uuid);
    expect(saved.totpSecret, 'JBSWY3DPEHPK3PXP');
    expect(saved.password, 'rotated');
    await unmount(tester);
  });

  testWidgets('the scan button fills the 2FA field from a decoded QR code', (
    tester,
  ) async {
    fakeQr.result =
        'otpauth://totp/GitHub:ada@example.com?secret=JBSWY3DPEHPK3PXP'
        '&issuer=GitHub';
    await pumpEditor(tester);

    await tester.tap(find.byTooltip('Scan QR code'));
    await tester.pumpAndSettle();

    expect(fakeQr.scanCount, 1);
    // The scanned link lands in the field and previews like a paste.
    expect(
      tester
          .widget<TextField>(
            find.widgetWithText(TextField, 'Authenticator (2FA)'),
          )
          .controller!
          .text,
      contains('otpauth://totp/GitHub'),
    );
    expect(find.text('123 456'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'GitHub');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = await fakeVault.getRecord(
      (await fakeVault.listRecords()).single.uuid,
    );
    expect(saved.totpSecret, contains('otpauth://totp/GitHub'));
    await unmount(tester);
  });

  testWidgets('backing out of the scanner leaves the field untouched', (
    tester,
  ) async {
    fakeQr.result = null;
    await pumpEditor(tester);

    await tester.enterText(
      find.widgetWithText(TextField, 'Title *'),
      'Nothing scanned',
    );
    await tester.tap(find.byTooltip('Scan QR code'));
    await tester.pumpAndSettle();

    expect(fakeQr.scanCount, 1);
    expect(
      tester
          .widget<TextField>(
            find.widgetWithText(TextField, 'Authenticator (2FA)'),
          )
          .controller!
          .text,
      isEmpty,
    );
    await unmount(tester);
  });

  testWidgets('a new authenticator can be linked to an existing login', (
    tester,
  ) async {
    final loginUuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada@example.com',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpEditor(tester, initialKind: 'authenticator');

    await tester.tap(find.text('Link to an existing entry'));
    await tester.pumpAndSettle();
    expect(find.text('Link 2FA to…'), findsOneWidget);

    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();
    // The target replaces the title input: linking never retitles the entry.
    expect(find.widgetWithText(TextField, 'Title *'), findsNothing);
    expect(
      find.textContaining('2FA will be added to this entry'),
      findsOneWidget,
    );

    await tester.enterText(
      find.widgetWithText(TextField, 'Authenticator key *'),
      'JBSWY3DPEHPK3PXP',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // No second record was created — the key went into the login itself.
    final records = await fakeVault.listRecords();
    expect(records, hasLength(1));
    expect(records.single.uuid, loginUuid);
    final saved = await fakeVault.getRecord(loginUuid);
    expect(saved.totpSecret, 'JBSWY3DPEHPK3PXP');
    expect(saved.username, 'ada@example.com');
    expect(saved.password, 'hunter2');
    expect(saved.recordType, rust.RecordType.login);
    await unmount(tester);
  });

  testWidgets('linking requires a key before it saves', (tester) async {
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpEditor(tester, initialKind: 'authenticator');
    await tester.tap(find.text('Link to an existing entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('An authenticator needs its key.'), findsOneWidget);
    final saved = await fakeVault.getRecord(
      (await fakeVault.listRecords()).single.uuid,
    );
    expect(saved.totpSecret, isNull);
    await unmount(tester);
  });

  testWidgets(
    'linking onto a record that already has 2FA asks before replacing',
    (tester) async {
      final loginUuid = await fakeVault.addRecord(
        rust.NewRecord(
          title: 'GitHub',
          username: 'ada',
          password: 'hunter2',
          totpSecret: 'OLDSW3DPEHPK3PXP',
          tags: const [],
          recordType: rust.RecordType.login,
          card: null,
          uris: const [],
        ),
      );

      await pumpEditor(tester, initialKind: 'authenticator');
      await tester.tap(find.text('Link to an existing entry'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('GitHub'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Authenticator key *'),
        'JBSWY3DPEHPK3PXP',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Replace existing 2FA?'), findsOneWidget);
      // Declining changes nothing.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      var saved = await fakeVault.getRecord(loginUuid);
      expect(saved.totpSecret, 'OLDSW3DPEHPK3PXP');

      // Accepting swaps in the new key, still without a second record.
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Replace'));
      await tester.pumpAndSettle();
      saved = await fakeVault.getRecord(loginUuid);
      expect(saved.totpSecret, 'JBSWY3DPEHPK3PXP');
      expect(await fakeVault.listRecords(), hasLength(1));
      await unmount(tester);
    },
  );

  testWidgets('the link picker can be abandoned back to a standalone entry', (
    tester,
  ) async {
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await pumpEditor(tester, initialKind: 'authenticator');
    await tester.tap(find.text('Link to an existing entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('2FA will be added to this entry'),
      findsOneWidget,
    );

    // Unchain: the title field comes back, so the record is standalone again.
    await tester.tap(find.byTooltip('Not linking — create a new entry'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Title (optional)'), findsOneWidget);
    expect(
      find.textContaining('2FA will be added to this entry'),
      findsNothing,
    );

    await tester.enterText(
      find.widgetWithText(TextField, 'Title (optional)'),
      'GitHub 2FA',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Authenticator key *'),
      'JBSWY3DPEHPK3PXP',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final records = await fakeVault.listRecords();
    expect(records, hasLength(2));
    expect(records.map((r) => r.recordType), contains('authenticator'));
    await unmount(tester);
  });

  testWidgets('choosing Authenticator opens the scanner by default', (
    tester,
  ) async {
    fakeQr.result = null;
    await pumpEditor(tester, initialKind: 'authenticator');

    // Scanning is the default way in; backing out leaves the manual form.
    expect(fakeQr.scanCount, 1);
    expect(
      find.widgetWithText(TextField, 'Authenticator key *'),
      findsOneWidget,
    );
    await unmount(tester);
  });

  testWidgets('a scan fills the title from the QR and saves without retyping', (
    tester,
  ) async {
    fakeQr.result =
        'otpauth://totp/GitHub:ada@example.com?secret=JBSWY3DPEHPK3PXP'
        '&issuer=GitHub';
    await pumpEditor(tester, initialKind: 'authenticator');

    // Everything the code carries is captured: the link round-trips and the
    // issuer stands in for the optional title.
    expect(fakeQr.scanCount, 1);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, 'Title (optional)'))
          .controller!
          .text,
      'GitHub',
    );

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final records = await fakeVault.listRecords();
    expect(records.single.recordType, 'authenticator');
    expect(records.single.title, 'GitHub');
    final saved = await fakeVault.getRecord(records.single.uuid);
    expect(
      saved.totpSecret,
      contains('otpauth://totp/GitHub:ada@example.com?secret='),
    );
    await unmount(tester);
  });

  testWidgets('a bare scanned key saves with a fallback title', (tester) async {
    fakeQr.result = 'JBSWY3DPEHPK3PXP';
    await pumpEditor(tester, initialKind: 'authenticator');

    // A bare base32 key carries no issuer/account, so the title is left for
    // the user — and when they don't supply one, Save names the entry itself.
    expect(fakeQr.scanCount, 1);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, 'Title (optional)'))
          .controller!
          .text,
      isEmpty,
    );

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final records = await fakeVault.listRecords();
    expect(records.single.recordType, 'authenticator');
    expect(records.single.title, 'Authenticator');
    await unmount(tester);
  });

  testWidgets('the focus flag opens the 2FA field focused', (tester) async {
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        card: null,
        uris: const [],
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RecordEditScreen(uuid: uuid, focusTotp: true)),
      ),
    );
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(
      find.widgetWithText(TextField, 'Authenticator (2FA)'),
    );
    expect(field.focusNode!.hasFocus, isTrue);
    await unmount(tester);
  });
}
