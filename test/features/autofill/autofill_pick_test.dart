import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_bridge.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/usage_service.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService vault;
  late FakeTotpService totp;

  Future<String> addLogin({
    String? totpSecret,
    List<rust.RecordUri> uris = const <rust.RecordUri>[],
  }) => vault.addRecord(
    rust.NewRecord(
      title: 'Mail',
      username: 'me',
      password: 'pw',
      url: 'https://mail.example.com',
      totpSecret: totpSecret,
      tags: const [],
      recordType: rust.RecordType.login,
      card: null,
      uris: uris,
    ),
  );

  rust.RecordUri u(String uri) =>
      rust.RecordUri(uri: uri, matchMode: 'exact', pattern: '');

  const pinA =
      'android://BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc=@com.bank.app';
  const pinB =
      'android://CQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQk=@com.bank.app';

  setUp(() async {
    SharedPreferences.setMockInitialValues({'clipboard_timeout': 45});
    await SettingsStore.initPrefsOnly();
    vault = FakeVaultService(hasVault: true);
    VaultService.instance = vault;
    totp = FakeTotpService(codes: ['123456'], fixedRemaining: 20);
    TotpService.instance = totp;
    UsageService.instance = UsageService.forTest();
    await vault.unlockVault(Uint8List.fromList(utf8.encode('testpassword123')));
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    TotpService.instance = const RustTotpService();
    UsageService.instance = UsageService.forTest();
  });

  group('autofillSchemeAllows', () {
    test('an https login is never offered on an http page', () {
      expect(autofillSchemeAllows('http', 'https://bank.example'), isFalse);
      expect(
        autofillSchemeAllows('HTTP', ' HTTPS://bank.example/login'),
        isFalse,
      );
    });

    test('everything else is allowed', () {
      expect(autofillSchemeAllows('https', 'https://bank.example'), isTrue);
      expect(autofillSchemeAllows('http', 'http://router.example'), isTrue);
      expect(autofillSchemeAllows('http', 'bank.example'), isTrue);
      expect(autofillSchemeAllows('http', null), isTrue);
      expect(
        autofillSchemeAllows('', 'https://bank.example'),
        isTrue,
        reason: 'scheme unknown (API < 28): no change',
      );
    });
  });

  group('autofillPinAppUris', () {
    test('a bare package entry becomes the pin, in place', () {
      final out = autofillPinAppUris([
        u('https://bank.example'),
        u('androidapp://com.bank.app'),
        u('x://y'),
      ], pinA)!;
      expect(out.map((e) => e.uri), ['https://bank.example', pinA, 'x://y']);
    });

    test('a record with no app entry gets the pin added', () {
      expect(
        autofillPinAppUris([
          u('https://bank.example'),
        ], pinA)!.map((e) => e.uri),
        ['https://bank.example', pinA],
      );
      expect(autofillPinAppUris(const [], pinA)!.map((e) => e.uri), [pinA]);
    });

    test(
      'an already pinned record is left alone, unless adding on purpose',
      () {
        expect(autofillPinAppUris([u(pinA)], pinA), isNull);
        expect(autofillPinAppUris([u(pinA)], pinB), isNull);
        expect(
          autofillPinAppUris(
            [u(pinA)],
            pinB,
            addAlongside: true,
          )!.map((e) => e.uri),
          [pinA, pinB],
        );
        expect(autofillPinAppUris([u(pinA)], pinA, addAlongside: true), isNull);
      },
    );

    test('another package, or a malformed pin, changes nothing', () {
      expect(
        autofillPinAppUris([
          u('androidapp://com.other'),
        ], pinA)!.map((e) => e.uri),
        ['androidapp://com.other', pinA],
      );
      expect(
        autofillPinAppUris([u('androidapp://com.bank.app')], 'com.bank.app'),
        isNull,
      );
      expect(autofillPinAppUris(const [], 'android://@com.bank.app'), isNull);
      expect(
        autofillPinAppUris(const [], 'android://a,b@com.bank.app'),
        isNull,
      );
    });
  });

  group('pickedRecord', () {
    test('a login picked in an app is pinned to it', () async {
      final id = await addLogin(uris: [u('androidapp://com.bank.app')]);
      await pickedRecordForTest({
        'uuid': id,
        'domain': '',
        'kind': 'login',
        'appPin': pinA,
      });
      expect((await vault.getRecord(id)).uris.map((e) => e.uri), [pinA]);
    });

    test('a pick on a website, or of a card, pins nothing', () async {
      final id = await addLogin(uris: [u('androidapp://com.bank.app')]);
      await pickedRecordForTest({
        'uuid': id,
        'domain': 'bank.example',
        'kind': 'login',
        'appPin': pinA,
      });
      await pickedRecordForTest({
        'uuid': id,
        'domain': '',
        'kind': 'card',
        'appPin': pinA,
      });
      expect((await vault.getRecord(id)).uris.map((e) => e.uri), [
        'androidapp://com.bank.app',
      ]);
    });

    test('"use in this app" adds a second build alongside', () async {
      final id = await addLogin(uris: [u(pinA)]);
      await pickedRecordForTest({
        'uuid': id,
        'domain': '',
        'kind': 'login',
        'appPin': pinB,
      });
      expect((await vault.getRecord(id)).uris.map((e) => e.uri), [pinA]);
      await pickedRecordForTest({
        'uuid': id,
        'domain': '',
        'kind': 'login',
        'appPin': pinB,
        'appPinAdd': true,
      });
      expect((await vault.getRecord(id)).uris.map((e) => e.uri), [pinA, pinB]);
    });

    test(
      'notes the use with its site, and copies nothing without a 2FA key',
      () async {
        final id = await addLogin();
        final reply = await pickedRecordForTest({
          'uuid': id,
          'domain': 'mail.example.com',
          'kind': 'login',
        });
        expect(reply, isEmpty);
        expect(vault.usageCalls, [(id, 'mail.example.com')]);
      },
    );

    test('returns the current 2FA code and the clipboard timeout', () async {
      final id = await addLogin(totpSecret: 'JBSWY3DPEHPK3PXP');
      final reply = await pickedRecordForTest({
        'uuid': id,
        'domain': 'mail.example.com',
        'kind': 'login',
      });
      expect(reply['totp'], '123456');
      expect(reply['clearAfterMs'], 45000);
      expect(reply.containsKey('password'), isFalse);
    });

    test('the code is not copied when switched off, or for a card', () async {
      final id = await addLogin(totpSecret: 'JBSWY3DPEHPK3PXP');
      SettingsStore.autofillCopyTotp = false;
      addTearDown(() => SettingsStore.autofillCopyTotp = true);
      expect(
        await pickedRecordForTest({'uuid': id, 'domain': '', 'kind': 'login'}),
        isEmpty,
      );
      SettingsStore.autofillCopyTotp = true;
      expect(
        await pickedRecordForTest({'uuid': id, 'domain': '', 'kind': 'card'}),
        isEmpty,
      );
      expect(vault.usageCalls.map((c) => c.$2), [null, null]);
    });

    test('locked: nothing is noted or returned', () async {
      final id = await addLogin(totpSecret: 'JBSWY3DPEHPK3PXP');
      await vault.lockVault();
      expect(
        await pickedRecordForTest({
          'uuid': id,
          'domain': 'x.com',
          'kind': 'login',
        }),
        isEmpty,
      );
      expect(vault.usageCalls, isEmpty);
    });

    test('a missing uuid is ignored', () async {
      expect(await pickedRecordForTest({'kind': 'login'}), isEmpty);
      expect(await pickedRecordForTest(null), isEmpty);
      expect(vault.usageCalls, isEmpty);
    });
  });
}
