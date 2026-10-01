import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/core/rust/frb_generated.dart';
import 'package:nexxpass/services/vault_service.dart';

import '_shared.dart';

/// Seeds the on-device vault with the credentials used to verify Android
/// Autofill by hand (see `docs/autofill-review.md` §5):
///
/// | Record                       | Username  | Password       | Purpose                                     |
/// |------------------------------|-----------|----------------|---------------------------------------------|
/// | `com.example.logintesta`     | appuser-a | AppPass-A-123  | native app match by captured package         |
/// | `com.example.logintestb`     | appuser-b | AppPass-B-456  | sibling app must NOT see A's credential      |
/// | `saucedemo.com`              | webuser   | WebPass-789    | web match (login_b spoofs this web domain)   |
/// | `GitHub` (github.com/login)  | ghuser    | GhPass-321     | browser/domain match                         |
///
/// Master password: `MasterPass12345`.
///
/// Run with:
/// `flutter test integration_test/autofill_seed_test.dart -d <device-id>`
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Seed vault for on-device autofill verification', (tester) async {
    await RustLib.init();
    await deleteVaultAtAppDocuments();

    final service = VaultService.instance;
    // A fresh buffer per call: the service zeroes the password it is handed.
    Uint8List masterBytes() => Uint8List.fromList(utf8.encode('MasterPass12345'));
    await service.registerDbPath();
    await service.createVault(masterBytes());
    await service.unlockVault(masterBytes());

    final records = <rust.NewRecord>[
      rust.NewRecord(
        title: 'com.example.logintesta',
        username: 'appuser-a',
        password: 'AppPass-A-123',
        url: null,
        notes: 'Captured from com.example.logintesta',
        tags: ['autofill'],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],),
      rust.NewRecord(
        title: 'com.example.logintestb',
        username: 'appuser-b',
        password: 'AppPass-B-456',
        url: null,
        notes: 'Captured from com.example.logintestb',
        tags: ['autofill'],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],),
      rust.NewRecord(
        title: 'saucedemo.com',
        username: 'webuser',
        password: 'WebPass-789',
        url: 'https://saucedemo.com/login',
        notes: null,
        tags: ['autofill'],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],),
      rust.NewRecord(
        title: 'GitHub',
        username: 'ghuser',
        password: 'GhPass-321',
        url: 'https://github.com/login',
        notes: null,
        tags: ['autofill'],
          recordType: rust.RecordType.login,
          card: null,
          uris: const <rust.RecordUri>[],),
    ];
    for (final record in records) {
      await service.addRecord(record);
    }

    final listed = await service.listRecords();
    expect(listed.length, records.length);
  });
}
