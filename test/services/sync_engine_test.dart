import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/errors/vault_errors.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/core/rust/errors.dart' as rust_errors;
import 'package:nexxpass/services/sync/sync_client.dart';
import 'package:nexxpass/services/sync/sync_conflict_service.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/sync/sync_protocol_error.dart';
import 'package:nexxpass/services/sync/sync_outbox.dart';
import 'package:nexxpass/services/sync/sync_version_store.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../helpers/sync_client_fake.dart';
import '../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SettingsStore.syncSecretsReadOverride = () async => null;
    SettingsStore.syncSecretsWriteOverride = (_) async {};
    SettingsStore.syncEnabled = false;
    SettingsStore.syncServerUrl = 'https://pass.nexxserve.dev';
    await SyncOutbox.instance.clear();
  });

  tearDown(() {
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
  });

  test('sync import reports the safe Rust crypto error detail', () {
    expect(
      syncImportFailureMessage(
        const rust_errors.NexxError_CryptoError('Decryption failed'),
      ),
      'Import failed: Decryption failed',
    );
  });

  group('SyncCrypto - Protocol Headers & Signing', () {
    test('conflict comparison ignores local attachment row ids but tracks sync ids', () {
      final local = <String, dynamic>{
        'uuid': 'record-id',
        'title': 'Shared title',
        'login': {'username': 'user', 'password': 'secret', 'totp': null},
        'card': {'number': '4111'},
        'identity': {'full_name': 'Ada'},
        'ssh_key': {'private_key': 'private'},
        'wifi': {'password': 'wifi-secret'},
        'database': {'password': 'db-secret'},
        'api_credential': {'token': 'api-secret'},
        'passkey': {'credential_id': 'credential'},
        'custom_fields': [
          {'name': 'custom', 'value': 'local'},
        ],
        'attachments': [
          {
            'aid': 1,
            'sync_id': 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'filename': 'shared.pdf',
          },
        ],
      };
      final remote = <String, dynamic>{
        ...local,
        'attachments': [
          {
            'aid': 99,
            'sync_id': 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'filename': 'shared.pdf',
          },
        ],
      };

      expect(syncConflictPayloadsDiffer(jsonEncode(local), remote), isFalse);
      expect(
        syncConflictPayloadsDiffer(jsonEncode(local), {
          ...remote,
          'attachments': [
            {
              'aid': 99,
              'sync_id': 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
              'filename': 'shared.pdf',
            },
          ],
        }),
        isTrue,
        reason: 'different stable attachment IDs must be treated as a conflict',
      );

      for (final field in [
        'title',
        'notes',
        'url',
        'login',
        'uris',
        'secure_note',
        'tags',
        'favorite',
        'archived',
        'card',
        'identity',
        'ssh_key',
        'wifi',
        'database',
        'api_credential',
        'passkey',
        'custom_fields',
      ]) {
        final changed = Map<String, dynamic>.from(remote);
        changed[field] = {'changed': true};
        expect(
          syncConflictPayloadsDiffer(jsonEncode(local), changed),
          isTrue,
          reason: '$field changes must be detected',
        );
      }
    });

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

    test(
      'signHeaders generates valid device NPSSv1 canonical headers',
      () async {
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
      },
    );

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
      expect(headers.containsKey('x-nexxpass-key'), isFalse);
      expect(headers.containsKey('x-nexxpass-account'), isFalse);
      expect(headers.containsKey('x-nexxpass-device'), isFalse);
    });

    test('delete proofs bind the account, item, and version', () async {
      await SyncCrypto.instance.init();
      const itemId = 'c4b0d7b4-9c27-4ed8-9d8b-22499e436a20';
      final proof = await SyncCrypto.instance.signDeleteProof(
        itemId: itemId,
        baseVersion: 4,
      );

      expect(
        await SyncCrypto.instance.verifyDeleteProof(
          itemId: itemId,
          version: 5,
          proof: proof,
        ),
        isTrue,
      );
      expect(
        await SyncCrypto.instance.verifyDeleteProof(
          itemId: itemId,
          version: 6,
          proof: proof,
        ),
        isFalse,
      );
      expect(
        await SyncCrypto.instance.verifyDeleteProof(
          itemId: '4a0b27a9-2467-4e27-8ea4-1cbf518bcd32',
          version: 5,
          proof: proof,
        ),
        isFalse,
      );
      expect(
        await SyncCrypto.instance.verifyDeleteProof(
          itemId: itemId,
          version: 5,
          proof: '%not-base64%',
        ),
        isFalse,
      );
    });
  });

  group('SyncClient - Request sizing', () {
    test('chunks by encoded bytes while preserving operation order', () {
      final operations = List.generate(
        24,
        (index) => {
          'op': 'put',
          'operation_id': 'operation-$index',
          'item_id': 'item-$index',
          'base_version': index,
          'key_version': 1,
          'blob': 'x' * 50000,
        },
      );

      final chunks = SyncClient.chunkBatchOperations(operations);

      expect(chunks.length, greaterThan(1));
      expect(chunks.expand((chunk) => chunk), operations);
      for (final chunk in chunks) {
        expect(
          utf8.encode(jsonEncode({'operations': chunk})).length,
          lessThanOrEqualTo(SyncClient.maxBatchRequestBytes),
        );
      }
    });

    test('rejects a single operation larger than the request limit', () {
      expect(
        () => SyncClient.chunkBatchOperations([
          {'blob': 'x' * (SyncClient.maxBatchRequestBytes + 1)},
        ]),
        throwsArgumentError,
      );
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

    test('Enqueues a batch and preserves each item', () async {
      await SyncOutbox.instance.enqueueBatch([
        SyncMutation(
          op: 'put',
          operationId: 'batch-op-1',
          itemId: 'batch-item-1',
          baseVersion: 0,
          keyVersion: 1,
          blob: 'batch-blob-1',
        ),
        SyncMutation(
          op: 'delete',
          operationId: 'batch-op-2',
          itemId: 'batch-item-2',
          baseVersion: 3,
        ),
      ]);

      final pending = await SyncOutbox.instance.getPending();
      expect(pending, hasLength(2));
      expect(
        pending.map((item) => item.itemId),
        containsAll(['batch-item-1', 'batch-item-2']),
      );
    });
  });

  group('SyncEngine - Background Sync Loop', () {
    test('Idle when sync is disabled (default local-only)', () async {
      SettingsStore.syncEnabled = false;
      await SyncEngine.instance.triggerSync();
      expect(SyncEngine.instance.currentState, SyncState.idle);
    });

    test('Pull page size stays within the Rust import batch limit', () async {
      final previousIdentityKey = SettingsStore.syncIdentityPrivateKey;
      final previousRegistered = SettingsStore.syncRegisteredOnServer;
      final previousSeeded = SettingsStore.syncInitialSeeded;
      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncIdentityPrivateKey = SyncCrypto.base64UrlNoPad(
        List<int>.filled(32, 7),
      );
      final client = _PullPageSizeCaptureSyncClient();

      try {
        await SyncEngine.forTesting(client).triggerSync();
      } finally {
        SettingsStore.syncIdentityPrivateKey = previousIdentityKey;
        SettingsStore.syncRegisteredOnServer = previousRegistered;
        SettingsStore.syncInitialSeeded = previousSeeded;
      }

      expect(client.requestedPageSize, lessThanOrEqualTo(250));
    });

    test(
      'defers record pushes while locked without reporting success',
      () async {
        expect(VaultService.instance.isUnlocked(), isFalse);
        SettingsStore.syncEnabled = true;
        SettingsStore.syncRegisteredOnServer = true;
        SettingsStore.syncInitialSeeded = true;
        SettingsStore.syncLastSyncedAt = 123;
        final client = FakeSyncClient();
        final engine = SyncEngine.forTesting(client);

        await SyncOutbox.instance.enqueue(
          op: 'put',
          itemId: 'record-locked',
          baseVersion: 0,
          blob: 'encrypted-record',
        );
        await engine.triggerSync();

        expect(client.pushedMutations, isEmpty);
        expect(SyncOutbox.instance.pendingCount, 1);
        expect(engine.currentState, SyncState.idle);
        expect(SettingsStore.syncLastSyncedAt, 123);
      },
    );

    test('an explicit delete is recorded by Rust and picked up', () async {
      // The version bookkeeping (base = last server version, then +1) is
      // Rust's: tests/sync_local_tests.rs.
      const itemId = 'c6ea9a34-770d-4c62-9c33-9ffb5041f0a3';
      SettingsStore.syncEnabled = true;
      final calls = <(String, bool)>[];
      final engine = SyncEngine.forTesting(FakeSyncClient());
      engine.localRecorderOverride = (id, {required bool deleted}) async {
        calls.add((id, deleted));
        await SyncOutbox.instance.enqueue(
          op: 'delete',
          itemId: id,
          baseVersion: 17,
        );
        return true;
      };
      addTearDown(() => engine.localRecorderOverride = null);

      await engine.enqueueLocalMutation(uuid: itemId, isDeleted: true);

      expect(calls, [(itemId, true)]);
      final pending = await SyncOutbox.instance.getPending();
      expect(pending.single.op, 'delete');
      expect(pending.single.baseVersion, 17);
    });

    test('rejects a pre-delete live version replayed by sync', () async {
      const itemId = 'c6ea9a34-770d-4c62-9c33-9ffb5041f0a4';
      await SyncVersionStore.instance.setVersion(itemId, 18);
      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncWatermarkSeq = 0;
      final client = _StaleLiveRecordSyncClient(itemId);

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(engine.currentState, SyncState.error);
      expect(client.ackCalls, 0);
      expect(SyncVersionStore.instance.getVersion(itemId), 18);
    });

    test('an item under a newer key asks for re-pairing, once', () async {
      final previousIdentityKey = SettingsStore.syncIdentityPrivateKey;
      addTearDown(
        () => SettingsStore.syncIdentityPrivateKey = previousIdentityKey,
      );
      SettingsStore.syncIdentityPrivateKey = SyncCrypto.base64UrlNoPad(
        List<int>.filled(32, 7),
      );
      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncWatermarkSeq = 0;
      final client = _RotatedKeySyncClient();

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(engine.currentState, SyncState.error);
      expect(engine.lastErrorNotifier.value, SyncKeyRotatedError.userMessage);
      expect(client.ackCalls, 0, reason: 'nothing under the new key is acked');
      expect(client.accountMeCalls, 1, reason: 'it tried to follow first');

      // Later polls do not hammer the server; they keep saying why.
      await engine.triggerSync();
      expect(client.pullCalls, 1);
      expect(engine.lastErrorNotifier.value, SyncKeyRotatedError.userMessage);

      // Turning sync off (or re-pairing) clears it.
      SettingsStore.syncEnabled = false;
      await engine.triggerSync();
      SettingsStore.syncEnabled = true;
      await engine.triggerSync();
      expect(client.pullCalls, 2);
    });

    test('continues and acknowledges empty full-snapshot pages', () async {
      final client = _EmptyFirstPageSyncClient();
      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncWatermarkSeq = 0;

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.pullCalls, 2);
      expect(client.ackCalls, 2);
      expect(SettingsStore.syncWatermarkSeq, 5);
      expect(engine.currentState, SyncState.idle);
    });

    test(
      'does not acknowledge or advance past an unverified tombstone',
      () async {
        final client = _UnverifiedTombstoneSyncClient();
        SettingsStore.syncEnabled = true;
        SettingsStore.syncRegisteredOnServer = true;
        SettingsStore.syncInitialSeeded = true;
        SettingsStore.syncWatermarkSeq = 0;

        final engine = SyncEngine.forTesting(client);
        await engine.triggerSync();

        expect(client.ackCalls, 0);
        expect(SettingsStore.syncWatermarkSeq, 0);
        expect(engine.currentState, SyncState.error);
      },
    );

    test(
      'retries a transient ACK failure and advances the watermark',
      () async {
        final client = _TransientAckFailureSyncClient();
        SettingsStore.syncEnabled = true;
        SettingsStore.syncRegisteredOnServer = true;
        SettingsStore.syncInitialSeeded = true;
        SettingsStore.syncWatermarkSeq = 0;

        final engine = SyncEngine.forTesting(client);
        await engine.triggerSync();

        expect(client.ackCalls, 2);
        expect(SettingsStore.syncWatermarkSeq, 4);
        expect(engine.currentState, SyncState.idle);
      },
    );

    test('does not advance the watermark when every ACK fails', () async {
      final client = _AckFailureSyncClient();
      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncWatermarkSeq = 0;

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.ackCalls, 3);
      expect(SettingsStore.syncWatermarkSeq, 0);
      expect(engine.currentState, SyncState.error);
      expect(engine.lastErrorNotifier.value, contains('Server error'));
    });

    test(
      'recovers from a generic invalid_signature by re-enrolling the device',
      () async {
        List<int>? persistedEnvelope;
        SettingsStore.syncSecretsReadOverride = () async => persistedEnvelope;
        SettingsStore.syncSecretsWriteOverride = (bytes) async {
          persistedEnvelope = List<int>.from(bytes);
        };
        await SyncCrypto.instance.init();
        final previousDeviceId = SettingsStore.syncDeviceId;

        SettingsStore.syncEnabled = true;
        SettingsStore.syncRegisteredOnServer = true;
        SettingsStore.syncInitialSeeded = true;
        SettingsStore.syncWatermarkSeq = 12;

        final client = _InvalidSignatureOnceSyncClient();
        final engine = SyncEngine.forTesting(client);
        await engine.triggerSync();

        expect(client.registerDeviceCalls, 1);
        expect(client.pullCheckpoints, [12, 0]);
        expect(SettingsStore.syncDeviceId, isNot(previousDeviceId));
        expect(SettingsStore.syncWatermarkSeq, 0);
        expect(engine.currentState, SyncState.idle);
        SyncCrypto.instance.clearMemoryCaches();
      },
    );

    test('reconciles a stale watermark from the server checkpoint', () async {
      const deviceId = 'device-checkpoint-test';
      SettingsStore.syncDeviceId = deviceId;
      final client = _CheckpointMismatchSyncClient(deviceId: deviceId);
      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncWatermarkSeq = 10;

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.checkpoints, [10, 7]);
      expect(client.ackCalls, 1);
      expect(SettingsStore.syncWatermarkSeq, 9);
      expect(engine.currentState, SyncState.idle);
    });

    test('applies an already-deleted tombstone idempotently and refreshes the dashboard', () async {
      const itemId = 'e6f0a61c-3f4b-4b0d-9c0e-7c8d2b6e4a11';
      await SyncCrypto.instance.init();
      final proof = await SyncCrypto.instance.signDeleteProof(
        itemId: itemId,
        baseVersion: 1,
      );
      final client = _VerifiedTombstoneSyncClient(itemId: itemId, proof: proof);
      final previousVault = VaultService.instance;
      VaultService.instance = _AlreadyDeletedVaultService();
      addTearDown(() => VaultService.instance = previousVault);

      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncWatermarkSeq = 0;

      final engine = SyncEngine.forTesting(client);
      final initialRevision = engine.syncRevisionNotifier.value;
      await engine.triggerSync();

      expect(client.ackCalls, 1);
      expect(SettingsStore.syncWatermarkSeq, 2);
      expect(SyncVersionStore.instance.getVersion(itemId), 2);
      expect(engine.syncRevisionNotifier.value, initialRevision + 1);
      expect(engine.currentState, SyncState.idle);
    });

    test('revoked device session (403 device_revoked / 401 invalid_signature) disables sync, wipes session keys, and prevents auto-reenrollment', () async {
      List<int>? persistedEnvelope;
      SettingsStore.syncSecretsReadOverride = () async => persistedEnvelope;
      SettingsStore.syncSecretsWriteOverride = (bytes) async {
        persistedEnvelope = List<int>.from(bytes);
      };

      await SyncCrypto.instance.init();
      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncWatermarkSeq = 10;

      expect(SettingsStore.syncDevicePrivateKey, isNotEmpty);
      expect(SettingsStore.syncVaultKey, isNotEmpty);

      final client = _RevokedDeviceSyncClient();
      final engine = SyncEngine.forTesting(client);

      // 1st sync hits 403 device_revoked
      await engine.triggerSync();

      expect(engine.currentState, SyncState.error);
      expect(SettingsStore.syncEnabled, isFalse);
      expect(SettingsStore.syncRegisteredOnServer, isFalse);
      expect(SettingsStore.syncDeviceId, isEmpty);
      expect(SettingsStore.syncDevicePrivateKey, isEmpty);
      expect(SettingsStore.syncVaultKey, isEmpty);
      expect(SettingsStore.syncIdentityPrivateKey, isEmpty);
      expect(SyncCrypto.instance.hasCachedKeys, isFalse);

      // Subsequent triggerSync must NOT attempt to auto-register account or device
      await engine.triggerSync();
      expect(client.registerAccountCalled, isFalse);
      expect(client.registerDeviceCalled, isFalse);
      expect(client.pullCalls, 1);
    });

    test(
      're-enrollment revokes the replaced previous device session',
      () async {
        List<int>? persistedEnvelope;
        SettingsStore.syncSecretsReadOverride = () async => persistedEnvelope;
        SettingsStore.syncSecretsWriteOverride = (bytes) async {
          persistedEnvelope = List<int>.from(bytes);
        };

        await SyncCrypto.instance.init();
        final oldDeviceId = SettingsStore.syncDeviceId;
        expect(oldDeviceId, isNotEmpty);

        SettingsStore.syncEnabled = true;
        SettingsStore.syncRegisteredOnServer = true;
        SettingsStore.syncInitialSeeded = true;
        SettingsStore.syncWatermarkSeq = 12;

        final client = _InvalidSignatureOnceSyncClient();
        final engine = SyncEngine.forTesting(client);
        await engine.triggerSync();

        expect(client.registerDeviceCalls, 1);
        expect(client.revokedDeviceIds, contains(oldDeviceId));
        expect(SettingsStore.syncDeviceId, isNot(equals(oldDeviceId)));
        expect(engine.currentState, SyncState.idle);
      },
    );

    test(
      'no-op incremental cursor check skips redundant ACK round-trip',
      () async {
        SettingsStore.syncEnabled = true;
        SettingsStore.syncRegisteredOnServer = true;
        SettingsStore.syncInitialSeeded = true;
        SettingsStore.syncWatermarkSeq = 42;

        final client = _CountingAckSyncClient();
        final engine = SyncEngine.forTesting(client);
        await engine.triggerSync();

        expect(client.pullCalls, 1);
        expect(client.ackCalls, 0);
        expect(SettingsStore.syncWatermarkSeq, 42);
        expect(engine.currentState, SyncState.idle);
      },
    );

    test('push batch new_watermark never advances syncWatermarkSeq', () async {
      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncWatermarkSeq = 10;

      await SyncOutbox.instance.enqueue(
        op: 'delete',
        itemId: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
        baseVersion: 1,
      );

      final client = _PushWatermarkSyncClient(returnedWatermark: 11);
      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      // The returned seq is a contiguity signal only. Advancing here would
      // jump over a write another device landed between pull and push.
      expect(SettingsStore.syncWatermarkSeq, 10);
      expect(engine.currentState, SyncState.idle);
    });

    test('push conflict keeps the local record, acks the outbox, and records a conflict', () async {
      final previousVault = VaultService.instance;
      final vault = _ConflictTestVaultService();
      final password = Uint8List.fromList(utf8.encode('testpassword123'));
      await vault.createVault(password);
      await vault.unlockVault(password);
      final recordId = await vault.addRecord(
        rust.NewRecord(
          title: 'Local title',
          username: '',
          password: '',
          uris: const [],
          recordType: rust.RecordType.login,
        ),
      );
      VaultService.instance = vault;
      addTearDown(() async {
        VaultService.instance = previousVault;
        await SyncConflictStore.instance.dismissConflict(recordId);
      });

      SettingsStore.syncEnabled = true;
      SettingsStore.syncRegisteredOnServer = true;
      SettingsStore.syncInitialSeeded = true;
      SettingsStore.syncWatermarkSeq = 10;
      await SyncOutbox.instance.enqueue(
        op: 'put',
        itemId: recordId,
        baseVersion: 1,
        keyVersion: 1,
        blob: 'local-blob',
      );

      final client = _PushConflictSyncClient();
      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(engine.currentState, SyncState.idle);
      expect((await vault.getRecord(recordId)).title, 'Local title');
      expect(SyncConflictStore.instance.hasConflict(recordId), isTrue);
      expect(
        SyncConflictStore.instance.getConflict(recordId)?.remoteVersion,
        2,
      );
      expect(await SyncOutbox.instance.getPending(), isEmpty);
    });

    test('SyncVersionStore enforces monotonic max-version guard', () async {
      const id = '11111111-2222-4333-8444-555555555555';
      await SyncVersionStore.instance.setVersion(id, 5);
      expect(SyncVersionStore.instance.getVersion(id), 5);

      // Lower version must never overwrite a higher stored version.
      await SyncVersionStore.instance.setVersion(id, 3);
      expect(SyncVersionStore.instance.getVersion(id), 5);

      await SyncVersionStore.instance.setVersions({id: 2});
      expect(SyncVersionStore.instance.getVersion(id), 5);

      await SyncVersionStore.instance.setVersions({id: 7});
      expect(SyncVersionStore.instance.getVersion(id), 7);
    });
  });
}

