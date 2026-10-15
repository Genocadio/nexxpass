import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/providers/vault_provider.dart';

/// Field-completeness coverage for the full-record rebuild helpers.
///
/// `withFolder`, `withoutPasskey` and `withTags` each re-list every field of
/// the generated [rust.Record], which has no `copyWith`. That is the same
/// shape of code the star toggle used to get wrong — it rebuilt a record to
/// flip one tag and dropped fourteen fields doing it — so the one thing these
/// helpers must never do is drop a field. Each test below asserts the round
/// trip against a record where *every* field is set to something distinctive.
///
/// If [rust.Record] gains a field, add it to [fullyPopulatedRecord] and to
/// the three helpers together: the assertion here is only as complete as the
/// fixture, which is why the fixture spells out all 29 fields by name rather
/// than relying on defaults.
void main() {
  /// Every field set, none of them shared, so a helper that forgot one shows
  /// up as a null where a distinctive value should be.
  rust.Record fullyPopulatedRecord() => rust.Record(
        uuid: 'uuid-1',
        title: 'GitHub',
        username: 'ada@example.com',
        password: 'hunter2',
        url: 'https://github.com',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        uris: const [
          rust.RecordUri(
              uri: 'https://github.com', matchMode: 'domain', pattern: ''),
        ],
        notes: 'store the recovery code offline',
        tags: const ['work', 'fav'],
        favorite: true,
        archived: false,
        createdAt: 1,
        updatedAt: 2,
        recordType: rust.RecordType.login,
        login: rust.LoginData(
          username: 'ada@example.com',
          password: 'hunter2',
          totp: 'JBSWY3DPEHPK3PXP',
          uris: const [
            rust.RecordUri(
                uri: 'https://github.com', matchMode: 'domain', pattern: ''),
          ],
          secondPassword: 'second-secret',
          passwordChangedAt: 1700000000,
        ),
        secureNote: null,
        card: null,
        identity: null,
        sshKey: null,
        wifi: null,
        database: null,
        apiCredential: null,
        passkey: rust.PasskeyData(
          credentialId: 'Y3JlZGVudGlhbC1pZA',
          rpId: 'github.com',
          rpName: 'GitHub',
          userId: 'dXNlci1oYW5kbGU',
          userName: 'ada@example.com',
          userDisplayName: 'Ada',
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
            sortOrder: 3,
          ),
        ],
        securityQuestions: [
          rust.SecurityQuestion(question: "First pet's name?", answer: 'Rex'),
        ],
        passwordHistory: [
          rust.PasswordHistoryEntry(password: 'older', changedAt: 1700000001),
        ],
        linkedRecords: const [
          rust.LinkedRecordRef(recordUuid: 'uuid-2', relation: 'note'),
        ],
        folderUuid: 'folder-1',
        attachments: const [
          rust.AttachmentInfo(
            aid: 1,
            filename: 'recovery-codes.txt',
            mime: 'text/plain',
            size: 12,
            createdAt: 1700000002,
          ),
        ],
        trashedAt: 1700000003,
      );

  /// The fixture rendered as a map of every field, so an assertion can walk
  /// it instead of restating 29 field names a second time.
  Map<String, Object?> fields(rust.Record r) => <String, Object?>{
        'uuid': r.uuid,
        'title': r.title,
        'username': r.username,
        'password': r.password,
        'url': r.url,
        'totpSecret': r.totpSecret,
        'uris': r.uris,
        'notes': r.notes,
        'tags': r.tags,
        'favorite': r.favorite,
        'archived': r.archived,
        'createdAt': r.createdAt,
        'updatedAt': r.updatedAt,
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
      };

  test('the fixture really does populate every field the helpers must carry', () {
    final populated = fields(fullyPopulatedRecord());
    expect(
      populated.entries.where((e) => e.value == null).map((e) => e.key),
      ['secureNote', 'card', 'identity', 'sshKey', 'wifi', 'database',
          'apiCredential'],
      reason: 'the only fields left null are the typed payloads a record '
          'cannot hold more than one of; if this list grows, the fixture (and '
          'the helpers) have a field to learn about',
    );
  });

  test('withTags keeps every field but the tag list and its derived flag', () {
    final source = fullyPopulatedRecord();
    final copy = withTags(source, const ['work']);

    final expected = fields(source)
      ..['tags'] = const ['work']
      ..['favorite'] = false;
    expect(fields(copy), expected,
        reason: 'the two keys a tag write is allowed to touch are listed '
            'here; anything else differing means a field was dropped');

    // …and adding the reserved tag turns the derived flag back on.
    expect(withTags(source, const ['work', 'fav']).favorite, isTrue);
  });

  test('withFolder keeps every field but the folder', () {
    final source = fullyPopulatedRecord();
    final copy = withFolder(source, 'folder-2');

    final expected = fields(source)..['folderUuid'] = 'folder-2';
    expect(fields(copy), expected);
  });

  test('withoutPasskey keeps every field but the credential', () {
    final source = fullyPopulatedRecord();
    final copy = withoutPasskey(source);

    final expected = fields(source)..['passkey'] = null;
    expect(fields(copy), expected);
  });

  test('the helpers agree with each other on the fields they share', () {
    final source = fullyPopulatedRecord();

    // Applying both a folder move and a star must commute: neither helper may
    // be quietly dropping what the other changed.
    final moved = withFolder(source, 'folder-2');
    final starred = withTags(moved, const ['work', 'fav']);

    expect(fields(starred), {
      ...fields(source),
      'folderUuid': 'folder-2',
      'favorite': true,
    });
    expect(
      fields(withTags(withFolder(source, 'folder-2'), const ['work', 'fav'])),
      fields(withFolder(withTags(source, const ['work', 'fav']), 'folder-2')),
    );
  });
}
