import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

/// Regression coverage for the data-loss bug the star toggle used to have.
///
/// The screen rebuilt the whole [rust.Record] to flip one tag and handed it to
/// `updateRecord`, which writes *exactly* what it is given. Every field the
/// rebuild forgot was destroyed — and it forgot `login`, `passkey`,
/// `customFields`, `securityQuestions`, `passwordHistory`, `linkedRecords`,
/// `sshKey`, `wifi`, `database`, `apiCredential`, `favorite` and `archived`.
///
/// The two things pinned here are the fix and its guard rail:
///
///  1. the payload survives a star and an unstar, for every record shape the
///     rebuild used to destroy;
///  2. the write really is the narrow `updateRecordTags` — a test that only
///     checked the payload would go green again if someone reintroduced a
///     full-record star that happened to list the fields correctly today.
void main() {
  group('starring must not rewrite the record payload', () {
    late _SpyVaultService fakeVault;

    setUp(() async {
      fakeVault = _SpyVaultService(hasVault: true);
      await fakeVault.unlockVault(
        Uint8List.fromList('testpassword123'.codeUnits),
      );
      VaultService.instance = fakeVault;
    });

    tearDown(() {
      VaultService.instance = RustVaultService();
    });

    Future<void> pumpDetail(WidgetTester tester, String uuid) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: RecordDetailScreen(uuid: uuid)),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Every field of a record *except* the three a star may touch, as one
    /// string. Any dropped field shows up as a diff rather than as a record
    /// that quietly lost its credential.
    String fingerprint(rust.Record r) => <String, Object?>{
      'title': r.title,
      'username': r.username,
      'password': r.password,
      'url': r.url,
      'totpSecret': r.totpSecret,
      'uris': r.uris.map((u) => u.uri).toList(),
      'notes': r.notes,
      'archived': r.archived,
      'createdAt': r.createdAt,
      'recordType': r.recordType,
      'login': r.login,
      'secureNote': r.secureNote,
      'card': r.card,
      'identity': r.identity,
      'sshKey': r.sshKey,
      'wifi': r.wifi,
      'database': r.database,
      'apiCredential': r.apiCredential,
      'passkey': r.passkey,
      'customFields': r.customFields,
      'securityQuestions': r.securityQuestions,
      'passwordHistory': r.passwordHistory,
      'linkedRecords': r.linkedRecords,
      'folderUuid': r.folderUuid,
      'attachments': r.attachments,
      'trashedAt': r.trashedAt,
    }.toString();

    testWidgets(
      'a login holding a passkey, custom fields and history keeps all of it',
      (tester) async {
        final uuid = await fakeVault.addRecord(
          rust.NewRecord(
            title: 'GitHub',
            username: 'ada@example.com',
            password: 'hunter2',
            tags: const ['work'],
            recordType: rust.RecordType.login,
            uris: const [],
            login: rust.LoginData(
              username: 'ada@example.com',
              password: 'hunter2',
              secondPassword: 'second-secret',
              passwordChangedAt: 1700000000,
              totp: null,
              uris: const [],
            ),
            passkey: rust.PasskeyData(
              credentialId: 'Y3JlZGVudGlhbC1pZA',
              rpId: 'github.com',
              rpName: 'GitHub',
              privateKey: 'cHJpdmF0ZS1rZXktaGVyZQ',
              publicKeyCose: 'oQFB',
              signCount: 7,
              discoverable: true,
              transports: const ['internal'],
            ),
            customFields: [
              rust.CustomField(
                name: 'recovery code',
                value: 'RC-1234-5678',
                fieldType: 'secret',
                section: 'Recovery',
                sortOrder: 0,
              ),
            ],
            securityQuestions: [
              rust.SecurityQuestion(
                question: "First pet's name?",
                answer: 'Rex',
              ),
            ],
            passwordHistory: [
              rust.PasswordHistoryEntry(
                password: 'older',
                changedAt: 1700000000,
              ),
            ],
          ),
        );

        final before = await fakeVault.getRecord(uuid);
        final beforeFingerprint = fingerprint(before);

        await pumpDetail(tester, uuid);
        await tester.tap(find.byTooltip('Add to favorites'));
        await tester.pumpAndSettle();

        final starred = await fakeVault.getRecord(uuid);
        expect(
          fingerprint(starred),
          beforeFingerprint,
          reason: 'a star must not change a single field but the tags',
        );
        expect(
          starred.passkey?.privateKey,
          'cHJpdmF0ZS1rZXktaGVyZQ',
          reason: 'this is what the bug used to delete',
        );
        expect(starred.login?.secondPassword, 'second-secret');
        expect(starred.customFields.single.value, 'RC-1234-5678');
        expect(starred.securityQuestions.single.answer, 'Rex');
        expect(starred.passwordHistory.single.password, 'older');
        expect(starred.tags, containsAll(['work', 'fav']));
        expect(find.byTooltip('Remove from favorites'), findsOneWidget);

        // …and unstarring takes only the tag back off.
        await tester.tap(find.byTooltip('Remove from favorites'));
        await tester.pumpAndSettle();

        final unstarred = await fakeVault.getRecord(uuid);
        expect(
          fingerprint(unstarred),
          beforeFingerprint,
          reason: 'an unstar is just as narrow as a star',
        );
        expect(unstarred.tags, ['work']);
        expect(unstarred.passkey, isNotNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('a Wi-Fi record keeps its network name and password', (
      tester,
    ) async {
      final uuid = await fakeVault.addRecord(
        rust.NewRecord(
          title: 'Home Wi-Fi',
          username: '',
          password: '',
          tags: const [],
          recordType: rust.RecordType.wifi,
          uris: const [],
          wifi: rust.WifiData(
            ssid: 'CasaWiFi',
            security: 'wpa3',
            password: 'router-secret',
            hidden: true,
          ),
        ),
      );

      final beforeFingerprint = fingerprint(await fakeVault.getRecord(uuid));

      await pumpDetail(tester, uuid);
      await tester.tap(find.byTooltip('Add to favorites'));
      await tester.pumpAndSettle();

      final starred = await fakeVault.getRecord(uuid);
      expect(fingerprint(starred), beforeFingerprint);
      expect(starred.wifi?.ssid, 'CasaWiFi');
      expect(starred.wifi?.password, 'router-secret');
      expect(starred.wifi?.hidden, isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'the star goes through the narrow tag write, never a full edit',
      (tester) async {
        final uuid = await fakeVault.addRecord(
          rust.NewRecord(
            title: 'SSH key',
            username: '',
            password: '',
            tags: const [],
            recordType: rust.RecordType.sshKey,
            uris: const [],
            sshKey: rust.SshKeyData(
              privateKey: 'LS0tLS1CRUdJTiBQUklWQVRFIEtFWS0tLS0t',
              publicKey: 'ssh-ed25519 AAAA',
              keyType: 'ed25519',
              comment: 'deploy',
            ),
          ),
        );

        fakeVault.calls.clear();
        await pumpDetail(tester, uuid);
        fakeVault.calls.clear();

        await tester.tap(find.byTooltip('Add to favorites'));
        await tester.pumpAndSettle();

        expect(
          fakeVault.calls,
          ['updateRecordTags'],
          reason:
              'a star must not be able to rewrite the payload at all — '
              'no full-record write may happen, not even a correct one',
        );
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('a starred SSH key sorts first in the list without losing '
        'its private key', (tester) async {
      final uuid = await fakeVault.addRecord(
        rust.NewRecord(
          title: 'SSH key',
          username: '',
          password: '',
          tags: const [],
          recordType: rust.RecordType.sshKey,
          uris: const [],
          sshKey: rust.SshKeyData(
            privateKey: 'LS0tLS1CRUdJTiBQUklWQVRFIEtFWS0tLS0t',
            publicKey: 'ssh-ed25519 AAAA',
            keyType: 'ed25519',
            comment: 'deploy',
          ),
        ),
      );

      await pumpDetail(tester, uuid);
      await tester.tap(find.byTooltip('Add to favorites'));
      await tester.pumpAndSettle();

      final stored = await fakeVault.getRecord(uuid);
      expect(stored.sshKey?.privateKey, 'LS0tLS1CRUdJTiBQUklWQVRFIEtFWS0tLS0t');
      expect(
        stored.favorite,
        isTrue,
        reason:
            'the derived flag follows the tag, so the autofill '
            'tie-break that reads `favorite` agrees with the UI',
      );
      expect(fakeVault.storedSummaries.first.uuid, uuid);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

/// The fake, plus a call log: the structural half of the fix is "the star
/// cannot rewrite the payload by construction", which no assertion on stored
/// data alone can prove.
class _SpyVaultService extends FakeVaultService {
  _SpyVaultService({super.hasVault});

  final List<String> calls = [];

  @override
  Future<void> updateRecord(rust.Record record) async {
    calls.add('updateRecord');
    return super.updateRecord(record);
  }

  @override
  Future<void> updateRecordTags(String uuid, List<String> tags) async {
    calls.add('updateRecordTags');
    return super.updateRecordTags(uuid, tags);
  }
}