class _PullPageSizeCaptureSyncClient extends FakeSyncClient {
  int? requestedPageSize;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    requestedPageSize = pageSize;
    return super.pullChanges(
      checkpoint: checkpoint,
      pageSize: pageSize,
      continuationToken: continuationToken,
    );
  }
}

class _InvalidSignatureOnceSyncClient extends FakeSyncClient {
  final List<int> pullCheckpoints = [];
  final List<String> revokedDeviceIds = [];
  int registerDeviceCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    pullCheckpoints.add(checkpoint);
    if (pullCheckpoints.length == 1) {
      throw const HttpException('invalid_signature: device key mismatch');
    }
    return super.pullChanges(
      checkpoint: checkpoint,
      pageSize: pageSize,
      continuationToken: continuationToken,
    );
  }

  @override
  Future<void> registerDevice({
    required String deviceId,
    required String deviceEd25519Pub,
    required String deviceX25519Pub,
    required String deviceLabel,
    List<int>? deviceWrap,
  }) async {
    registerDeviceCalls++;
  }

  @override
  Future<Map<String, dynamic>> revokeDevice(String deviceId) async {
    revokedDeviceIds.add(deviceId);
    return super.revokeDevice(deviceId);
  }
}

class _CountingAckSyncClient extends FakeSyncClient {
  int pullCalls = 0;
  int ackCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    pullCalls++;
    return super.pullChanges(
      checkpoint: checkpoint,
      pageSize: pageSize,
      continuationToken: continuationToken,
    );
  }

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    ackCalls++;
  }
}

