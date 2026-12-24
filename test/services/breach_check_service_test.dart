import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/services/breach_check_service.dart';

rust.RecordListItem _listItem(String uuid, String title, String username) {
  return rust.RecordListItem(
    uuid: uuid,
    title: title,
    username: username,
    updatedAt: 1700000000,
    recordType: 'login',
    primaryUri: 'https://example.com',
    attachmentCount: 0,
  );
}

rust.Record _fullRecord(String uuid, String title, String password) {
  return rust.Record(
    uuid: uuid,
    title: title,
    username: 'user@example.com',
    password: password,
    url: 'https://example.com',
    uris: const [],
    createdAt: 1700000000,
    updatedAt: 1700000000,
    recordType: rust.RecordType.login,
  );
}

void main() {
  group('BreachCheckService (k-Anonymity)', () {
    test('computes uppercase SHA-1 matching HIBP vector', () {
      expect(
        BreachCheckService.sha1Hex('password'),
        equals('5BAA61E4C9B93F3F0682250B6CF8331B7EE68FD8'),
      );
    });

    test('parseRangeResponse ignores padded zero-count entries', () {
      const body = '''
1E4C9B93F3F0682250B6CF8331B7EE68FD8:3861493
00000000000000000000000000000000000:0
ABCDEF1234567890ABCDEF1234567890ABC:42
''';
      final parsed = BreachCheckService.parseRangeResponse(body);
      expect(parsed['1E4C9B93F3F0682250B6CF8331B7EE68FD8'], equals(3861493));
      expect(parsed['ABCDEF1234567890ABCDEF1234567890ABC'], equals(42));
      expect(
        parsed.containsKey('00000000000000000000000000000000000'),
        isFalse,
      );
    });

    test('sends only 5-char SHA-1 prefix, deduplicates passwords, and caches lookups', () async {
      final requestedPrefixes = <String>[];
      final leakedHash = BreachCheckService.sha1Hex('password');
      final leakedPrefix = leakedHash.substring(0, 5);
      final leakedSuffix = leakedHash.substring(5);

      final service = BreachCheckService(
        persistCache: false,
        rangeFetcher: (prefix) async {
          expect(prefix.length, equals(5));
          requestedPrefixes.add(prefix);
          if (prefix == leakedPrefix) {
            return '$leakedSuffix:9545824\nFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF:0\n';
          }
          return 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:10\n';
        },
      );

      final items = [
        _listItem('u1', 'GitHub', 'alice@example.com'),
        _listItem('u2', 'GitLab', 'alice@example.com'), // same leaked password
        _listItem('u3', 'Bank', 'alice@example.com'), // unique clean password
      ];

      final passwords = {
        'u1': 'password',
        'u2': 'password',
        'u3': 'Ultra-Unique-Clean-Pass-98234!@#',
      };

      final progressEvents = <(int, int)>[];
      final result = await service.scanRecords(
        items,
        recordLoader: (uuid) async =>
            _fullRecord(uuid, uuid, passwords[uuid] ?? ''),
        onProgress: (done, total) => progressEvents.add((done, total)),
      );

      expect(result.checkedLogins, equals(3));
      expect(result.uniquePasswords, equals(2));
      expect(result.failedPrefixes, equals(0));
      expect(result.breached.length, equals(2));
      expect(result.breached.map((b) => b.uuid), containsAll(['u1', 'u2']));
      expect(result.breached.first.breachCount, equals(9545824));
      expect(requestedPrefixes.length, equals(2));
      expect(progressEvents.last, equals((2, 2)));

      // Second scan should hit prefix cache with 0 additional fetches.
      final second = await service.scanRecords(
        items,
        recordLoader: (uuid) async =>
            _fullRecord(uuid, uuid, passwords[uuid] ?? ''),
      );
      expect(second.breached.length, equals(2));
      expect(requestedPrefixes.length, equals(2));
    });

    test('handles partial network failures gracefully without losing other results', () async {
      final leakedHash = BreachCheckService.sha1Hex('password');
      final leakedPrefix = leakedHash.substring(0, 5);
      final leakedSuffix = leakedHash.substring(5);

      final service = BreachCheckService(
        persistCache: false,
        rangeFetcher: (prefix) async {
          if (prefix == leakedPrefix) {
            return '$leakedSuffix:120\n';
          }
          throw Exception('Simulated offline error');
        },
      );

      final items = [
        _listItem('u1', 'LeakedSite', 'a@b.com'),
        _listItem('u2', 'OtherSite', 'a@b.com'),
      ];
      final passwords = {
        'u1': 'password',
        'u2': 'Different-Password-For-Offline-Test-123!',
      };

      final result = await service.scanRecords(
        items,
        recordLoader: (uuid) async =>
            _fullRecord(uuid, uuid, passwords[uuid] ?? ''),
      );

      expect(result.hadNetworkErrors, isTrue);
      expect(result.failedPrefixes, equals(1));
      expect(result.breached.length, equals(1));
      expect(result.breached.single.uuid, equals('u1'));
    });

    test('incremental background scan only fetches newly added or changed passwords', () async {
      final fetched = <String>[];
      final leakedHash = BreachCheckService.sha1Hex('password');
      final leakedPrefix = leakedHash.substring(0, 5);
      final leakedSuffix = leakedHash.substring(5);

      final service = BreachCheckService(
        persistCache: false,
        rangeFetcher: (prefix) async {
          fetched.add(prefix);
          if (prefix == leakedPrefix) {
            return '$leakedSuffix:500\n';
          }
          return '00000000000000000000000000000000000:0\n';
        },
      );

      final passwords = {'u1': 'password', 'u2': 'Clean-Pass-Alpha-1234!'};
      final items = [
        _listItem('u1', 'Site1', 'a@b.com'),
        _listItem('u2', 'Site2', 'a@b.com'),
      ];

      final first = await service.scanRecords(
        items,
        background: true,
        recordLoader: (uuid) async =>
            _fullRecord(uuid, uuid, passwords[uuid] ?? ''),
      );
      expect(first.networkPrefixesFetched, equals(2));
      expect(first.breached.length, equals(1));

      // Add 1 new password: incremental scan should make ONLY 1 new network fetch.
      passwords['u3'] = 'Brand-New-Password-9999!';
      items.add(_listItem('u3', 'Site3', 'a@b.com'));
      final second = await service.scanRecords(
        items,
        background: true,
        recordLoader: (uuid) async =>
            _fullRecord(uuid, uuid, passwords[uuid] ?? ''),
      );
      expect(second.networkPrefixesFetched, equals(1));
      expect(second.breached.length, equals(1));
      expect(fetched.length, equals(3));
    });
  });
}
