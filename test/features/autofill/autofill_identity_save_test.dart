import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_bridge.dart';
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// Saving a captured identity form.
///
/// The shape under test is Android's `captureArgs` for an identity SaveInfo:
/// `identity: true` plus flat `identity*` keys, and no username or password.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService fakeVault;
  late FakeAutofillPlatformService fakePlatform;

  Future<Map> sendSave(Map<String, Object?> args) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final response = await messenger.handlePlatformMessage(
      kAutofillBridgeChannel.name,
      kAutofillBridgeChannel.codec.encodeMethodCall(
        MethodCall('saveCredential', args),
      ),
      (ByteData? data) {},
    );
    return kAutofillBridgeChannel.codec.decodeEnvelope(response!) as Map;
  }

  setUp(() {
    fakeVault = FakeVaultService(hasVault: true);
    VaultService.instance = fakeVault;
    fakePlatform = FakeAutofillPlatformService();
    AutofillPlatformService.instance = fakePlatform;
    registerAutofillBridgeHandler();
  });

  tearDown(() {
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  Future<void> unlock() async {
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    // Every record lives in a folder; the vault's only one receives saves.
    await fakeVault.addFolder(name: 'Personal');
  }

  /// A capture as Android sends it: flat `identity*` keys, no username or
  /// password.
  Map<String, Object?> capture({
    String title = 'Shop',
    String? url = 'https://shop.example.com',
    String? package = 'com.shop.app',
    String email = 'sam@example.com',
    String fullName = 'Sam Rivera',
    String phone = '555-0100',
    String street = '12 Elm St',
    String locality = 'Springfield',
    String region = 'IL',
    String postalCode = '62704',
    String country = 'US',
    Map<String, Object?> extra = const {},
  }) => {
    'title': title,
    'url': url ?? '',
    'package': package ?? '',
    'identity': true,
    'identityFullName': fullName,
    'identityEmail': email,
    'identityStreetAddress': street,
    'identityLocality': locality,
    'identityRegion': region,
    'identityPostalCode': postalCode,
    'identityCountry': country,
    'identityPhone': phone,
    ...extra,
  };

  group('identity save', () {
    test('creates an identity record, not a login with no password', () async {
      await unlock();

      final decoded = await sendSave(capture());
      expect(decoded['success'], isTrue);
      expect(decoded['updated'], isFalse);

      final records = await fakeVault.listRecords();
      expect(records, hasLength(1));
      // The distinguishing assertion: without this, a capture writes a login
      // record whose password is empty, which is unrecoverable garbage.
      expect(records.first.recordType, 'identity');

      final saved = await fakeVault.getRecord(records.first.uuid);
      expect(saved.identity, isNotNull);
      expect(saved.identity!.fullName, 'Sam Rivera');
      expect(saved.identity!.email, 'sam@example.com');
      expect(saved.identity!.streetAddress, '12 Elm St');
      expect(saved.identity!.locality, 'Springfield');
      expect(saved.identity!.region, 'IL');
      expect(saved.identity!.postalCode, '62704');
      expect(saved.identity!.country, 'US');
      expect(saved.identity!.phone, '555-0100');
      // An identity has no login secret, so none is invented.
      expect(saved.password, isEmpty);
    });

    test('the list shows the email as the subtitle', () async {
      await unlock();
      await sendSave(capture());

      // Bitwarden shows the email under an identity's name; an empty subtitle
      // makes the record indistinguishable in the list.
      final records = await fakeVault.listRecords();
      expect(records.first.username, 'sam@example.com');
    });

    test('falls back to the name when the capture has no email', () async {
      await unlock();
      await sendSave(capture(email: '', fullName: 'Sam Rivera'));

      final records = await fakeVault.listRecords();
      expect(records.first.username, 'Sam Rivera');
      final saved = await fakeVault.getRecord(records.first.uuid);
      expect(saved.identity!.fullName, 'Sam Rivera');
    });

    test('keeps the package as a first-class URI', () async {
      await unlock();
      await sendSave(capture());

      final records = await fakeVault.listRecords();
      final saved = await fakeVault.getRecord(records.first.uuid);
      expect(
        saved.uris.map((u) => u.uri),
        containsAll(['https://shop.example.com', 'androidapp://com.shop.app']),
      );
    });

    test('rejects a capture with nothing in it', () async {
      await unlock();

      // A name and a postcode alone are as likely to be a newsletter signup as
      // a person, and an all-blank capture means the form was misread.
      final decoded = await sendSave(
        capture(
          email: '',
          fullName: '',
          phone: '',
          street: '',
          locality: '',
          region: '',
          postalCode: '62704',
          country: '',
        ),
      );
      expect(decoded['success'], isFalse);
      expect(decoded['error'], contains('identity'));
      expect(await fakeVault.listRecords(), isEmpty);
    });

    test('rejects when the vault is locked', () async {
      final decoded = await sendSave(capture());
      expect(decoded['success'], isFalse);
      expect(decoded['error'], contains('locked'));
    });

    test(
      'a second capture of the same person is confirmed, not duplicated',
      () async {
        await unlock();
        await sendSave(capture());
        expect(await fakeVault.listRecords(), hasLength(1));

        // Same person, same site, one field changed. Must not stack up records.
        final conflict = await sendSave(capture(phone: '555-0199'));
        expect(conflict['success'], isFalse);
        expect(conflict['needsConfirmation'], isTrue);
        expect((conflict['existing'] as Map)['recordType'], 'identity');
        expect(await fakeVault.listRecords(), hasLength(1));
      },
    );

    test('a different person on the same site is a separate record', () async {
      await unlock();
      await sendSave(capture());

      final other = await sendSave(
        capture(email: 'alex@example.com', fullName: 'Alex Chen'),
      );
      expect(other['success'], isTrue);
      expect(other['needsConfirmation'], isNull);
      expect(await fakeVault.listRecords(), hasLength(2));
    });

    test('update merges per field instead of replacing the record', () async {
      await unlock();
      await sendSave(capture());

      // Android reports only the fields the form actually had, so a billing
      // form that never asked for the email or the street reports neither.
      // Overwriting with that subset would erase them.
      final updated = await sendSave({
        ...capture(
          extra: {
            'identityEmail': '',
            'identityStreetAddress': '',
            'identityPostalCode': '62705',
          },
        ),
        'action': 'update',
      });
      expect(updated['success'], isTrue);
      expect(updated['updated'], isTrue);

      final records = await fakeVault.listRecords();
      expect(records, hasLength(1));
      final saved = await fakeVault.getRecord(records.first.uuid);
      expect(
        saved.identity!.email,
        'sam@example.com',
        reason: 'a field the form did not ask for must survive',
      );
      expect(saved.identity!.streetAddress, '12 Elm St');
      // The field the form did ask for is updated.
      expect(saved.identity!.postalCode, '62705');
    });

    test(
      'a capture with no identifier at all is not merged into a record',
      () async {
        await unlock();
        await sendSave(capture());

        // No name, no email, no SSN: there is nothing to say this is the same
        // person, so claiming a record would overwrite a stranger's details.
        final result = await sendSave(
          capture(email: '', fullName: '', phone: '555-0199'),
        );
        expect(result['success'], isTrue);
        expect(result['updated'], isFalse);
        expect(await fakeVault.listRecords(), hasLength(2));
      },
    );

    test('"save as new" keeps both records', () async {
      await unlock();
      await sendSave(capture());

      final created = await sendSave({...capture(), 'action': 'new'});
      expect(created['success'], isTrue);
      expect(await fakeVault.listRecords(), hasLength(2));
    });

    test('the conflict echo rebuilds the same identity on retry', () async {
      await unlock();
      await sendSave(capture(phone: '555-0100'));

      final conflict = await sendSave(capture(phone: '555-0199'));
      final echoed = Map<String, dynamic>.from(conflict['capture'] as Map);

      // The retry path re-sends only the echoed capture, so a dropped
      // identity key here turns an update into a rejected empty capture.
      final resolved = await resolveAutofillSave(echoed, action: 'update');
      expect(resolved['success'], isTrue);

      final records = await fakeVault.listRecords();
      expect(records, hasLength(1));
      final saved = await fakeVault.getRecord(records.first.uuid);
      expect(saved.identity!.phone, '555-0199');
      expect(saved.identity!.fullName, 'Sam Rivera');
      expect(saved.recordType, rust.RecordType.identity);
    });

    test(
      'a pending capture taken while locked drains into an identity',
      () async {
        await unlock();
        fakePlatform.pendingSaves.add(
          '{"title":"Shop","url":"https://shop.example.com",'
          '"package":"com.shop.app","identity":true,'
          '"identityFullName":"Sam Rivera","identityEmail":"sam@example.com",'
          '"identityStreetAddress":"12 Elm St","identityPhone":"555-0100"}',
        );

        final pending = await processPendingAutofillSaves();
        expect(pending.savedCount, 1);
        expect(pending.conflicts, isEmpty);

        final records = await fakeVault.listRecords();
        expect(records.first.recordType, 'identity');
        final saved = await fakeVault.getRecord(records.first.uuid);
        expect(saved.identity!.email, 'sam@example.com');
      },
    );

    test('a login capture is unaffected by identity handling', () async {
      await unlock();

      final decoded = await sendSave({
        'title': 'GitHub',
        'username': 'octocat',
        'password': 'github-password-456',
        'url': 'https://github.com',
        'package': 'com.github.android',
      });
      expect(decoded['success'], isTrue);

      final records = await fakeVault.listRecords();
      expect(records.first.recordType, 'login');
      expect(records.first.username, 'octocat');
      final saved = await fakeVault.getRecord(records.first.uuid);
      expect(saved.identity, isNull);
    });
  });
}
