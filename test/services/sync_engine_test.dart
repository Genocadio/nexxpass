import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/sync/sync_outbox.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SettingsStore.syncEnabled = false;
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
    await SyncOutbox.instance.clear();
  });

  group('SyncCrypto - Protocol Headers & Signing', () {
    test('Initializes device and identity keys consistently', () async {
      await SyncCrypto.instance.init();
      final devId = SyncCrypto.instance.deviceId;
      final accIdB64 = SyncCrypto.instance.accountIdBase64Url;

      expect(devId, isNotEmpty);
      expect(accIdB64, isNotEmpty);

      final pubKeyB64 = await SyncCrypto.instance.devicePublicKeyBase64Url;
      expect(pubKeyB64, isNotEmpty);

      final idPubKeyB64 = await SyncCrypto.instance.identityPublicKeyBase64Url;
      expect(idPubKeyB64, isNotEmpty);

      final idXPub = await SyncCrypto.instance.identityX25519PublicKeyBase64Url;
      expect(idXPub, isNotEmpty);

      final devXPub = await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      expect(devXPub, isNotEmpty);

      final wrap = SyncCrypto.instance.generateMockWrap();
      expect(wrap.length, 105);
      expect(wrap[0], 0x01);
    });

    test('signHeaders generates valid device NPSSv1 canonical headers', () async {
      final body = utf8.encode(jsonEncode({'test': 'data'}));
      final headers = await SyncCrypto.instance.signHeaders(
        method: 'POST',
        path: '/v1/sync/batch',
        bodyBytes: body,
      );

      expect(headers['x-nexxpass-protocol'], '1');
      expect(headers['x-nexxpass-key'], 'device');
      expect(headers['x-nexxpass-account'], isNotEmpty);
      expect(headers['x-nexxpass-device'], isNotEmpty);
      expect(headers['x-nexxpass-timestamp'], isNotEmpty);
      expect(headers['x-nexxpass-nonce'], isNotEmpty);
      expect(headers['x-nexxpass-signature'], isNotEmpty);
    });

    test('signHeaders with isIdentity signs with identity key and omits device headers', () async {
      final body = utf8.encode(jsonEncode({'test': 'registration'}));
      final headers = await SyncCrypto.instance.signHeaders(
        method: 'POST',
        path: '/v1/accounts',
        bodyBytes: body,
        isIdentity: true,
      );

      expect(headers['x-nexxpass-protocol'], '1');
      expect(headers['x-nexxpass-timestamp'], isNotEmpty);
      expect(headers['x-nexxpass-nonce'], isNotEmpty);
      expect(headers['x-nexxpass-signature'], isNotEmpty);
      expect(headers.containsKey('x-nexxpass-account'), isFalse);
      expect(headers.containsKey('x-nexxpass-key'), isFalse);
      expect(headers.containsKey('x-nexxpass-device'), isFalse);
    });
  });

  group('SyncOutbox - Offline Mutation Queue', () {
    test('Enqueues mutations and preserves them offline', () async {
      expect(SyncOutbox.instance.pendingCount, 0);

      await SyncOutbox.instance.enqueue(
        op: 'put',
        itemId: 'item-uuid-1',
        baseVersion: 0,
        blob: 'sample-ciphertext-blob',
      );

      expect(SyncOutbox.instance.pendingCount, 1);
      final pending = await SyncOutbox.instance.getPending();
      expect(pending.first.itemId, 'item-uuid-1');
      expect(pending.first.op, 'put');
      expect(pending.first.blob, 'sample-ciphertext-blob');

      // Acknowledge commits and removes from queue
      await SyncOutbox.instance.acknowledge([pending.first.operationId]);
      expect(SyncOutbox.instance.pendingCount, 0);
    });
  });

  group('SyncEngine - Background Sync Loop', () {
    test('Idle when sync is disabled (default local-only)', () async {
      SettingsStore.syncEnabled = false;
      await SyncEngine.instance.triggerSync();
      expect(SyncEngine.instance.currentState, SyncState.idle);
    });

    test('Queuing mutation records locally without blocking', () async {
      SettingsStore.syncEnabled = true;

      await SyncEngine.instance.recordMutation(
        op: 'put',
        itemId: 'record-abc',
        baseVersion: 1,
        blob: 'blob-data',
      );

      expect(SyncOutbox.instance.pendingCount, 1);
    });
  });
}
