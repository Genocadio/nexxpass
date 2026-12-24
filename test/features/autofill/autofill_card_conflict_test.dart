import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;
  late FakeAutofillPlatformService fakePlatform;

  const number = '4111111111111111';
  const oldCode = '111';
  const capturedCode = '999';

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
      Uint8List.fromList('testpassword123'.codeUnits),
    );
    // Every record lives in a folder; the vault's only one receives saves.
    await fakeVault.addFolder(name: 'Personal');
    // A saved card for the same site. A card has no username, so this record
    // can only be recognised by its number.
    await fakeVault.addRecord(
      rust.NewRecord(
        title: 'shop.example.com',
        username: '',
        password: '',
        url: 'https://shop.example.com',
        tags: const ['autofill'],
        recordType: rust.RecordType.card,
        card: const rust.CardData(
          cardholderName: 'ADA LOVELACE',
          number: number,
          expMonth: 3,
          expYear: 2029,
          code: oldCode,
          brand: 'Visa',
        ),
        uris: const [
          rust.RecordUri(
            uri: 'https://shop.example.com',
            matchMode: 'domain',
            pattern: '',
          ),
        ],
      ),
    );
    VaultService.instance = fakeVault;

    fakePlatform = FakeAutofillPlatformService();
    // The same card captured again in the browser, with a rotated code.
    fakePlatform.pendingSaves.add(
      jsonEncode({
        'title': 'shop.example.com',
        'username': '',
        'password': '',
        'url': 'https://shop.example.com',
        'package': 'com.android.chrome',
        'card': true,
        'cardNumber': number,
        'cardholderName': 'ADA LOVELACE',
        'expMonth': '3',
        'expYear': '2029',
        'cardCode': capturedCode,
      }),
    );
    AutofillPlatformService.instance = fakePlatform;
  });

  tearDown(() {
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  Future<rust.Record?> onlyRecord() async {
    final records = await fakeVault.listRecords();
    expect(records.length, 1, reason: 'a re-capture must not add a copy');
    return fakeVault.getRecord(records.first.uuid);
  }

  testWidgets('re-capturing the same card asks instead of duplicating it', (
    tester,
  ) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Update saved card?'), findsOneWidget);
    expect(find.textContaining('A card'), findsOneWidget);
    // A card has no username, so the dialog must not quote an empty one.
    expect(find.textContaining('()'), findsNothing);

    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();

    final record = await onlyRecord();
    expect(record!.card!.code, capturedCode);
    expect(record.card!.number, number);
    // The existing URI survives the update.
    expect(record.uris, hasLength(1));
  });

  testWidgets('Save as new keeps both card records', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: VaultHomeScreen())),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, 'New'));
    await tester.pumpAndSettle();

    final records = await fakeVault.listRecords();
    expect(records.length, 2);
    expect(records.every((r) => r.recordType == 'card'), isTrue);
  });
}