class _PushWatermarkSyncClient extends FakeSyncClient {
  final int returnedWatermark;
  _PushWatermarkSyncClient({required this.returnedWatermark});

  @override
  Future<Map<String, dynamic>> pushBatch(List<SyncMutation> mutations) async {
    final base = await super.pushBatch(mutations);
    return {...base, 'new_watermark': returnedWatermark};
  }
}

class _RevokedDeviceSyncClient extends FakeSyncClient {
  int pullCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    pullCalls++;
    throw const HttpException(
      'device_revoked: This device session has been revoked',
    );
  }
}

class _EmptyFirstPageSyncClient extends FakeSyncClient {
  int pullCalls = 0;
  int ackCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    pullCalls++;
    if (continuationToken == null) {
      return PullPageResponse(
        items: [],
        highWatermark: 5,
        pageCursor: 3,
        done: false,
        pageReceipt: 'receipt-first',
        syncSessionId: 'session',
        continuationToken: 'next-page',
      );
    }
    return PullPageResponse(
      items: [],
      highWatermark: 5,
      pageCursor: 5,
      done: true,
      pageReceipt: 'receipt-last',
      syncSessionId: 'session',
    );
  }

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    ackCalls++;
  }
}

class _UnverifiedTombstoneSyncClient extends FakeSyncClient {
  int ackCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async => PullPageResponse(
    items: [
      PulledSyncItem(
        itemId: 'c4b0d7b4-9c27-4ed8-9d8b-22499e436a20',
        version: 2,
        seq: 2,
        deleted: true,
        updatedAt: '2026-10-30T00:00:00Z',
      ),
    ],
    highWatermark: 2,
    pageCursor: 2,
    done: true,
    pageReceipt: 'receipt',
    syncSessionId: 'session',
  );

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    ackCalls++;
  }
}

