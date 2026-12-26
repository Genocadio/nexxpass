import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/services/sync/sync_duplicate_cleanup.dart';

Map<String, dynamic> record(
  String title, {
  String uuid = 'u',
  int createdAt = 1,
  int updatedAt = 2,
  String password = 'secret',
  List<Object?> attachments = const [],
}) {
  return <String, dynamic>{
    'uuid': uuid,
    'title': title,
    'created_at': createdAt,
    'updated_at': updatedAt,
    'login': <String, dynamic>{'username': 'user', 'password': password},
    'attachments': attachments,
  };
}

void main() {
  group('Duplicate cleanup planner', () {
    test('removes only conflict copies that are exact duplicates', () {
      final original = record(
        'GitHub',
        uuid: 'original',
        attachments: <Object>[
          <String, dynamic>{'aid': 7, 'sync_id': 'stable'},
        ],
      );
      final firstCopy = record(
        'GitHub (Conflicted Copy)',
        uuid: 'copy-1',
        createdAt: 999,
        updatedAt: 999,
      );
      final secondCopy = record(
        'GitHub (Conflicted Copy)',
        uuid: 'copy-2',
        createdAt: 1000,
        updatedAt: 1000,
      );
      final realConflict = record(
        'GitHub (Conflicted Copy)',
        uuid: 'real-copy',
        password: 'different',
      );

      final plan = planDuplicateCleanup(<String, Map<String, dynamic>>{
        'original': original,
        'copy-1': firstCopy,
        'copy-2': secondCopy,
        'real-copy': realConflict,
      });

      expect(plan.deleteUuids, containsAll(<String>['copy-1', 'copy-2']));
      expect(plan.deleteUuids, isNot(contains('original')));
      expect(plan.deleteUuids, isNot(contains('real-copy')));
      expect(
        plan.conflictCopiesByOriginalUuid['original'],
        containsAll(<String>['copy-1', 'copy-2']),
      );
      expect(plan.scanned, 4);
    });

    test(
      'normalizes timestamps, uuids, attachment ids and repeated suffixes',
      () {
        final a = record('Mail', uuid: 'a', createdAt: 1, updatedAt: 2);
        final b = record(
          'Mail (Conflicted Copy) (Conflicted Copy)',
          uuid: 'b',
          createdAt: 99999,
          updatedAt: 99999,
        );

        expect(
          jsonEncode(canonicalDuplicatePayload(a)),
          jsonEncode(canonicalDuplicatePayload(b)),
        );
      },
    );

    test('reports exact duplicates without a conflict marker but never deletes them', () {
      final plan = planDuplicateCleanup(<String, Map<String, dynamic>>{
        'first': record('Netflix', uuid: 'first'),
        'second': record(
          'Netflix',
          uuid: 'second',
          createdAt: 99,
          updatedAt: 99,
        ),
      });

      expect(plan.deleteUuids, isEmpty);
      expect(plan.nonConflictDuplicateGroups, 1);
    });

    test('keeps one copy when no non-conflict original survives', () {
      final plan = planDuplicateCleanup(<String, Map<String, dynamic>>{
        'a': record('Orphan (Conflicted Copy)', uuid: 'a'),
        'b': record('Orphan (Conflicted Copy)', uuid: 'b', createdAt: 100),
      });

      expect(plan.deleteUuids, hasLength(1));
      expect(plan.dismissOriginalUuids, isEmpty);
    });

    test('prefers synced original or copy when choosing keeper', () {
      final plan = planDuplicateCleanup(
        <String, Map<String, dynamic>>{
          'unsynced-copy': record(
            'Orphan (Conflicted Copy)',
            uuid: 'unsynced-copy',
          ),
          'synced-copy': record(
            'Orphan (Conflicted Copy)',
            uuid: 'synced-copy',
            createdAt: 100,
          ),
        },
        syncedUuids: const <String>{'synced-copy'},
      );

      expect(plan.deleteUuids, <String>['unsynced-copy']);
    });
  });
}
