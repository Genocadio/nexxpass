import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/services/sync/sync_client.dart';

void main() {
  test(
    'getSyncServerMetadata parses authoritative account seeding metadata',
    () async {
      String? requestedMethod;
      String? requestedPath;
      final client = SyncClient(
        requestSender:
            ({
              required String method,
              required String path,
              Map<String, dynamic>? bodyJson,
              bool isIdentity = false,
              int maxResponseBytes = 10 * 1024 * 1024,
            }) async {
              requestedMethod = method;
              requestedPath = path;
              return {
                'high_watermark': 17,
                'checkpoint': {'last_seen_seq': 12},
                'has_synced_items': false,
                'device': {'is_account_creator': true},
                'protocol_version': 2,
                'capabilities': ['sync.checkpoint_digest.v1'],
              };
            },
      );

      final metadata = await client.getSyncServerMetadata();

      expect(requestedMethod, 'GET');
      expect(requestedPath, '/v1/accounts/me');
      expect(metadata, isNotNull);
      expect(metadata!.highWatermark, 17);
      expect(metadata.deviceCheckpoint, 12);
      expect(metadata.hasSyncedItems, isFalse);
      expect(metadata.isAccountCreator, isTrue);
      expect(metadata.protocolVersion, 2);
      expect(metadata.supports('sync.checkpoint_digest.v1'), isTrue);
    },
  );

  test(
    'getSyncServerMetadata treats legacy servers as v1 with no capabilities',
    () async {
      final client = SyncClient(
        requestSender:
            ({
              required String method,
              required String path,
              Map<String, dynamic>? bodyJson,
              bool isIdentity = false,
              int maxResponseBytes = 10 * 1024 * 1024,
            }) async {
              return {
                'high_watermark': 0,
                'checkpoint': {'last_seen_seq': 0},
                'has_synced_items': false,
                'device': {'is_account_creator': true},
              };
            },
      );

      final metadata = await client.getSyncServerMetadata();

      expect(metadata, isNotNull);
      expect(metadata!.protocolVersion, 1);
      expect(metadata.capabilities, isEmpty);
      expect(metadata.supports('sync.checkpoint_digest.v1'), isFalse);
    },
  );

  test('getSyncServerMetadata returns null for incomplete metadata', () async {
    final client = SyncClient(
      requestSender:
          ({
            required String method,
            required String path,
            Map<String, dynamic>? bodyJson,
            bool isIdentity = false,
            int maxResponseBytes = 10 * 1024 * 1024,
          }) async {
            return {
              'high_watermark': '17',
              'checkpoint': {'last_seen_seq': 12},
              'has_synced_items': false,
              'device': {'is_account_creator': true},
            };
          },
    );

    expect(await client.getSyncServerMetadata(), isNull);
  });
}