class _RotatedKeySyncClient extends FakeSyncClient {
  int ackCalls = 0;
  int pullCalls = 0;
  int accountMeCalls = 0;

  /// The account moved to key version 2 without a wrap for this device
  /// (it was left out of the rotation), so following is impossible.
  @override
  Future<Map<String, dynamic>> getAccountMe() async {
    accountMeCalls++;
    return {
      'active_key_version': 2,
      'next_key_version': 3,
      'rotation': {'mode': 'idle', 'active_key_version': 2},
      'device': {'acked_key_version': 1},
      'wraps': const [],
    };
  }

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    pullCalls++;
    return PullPageResponse(
      items: [
        PulledSyncItem(
          itemId: 'c6ea9a34-770d-4c62-9c33-9ffb5041f0b1',
          version: 3,
          seq: 9,
          deleted: false,
          keyVersion: 2,
          blob: 'new-key-ciphertext',
          updatedAt: '2026-12-01T00:00:00Z',
        ),
      ],
      highWatermark: 9,
      pageCursor: 9,
      done: true,
      pageReceipt: 'receipt',
      syncSessionId: 'session',
    );
  }

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    ackCalls++;
  }
}

class _StaleLiveRecordSyncClient extends FakeSyncClient {
  _StaleLiveRecordSyncClient(this.itemId);

