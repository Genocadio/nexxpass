import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/core/rust/frb_generated.dart';
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '_shared.dart';
import 'folder_flow_test.dart' show createVaultFromScratch, pumpUntilFound;

/// Starring against the *real* Rust core, not the fake.
///
/// The bug this covers: the detail screen rebuilt the whole record to flip one
/// tag and handed it to `update_record`, which writes exactly what it is
/// given. Star a login and its passkey — private key included — was destroyed;
/// star a Wi-Fi, SSH, database or API record and the write was rejected
/// outright, so it could not be starred at all.
///
/// The fake-based unit tests pin the screen's behaviour; this pins the whole
/// chain the bug actually lived in: screen → `updateRecordTags` → Rust
/// plaintext load/replace/validate → envelope rewrite → manifest → read back.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'Starring a passkey, a Wi-Fi record and a linked login keeps every payload',
      (WidgetTester tester) async {
    await RustLib.init();
    await deleteVaultAtAppDocuments();

    await createVaultFromScratch(tester);
    await pumpUntilFound(tester, find.textContaining('Personal'));

    final vault = VaultService.instance;

    // ── A login holding the things the old rebuild used to delete ─────────
    final passkeyUuid = await vault.addRecord(rust.NewRecord(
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
        totp: null,
        uris: const [],
      ),
      passkey: rust.PasskeyData(
        credentialId: 'Y3JlZGVudGlhbC1pZA',
        rpId: 'github.com',
        rpName: 'GitHub',
        userId: 'dXNlci1oYW5kbGU',
        userName: 'ada@example.com',
        privateKey: 'cHJpdmF0ZS1rZXktaGVyZQ',
        publicKeyCose: 'oQFB',
        signCount: 7,
        discoverable: true,
        transports: const ['internal'],
      ),
      customFields: const [
        rust.CustomField(
          name: 'recovery code',
          value: 'RC-1234-5678',
          fieldType: 'secret',
          section: 'Recovery',
          sortOrder: 0,
        ),
      ],
      securityQuestions: const [
        rust.SecurityQuestion(question: "First pet's name?", answer: 'Rex'),
      ],
      passwordHistory: const [
        rust.PasswordHistoryEntry(password: 'older', changedAt: 1700000000),
      ],
    ));

    // ── A Wi-Fi record, which the old rebuild could not star at all ───────
    final wifiUuid = await vault.addRecord(rust.NewRecord(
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
    ));

    // ── A login whose record is linked to another one ────────────────────
    final linkedUuid = await vault.addRecord(rust.NewRecord(
      title: 'Portal',
      username: 'deploy@example.com',
      password: 'hunter3',
      tags: const [],
      recordType: rust.RecordType.login,
      uris: const [],
      linkedRecords: [
        rust.LinkedRecordRef(
          recordUuid: passkeyUuid,
          relation: 'note',
        ),
      ],
    ));

    Future<void> star(String uuid) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: RecordDetailScreen(uuid: uuid)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Add to favorites'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    }

    Future<void> unstar(String uuid) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: RecordDetailScreen(uuid: uuid)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove from favorites'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    }

    // ── Star the passkey login ───────────────────────────────────────────
    await star(passkeyUuid);

    var record = await vault.getRecord(passkeyUuid);
    expect(record.tags, containsAll(['work', 'fav']));
    expect(record.passkey, isNotNull,
        reason: 'the WebAuthn private key must survive a star');
    expect(record.passkey!.privateKey, 'cHJpdmF0ZS1rZXktaGVyZQ');
    expect(record.passkey!.credentialId, 'Y3JlZGVudGlhbC1pZA');
    expect(record.passkey!.signCount, 7);
    expect(record.login?.secondPassword, 'second-secret');
    expect(record.customFields.single.value, 'RC-1234-5678');
    expect(record.securityQuestions.single.answer, 'Rex');
    expect(record.passwordHistory.single.password, 'older');
    expect(record.favorite, isTrue,
        reason: 'the derived flag reaches the list the autofill sort reads');

    // ── Star the Wi-Fi record ────────────────────────────────────────────
    await star(wifiUuid);

    record = await vault.getRecord(wifiUuid);
    expect(record.wifi, isNotNull, reason: 'a Wi-Fi record can be starred');
    expect(record.wifi!.ssid, 'CasaWiFi');
    expect(record.wifi!.password, 'router-secret');
    expect(record.wifi!.hidden, isTrue);

    // ── Star the linked login ────────────────────────────────────────────
    await star(linkedUuid);

    record = await vault.getRecord(linkedUuid);
    expect(record.linkedRecords.single.recordUuid, passkeyUuid,
        reason: 'the link is carried over verbatim');
    expect(record.linkedRecords.single.relation, 'note');

    // ── The stars are what the list projection says they are ─────────────
    final summaries = await vault.listRecords();
    final starredUuids = summaries
        .where((s) => s.favorite)
        .map((s) => s.uuid)
        .toSet();
    expect(starredUuids, {passkeyUuid, wifiUuid, linkedUuid});

    // ── Unstar: just as narrow ───────────────────────────────────────────
    await unstar(wifiUuid);

    record = await vault.getRecord(wifiUuid);
    expect(record.tags, isEmpty);
    expect(record.favorite, isFalse);
    expect(record.wifi!.ssid, 'CasaWiFi',
        reason: 'un-starring takes the tag back off and nothing else');

    final afterUnstar = await vault.getRecord(passkeyUuid);
    expect(afterUnstar.tags, contains('fav'));
    expect(afterUnstar.passkey, isNotNull);
  });
}
