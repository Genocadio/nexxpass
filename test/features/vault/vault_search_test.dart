import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/vault/providers/vault_provider.dart';

void main() {
  List<rust.RecordListItem> items() => [
        rust.RecordListItem(
          uuid: '1',
          title: 'GitHub',
          username: 'octocat',
          updatedAt: 0,
          recordType: 'login',
          hasTotp: false,
          attachmentCount: 0,
          tags: const ['work'],
          url: null,
          notes: null,
        ),
        rust.RecordListItem(
          uuid: '2',
          title: 'Bank',
          username: '',
          updatedAt: 0,
          recordType: 'login',
          hasTotp: false,
          attachmentCount: 0,
          tags: const ['finance'],
          // The site and the notes are part of the projection now: a search
          // for either has to find this record.
          url: 'https://vault.example.com',
          notes: 'recovery codes are stored offline',
        ),
      ];

  ProviderContainer makeContainer() {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(recordsProvider.notifier).state = items();
    return container;
  }

  test('search covers title, username, site, notes and tags', () {
    final container = makeContainer();

    // (query, the record it must find, the field it exercises).
    const queries = <(String, String, String)>[
      ('github', '1', 'title'),
      ('octocat', '1', 'username'),
      ('vault.example.com', '2', 'site'),
      ('offline', '2', 'notes'),
      ('finance', '2', 'tag'),
    ];
    for (final (query, uuid, what) in queries) {
      container.read(searchQueryProvider.notifier).state = query;
      expect(container.read(filteredRecordsProvider).map((r) => r.uuid),
          contains(uuid),
          reason: 'a query on the $what must match');
    }

    container.read(searchQueryProvider.notifier).state = 'nothing-matches';
    expect(container.read(filteredRecordsProvider), isEmpty);
  });

  test('search combines with the type filter (AND, not OR)', () {
    final container = makeContainer();

    container.read(searchQueryProvider.notifier).state = 'github';
    container.read(recordTypeFilterProvider.notifier).state = 'card';
    expect(container.read(filteredRecordsProvider), isEmpty,
        reason: 'a login must not appear under the Cards filter');

    container.read(recordTypeFilterProvider.notifier).state = 'login';
    expect(container.read(filteredRecordsProvider).map((r) => r.uuid),
        contains('1'));
  });
}