  final String itemId;
  int ackCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async => PullPageResponse(
    items: [
      PulledSyncItem(
        itemId: itemId,
        version: 17,
        seq: 4,
        deleted: false,
        keyVersion: 1,
        blob: 'stale-ciphertext',
        updatedAt: '2026-10-30T00:00:00Z',
      ),
    ],
    highWatermark: 4,
    pageCursor: 4,
    done: true,
    pageReceipt: 'receipt',
    syncSessionId: 'session',
  );

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    ackCalls++;
  }
}

class _TransientAckFailureSyncClient extends FakeSyncClient {
  int ackCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async => PullPageResponse(
    items: [],
    highWatermark: 4,
    pageCursor: 4,
    done: true,
    pageReceipt: 'receipt',
    syncSessionId: 'session',
  );

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    ackCalls++;
    if (ackCalls == 1) {
      throw const HttpException('temporary gateway failure');
    }
  }
}

class _AckFailureSyncClient extends FakeSyncClient {
  int ackCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async => PullPageResponse(
    items: [],
    highWatermark: 3,
    pageCursor: 3,
    done: true,
    pageReceipt: 'receipt',
    syncSessionId: 'session',
  );

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    ackCalls++;
    throw const HttpException('persistent gateway failure');
  }
}

class _VerifiedTombstoneSyncClient extends FakeSyncClient {
  _VerifiedTombstoneSyncClient({required this.itemId, required this.proof});

