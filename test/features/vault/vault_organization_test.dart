import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/vault/screens/trash_screen.dart';
import 'package:nexxpass/features/vault/screens/vault_home_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
    await fakeVault.unlockVault(
        Uint8List.fromList('testpassword123'.codeUnits));
    VaultService.instance = fakeVault;
    AutofillPlatformService.instance = FakeAutofillPlatformService();
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    AutofillPlatformService.instance = const ChannelAutofillPlatformService();
  });

  Future<String> addLogin(String title) => fakeVault.addRecord(rust.NewRecord(
        title: title,
        username: '$title@example.com',
        password: 'pw',
        tags: const [],
        recordType: rust.RecordType.login,
        uris: const [],
      ));

  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: VaultHomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('folder chips scope the list to one folder', (tester) async {
    final work = await fakeVault.addFolder(name: 'Work');
    final aws = await fakeVault.addFolder(name: 'AWS', parentUuid: work);
    await addLogin('Console');
    await addLogin('Personal mail');

    // File "Console" under Work / AWS.
    final console = (await fakeVault.listRecords())
        .firstWhere((r) => r.title == 'Console');
    await fakeVault.updateRecord(rust.Record(
      uuid: console.uuid,
      title: console.title,
      username: console.username,
      password: '',
      tags: const [],
      createdAt: console.updatedAt,
      updatedAt: console.updatedAt,
      recordType: rust.RecordType.login,
      uris: const [],
      attachments: const [],
      folderUuid: aws,
    ));

    await pumpHome(tester);
    expect(find.text('Console'), findsOneWidget);
    expect(find.text('Personal mail'), findsOneWidget);

    // Enter "Work": only its subfolders are shown, not the folder's records.
    await tester.tap(find.text('Work'));
    await tester.pumpAndSettle();
    expect(find.text('AWS'), findsOneWidget);
    expect(find.text('Console'), findsNothing);

    // Enter "AWS": its record appears, the other folder's does not.
    await tester.tap(find.text('AWS'));
    await tester.pumpAndSettle();
    expect(find.text('Console'), findsOneWidget);
    expect(find.text('Personal mail'), findsNothing);

    // "All" clears the scoping.
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Console'), findsOneWidget);
    expect(find.text('Personal mail'), findsOneWidget);
  });

  testWidgets('a card expiry within 30 days raises the vault alert',
      (tester) async {
    // Expired last month: always inside the window.
    final now = DateTime.now();
    final lastMonth = DateTime(now.year, now.month - 1);
    await fakeVault.addRecord(rust.NewRecord(
      title: 'Old Visa',
      username: '',
      password: '',
      tags: const [],
      recordType: rust.RecordType.card,
      card: rust.CardData(
        cardholderName: 'ADA',
        number: '4111111111111111',
        expMonth: lastMonth.month,
        expYear: lastMonth.year,
        code: '123',
        brand: 'Visa',
      ),
      uris: const [],
    ));

    await pumpHome(tester);

    expect(find.textContaining('card or document reminder'), findsOneWidget);
    expect(find.textContaining('already expired'), findsWidgets);
  });

  testWidgets('trashed records are listed and can be restored or purged',
      (tester) async {
    final keep = await addLogin('Keep me');
    final gone = await addLogin('Delete me');
    await fakeVault.trashRecord(gone);

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: TrashScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Only the trashed record is listed.
    expect(find.text('Delete me'), findsOneWidget);
    expect(find.text('Keep me'), findsNothing);
    expect(find.textContaining('Deleted today'), findsOneWidget);

    // Restore brings it back to the live list.
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();
    expect(find.text('Delete me'), findsNothing);
    expect(
      (await fakeVault.listRecords()).map((r) => r.title),
      contains('Delete me'),
    );

    // Trash again and delete forever. Pump a blank widget first: re-pumping
    // the same screen type would keep its State and its now-empty list.
    await fakeVault.trashRecord(gone);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: TrashScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.delete_forever_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete forever'));
    await tester.pumpAndSettle();

    expect(find.text('Delete me'), findsNothing);
    expect(
      (await fakeVault.listRecords()).map((r) => r.title),
      isNot(contains('Delete me')),
    );
    expect(
      (await fakeVault.listTrashedRecords()).map((r) => r.title),
      isNot(contains('Delete me')),
    );
    // The untouched record is still there.
    expect(
      (await fakeVault.listRecords()).map((r) => r.title),
      contains('Keep me'),
    );
    expect(keep, isNotEmpty);
  });
}
