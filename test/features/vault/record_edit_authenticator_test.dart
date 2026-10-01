import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_edit_screen.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;
  late FakeTotpService fakeTotp;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
        Uint8List.fromList('testpassword123'.codeUnits));
    VaultService.instance = fakeVault;
    fakeTotp = FakeTotpService();
    TotpService.instance = fakeTotp;
  });

  tearDown(() {
    TotpService.instance = RustTotpService();
  });

  Future<void> pumpEditor(WidgetTester tester, {String? uuid}) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RecordEditScreen(uuid: uuid)),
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

  testWidgets('an authenticator-only record stores just its key',
      (tester) async {
    await pumpEditor(tester);

    await tester.tap(find.text('Authenticator'));
    await tester.pumpAndSettle();

    // The narrow form: no login credentials, no matching-URI section.
    expect(find.widgetWithText(TextField, 'Username / Email'), findsNothing);
    expect(find.widgetWithText(TextField, 'Password'), findsNothing);
    expect(find.text('Where this record applies'), findsNothing);
    expect(find.widgetWithText(TextField, 'Authenticator key *'), findsOneWidget);

    await tester.enterText(
        find.widgetWithText(TextField, 'Title *'), 'GitHub 2FA');
    await tester.enterText(
        find.widgetWithText(TextField, 'Authenticator key *'),
        'otpauth://totp/GitHub:ada@example.com?secret=JBSWY3DPEHPK3PXP'
        '&issuer=GitHub');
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

  testWidgets('an authenticator cannot be saved without its key',
      (tester) async {
    await pumpEditor(tester);
    await tester.tap(find.text('Authenticator'));
    await tester.pumpAndSettle();

    await tester.enterText(
        find.widgetWithText(TextField, 'Title *'), 'No key');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('An authenticator needs its key.'), findsOneWidget);
    expect(await fakeVault.listRecords(), isEmpty);
    await unmount(tester);
  });

  testWidgets('a login keeps an optional 2FA key and previews the live code',
      (tester) async {
    await pumpEditor(tester);

    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'GitHub');
    await tester.enterText(
        find.widgetWithText(TextField, 'Username / Email'), 'ada');
    await tester.enterText(
        find.widgetWithText(TextField, 'Password'), 'hunter2');
    await tester.enterText(
        find.widgetWithText(TextField, 'Authenticator (2FA)'),
        'JBSWY3DPEHPK3PXP');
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

  testWidgets('a login saved without a 2FA key has none',
      (tester) async {
    await pumpEditor(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Title *'), 'Plain');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final records = await fakeVault.listRecords();
    final saved = await fakeVault.getRecord(records.single.uuid);
    expect(saved.totpSecret, isNull);
    expect(fakeTotp.parsedInputs, isEmpty);
  });

  testWidgets('a rejected key is reported and nothing is written',
      (tester) async {
    fakeTotp.rejectWith = 'secret contains characters that are not base32';
    await pumpEditor(tester);

    await tester.enterText(
        find.widgetWithText(TextField, 'Title *'), 'Bad key');
    await tester.enterText(
        find.widgetWithText(TextField, 'Authenticator (2FA)'), 'not!base32');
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

  testWidgets('editing a login shows its stored key and keeps it on save',
      (tester) async {
    final uuid = await fakeVault.addRecord(rust.NewRecord(
      title: 'GitHub',
      username: 'ada',
      password: 'hunter2',
      totpSecret: 'JBSWY3DPEHPK3PXP',
      tags: const [],
      recordType: rust.RecordType.login,
      card: null,
      uris: const [],
    ));

    await pumpEditor(tester, uuid: uuid);

    expect(find.text('Edit password'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
              find.widgetWithText(TextField, 'Authenticator (2FA)'))
          .controller!
          .text,
      'JBSWY3DPEHPK3PXP',
    );
    // The stored key renders its live code on open.
    expect(find.text('123 456'), findsOneWidget);

    await tester.enterText(
        find.widgetWithText(TextField, 'Password'), 'rotated');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = await fakeVault.getRecord(uuid);
    expect(saved.totpSecret, 'JBSWY3DPEHPK3PXP');
    expect(saved.password, 'rotated');
    await unmount(tester);
  });
}