  final String itemId;
  final String proof;
  int ackCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async => PullPageResponse(
    items: [
      PulledSyncItem(
        itemId: itemId,
        version: 2,
        seq: 2,
        deleted: true,
        deleteProof: proof,
        updatedAt: '2026-11-22T00:00:00Z',
      ),
    ],
    highWatermark: 2,
    pageCursor: 2,
    done: true,
    pageReceipt: 'receipt',
    syncSessionId: 'session',
  );

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    ackCalls++;
  }
}

class _ConflictTestVaultService extends FakeVaultService {
  _ConflictTestVaultService() : super(hasVault: true);

  // Avoid Rust-backed attachment-manifest projection in the hermetic test.
  @override
  Future<List<rust.RecordListItem>> listRecords() async => const [];
}

class _PushConflictSyncClient extends FakeSyncClient {
  _PushConflictSyncClient() {
    serverMetadata = const SyncServerMetadata(
      highWatermark: 10,
      deviceCheckpoint: 0,
      hasSyncedItems: true,
      isAccountCreator: false,
    );
  }

  @override
  Future<Map<String, dynamic>> pushBatch(List<SyncMutation> mutations) async {
    pushedMutations.addAll(mutations);
    return {
      'new_watermark': 10,
      'results': mutations
          .map(
            (m) => {
              'operation_id': m.operationId,
              'status': 'item_deleted',
              'version': 2,
            },
          )
          .toList(),
    };
  }
}

