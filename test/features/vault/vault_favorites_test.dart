import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/providers/vault_provider.dart';
import 'package:nexxpass/features/vault/screens/record_detail_screen.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  group('favorites ordering (filteredRecordsProvider)', () {
    List<rust.RecordListItem> items() => [
          rust.RecordListItem(
            uuid: '1',
            title: 'GitHub (personal)',
            username: 'personal@example.com',
            updatedAt: 0,
            recordType: 'login',
            hasTotp: false,
attachmentCount: 0,
            tags: const [],
            url: 'https://github.com',
            notes: null,
          ),
          rust.RecordListItem(
            uuid: '2',
            title: 'GitHub (work)',
            username: 'work@example.com',
            updatedAt: 1,
            recordType: 'login',
            hasTotp: false,
attachmentCount: 0,
            tags: const ['work', 'fav'],
            url: 'https://github.com',
            notes: null,
          ),
          rust.RecordListItem(
            uuid: '3',
            title: 'Bank',
            username: '',
            updatedAt: 2,
            recordType: 'login',
            hasTotp: false,
attachmentCount: 0,
            tags: const [],
            url: null,
            notes: null,
          ),
        ];

    ProviderContainer makeContainer() {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(recordsProvider.notifier).state = items();
      return container;
    }

    test('starred entries come first, the rest keep their order', () {
      final container = makeContainer();

      expect(
        container.read(filteredRecordsProvider).map((r) => r.uuid),
        ['2', '1', '3'],
        reason: 'the star lifts its row without shuffling the others',
      );
    });

    test('a star never surfaces a record the query did not match', () {
      final container = makeContainer();

      container.read(searchQueryProvider.notifier).state = 'bank';
      expect(
        container.read(filteredRecordsProvider).map((r) => r.uuid),
        ['3'],
        reason: 'the favorite must not survive a query it fails',
      );
    });

    test('the reserved star tag is not searchable', () {
      final container = makeContainer();

      container.read(searchQueryProvider.notifier).state = 'fav';
      expect(
        container.read(filteredRecordsProvider),
        isEmpty,
        reason: 'searching "fav" must not dump every starred row',
      );

      // The user's own tags still search normally, even on a starred row.
      container.read(searchQueryProvider.notifier).state = 'work';
      expect(
        container.read(filteredRecordsProvider).map((r) => r.uuid),
        ['2'],
      );
    });

    test('the type filter and the star compose', () {
      final container = makeContainer();

      container.read(recordTypeFilterProvider.notifier).state = 'card';
      expect(container.read(filteredRecordsProvider), isEmpty);

      container.read(recordTypeFilterProvider.notifier).state = null;
      expect(
        container.read(filteredRecordsProvider).first.uuid,
        '2',
        reason: 'with the filter cleared the star still leads',
      );
    });
  });

  group('star toggle (record detail screen)', () {
    late FakeVaultService fakeVault;

    setUp(() async {
      fakeVault = FakeVaultService(hasVault: true);
      await fakeVault.unlockVault(
          Uint8List.fromList('testpassword123'.codeUnits));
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

    testWidgets('starring writes the reserved tag; unstarring removes it',
        (tester) async {
      final uuid = await fakeVault.addRecord(rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        tags: const ['work'],
        recordType: rust.RecordType.login,
        uris: const [],
      ));

      await pumpDetail(tester, uuid);
      expect(find.byTooltip('Add to favorites'), findsOneWidget);

      await tester.tap(find.byTooltip('Add to favorites'));
      await tester.pumpAndSettle();

      var stored = await fakeVault.getRecord(uuid);
      expect(stored.tags, containsAll(['work', 'fav']),
          reason: 'the star is additive — existing tags survive');
      expect(find.byTooltip('Remove from favorites'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove from favorites'));
      await tester.pumpAndSettle();

      stored = await fakeVault.getRecord(uuid);
      expect(stored.tags, ['work']);
      expect(find.byTooltip('Add to favorites'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the star tag never renders as a chip on the detail screen',
        (tester) async {
      final uuid = await fakeVault.addRecord(rust.NewRecord(
        title: 'GitHub',
        username: 'ada',
        password: 'hunter2',
        tags: const ['work', 'fav'],
        recordType: rust.RecordType.login,
        uris: const [],
      ));

      await pumpDetail(tester, uuid);

      expect(find.byTooltip('Remove from favorites'), findsOneWidget);
      expect(find.text('fav'), findsNothing,
          reason: 'the star has its own indicator, not a stray chip');
      expect(find.text('work'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
