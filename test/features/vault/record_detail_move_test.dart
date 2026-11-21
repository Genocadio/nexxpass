import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

/// The folder label on the detail screen is the door to moving a record:
/// tapping it offers the other folders, and the pick is written back.
void main() {
  late FakeVaultService fakeVault;

  setUp(() async {
    fakeVault = FakeVaultService(hasVault: true);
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

  testWidgets('the folder label shows the folder path', (tester) async {
    final work = await fakeVault.addFolder(name: 'Work');
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        uris: const [],
        folderUuid: work,
      ),
    );

    await pumpDetail(tester, uuid);

    expect(find.text('Work'), findsOneWidget);
  });

  testWidgets('tapping the folder label moves the record', (tester) async {
    final work = await fakeVault.addFolder(name: 'Work');
    final personal = await fakeVault.addFolder(name: 'Personal');
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        uris: const [],
        folderUuid: work,
      ),
    );

    await pumpDetail(tester, uuid);
    expect(find.text('Work'), findsOneWidget);

    await tester.tap(find.text('Work'));
    await tester.pumpAndSettle();
    expect(find.text('Move to folder'), findsOneWidget);

    await tester.tap(find.text('Personal'));
    await tester.pumpAndSettle();

    // The label follows the move, and the record really changed folder.
    expect(find.text('Work'), findsNothing);
    expect(find.text('Personal'), findsOneWidget);
    final saved = await fakeVault.getRecord(uuid);
    expect(saved.folderUuid, personal);
  });

  testWidgets('cancelling the move sheet leaves the record alone', (
    tester,
  ) async {
    final work = await fakeVault.addFolder(name: 'Work');
    await fakeVault.addFolder(name: 'Personal');
    final uuid = await fakeVault.addRecord(
      rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        tags: const [],
        recordType: rust.RecordType.login,
        uris: const [],
        folderUuid: work,
      ),
    );

    await pumpDetail(tester, uuid);
    await tester.tap(find.text('Work'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Work'), findsOneWidget);
    final saved = await fakeVault.getRecord(uuid);
    expect(saved.folderUuid, work);
  });
}