class _AlreadyDeletedVaultService extends FakeVaultService {
  _AlreadyDeletedVaultService() : super(hasVault: true);

  @override
  bool isUnlocked() => true;

  @override
  Future<List<rust.Folder>> listFolders() async => [];

  @override
  Future<void> deleteRecord(String uuid) async {
    throw const RecordNotFoundError();
  }

  @override
  Future<void> deleteFolder(String uuid) async {
    throw const FolderNotFoundError();
  }
}

class _CheckpointMismatchSyncClient extends FakeSyncClient {
  _CheckpointMismatchSyncClient({required this.deviceId});

  final String deviceId;
  final List<int> checkpoints = [];
  int ackCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    checkpoints.add(checkpoint);
    if (checkpoints.length == 1) {
      throw const HttpException('invalid_input: checkpoint mismatch');
    }
    return PullPageResponse(
      items: [],
      highWatermark: 9,
      pageCursor: 9,
      done: true,
      pageReceipt: 'receipt',
      syncSessionId: 'session',
    );
  }

  @override
  Future<List<SyncDeviceSession>> listDevices() async => [
    SyncDeviceSession(
      deviceId: deviceId,
      deviceLabel: 'Test device',
      createdAt: '2026-11-22T00:00:00Z',
      lastSeenSeq: 7,
    ),
  ];

  @override
  Future<void> ackChanges({
    required String syncSessionId,
    required int terminalSeq,
    required String pageReceipt,
    String? checkpointMac,
  }) async {
    ackCalls++;
  }
}
