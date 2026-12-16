import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/services/sync/sync_client.dart';
import 'package:nexxpass/services/sync/sync_crypto.dart';
import 'package:nexxpass/services/sync/sync_engine.dart';
import 'package:nexxpass/services/sync/sync_outbox.dart';
import 'package:nexxpass/services/sync/sync_version_store.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../helpers/sync_client_fake.dart';
import '../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late VaultService previousVault;

  setUp(() async {
    previousVault = VaultService.instance;
    SharedPreferences.setMockInitialValues({});
    SettingsStore.resetSyncKeysForTesting();
    SettingsStore.syncSecretsReadOverride = () async => null;
    SettingsStore.syncSecretsWriteOverride = (_) async {};
    await SyncOutbox.instance.clear();
    await SyncVersionStore.instance.clear();
    await SyncCrypto.instance.init();
    VaultService.instance = _SeedingVaultService();

    SettingsStore.syncEnabled = true;
    SettingsStore.syncRegisteredOnServer = true;
    SettingsStore.syncWatermarkSeq = 0;
    SettingsStore.syncPullProgress = 0;
    SettingsStore.syncPullTotal = 0;
    SettingsStore.syncPullContinuationToken = '';
  });

  tearDown(() {
    VaultService.instance = previousVault;
    SettingsStore.syncSecretsReadOverride = null;
    SettingsStore.syncSecretsWriteOverride = null;
    SyncCrypto.instance.clearMemoryCaches();
  });

  SyncServerMetadata metadata({
    bool hasSyncedItems = false,
    bool isAccountCreator = true,
    int highWatermark = 0,
  }) {
    return SyncServerMetadata(
      highWatermark: highWatermark,
      deviceCheckpoint: 0,
      hasSyncedItems: hasSyncedItems,
      isAccountCreator: isAccountCreator,
    );
  }

  test(
    'fresh 0/0 state consults metadata and seeds an empty creator account',
    () async {
      final client = FakeSyncClient()..serverMetadata = metadata();
      SettingsStore.syncSeedState = SyncSeedState.needed;
      SettingsStore.syncSeedProgress = 0;
      SettingsStore.syncSeedTotal = 0;

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.metadataCalls, 1);
      expect(
        client.pushedMutations.map((mutation) => mutation.itemId),
        contains(_SeedingVaultService.folderUuid),
      );
      expect(SettingsStore.syncSeedState, SyncSeedState.done);
      expect(engine.currentState, SyncState.idle);
    },
  );

  test(
    'empty local vault completes seeding without enqueuing mutations',
    () async {
      final client = FakeSyncClient()..serverMetadata = metadata();
      VaultService.instance = _EmptyVaultService();
      SettingsStore.syncSeedState = SyncSeedState.needed;
      SettingsStore.syncSeedProgress = 0;
      SettingsStore.syncSeedTotal = 0;

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.metadataCalls, 1);
      expect(client.pushedMutations, isEmpty);
      expect(SettingsStore.syncSeedState, SyncSeedState.done);
      expect(SettingsStore.syncSeedProgress, 0);
      expect(SettingsStore.syncSeedTotal, 0);
      expect(engine.currentState, SyncState.idle);
    },
  );

  test(
    'server-owned account preserves pending local mutations for the push phase',
    () async {
      final client = FakeSyncClient()
        ..serverMetadata = metadata(
          hasSyncedItems: true,
          isAccountCreator: false,
        );
      await SyncOutbox.instance.enqueue(
        op: 'put',
        itemId: 'pending-item',
        baseVersion: 0,
        keyVersion: 1,
        blob: 'pending-blob',
      );
      SettingsStore.syncSeedState = SyncSeedState.needed;
      SettingsStore.syncSeedProgress = 0;
      SettingsStore.syncSeedTotal = 0;

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.metadataCalls, 1);
      expect(
        client.pushedMutations.map((mutation) => mutation.itemId),
        contains('pending-item'),
      );
      expect(SettingsStore.syncSeedState, SyncSeedState.done);
      expect(engine.currentState, SyncState.idle);
    },
  );

  test(
    'server-owned account marks seed done without pushing local items',
    () async {
      final client = FakeSyncClient()
        ..serverMetadata = metadata(
          hasSyncedItems: true,
          isAccountCreator: false,
        );
      SettingsStore.syncSeedState = SyncSeedState.needed;
      SettingsStore.syncSeedProgress = 0;
      SettingsStore.syncSeedTotal = 0;

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.metadataCalls, 1);
      expect(client.pushedMutations, isEmpty);
      expect(SettingsStore.syncSeedState, SyncSeedState.done);
      expect(engine.currentState, SyncState.idle);
    },
  );

  test(
    'unavailable metadata leaves seed state needed for a later retry',
    () async {
      final client = FakeSyncClient();
      SettingsStore.syncSeedState = SyncSeedState.needed;
      SettingsStore.syncSeedProgress = 0;
      SettingsStore.syncSeedTotal = 0;

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.metadataCalls, 1);
      expect(SettingsStore.syncSeedState, SyncSeedState.needed);
      expect(client.pushedMutations, isEmpty);
      expect(engine.currentState, SyncState.idle);
    },
  );

  test(
    'lower server seq warns and preserves local data instead of overwriting it',
    () async {
      final client = FakeSyncClient()
        ..serverMetadata = metadata(highWatermark: 3);
      SettingsStore.syncSeedState = SyncSeedState.needed;
      SettingsStore.syncWatermarkSeq = 12;

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.metadataCalls, 1);
      expect(client.pushedMutations, isEmpty);
      expect(SettingsStore.syncWatermarkSeq, 12);
      expect(engine.currentState, SyncState.error);
      expect(engine.lastErrorNotifier.value, contains('rolled back'));
      expect(engine.lastErrorNotifier.value, contains('local data preserved'));
    },
  );

  test('interrupted seed resumes without local reseeding', () async {
    final client = FakeSyncClient()..serverMetadata = metadata();
    SettingsStore.syncSeedState = SyncSeedState.inProgress;
    SettingsStore.syncSeedProgress = 1;
    SettingsStore.syncSeedTotal = 2;

    final engine = SyncEngine.forTesting(client);
    await engine.triggerSync();

    // Metadata is still fetched once per cycle for the equality/rollback gate.
    expect(client.metadataCalls, 1);
    expect(
      client.pushedMutations.map((mutation) => mutation.itemId),
      contains(_SeedingVaultService.folderUuid),
    );
    expect(SettingsStore.syncSeedState, SyncSeedState.done);
  });

  test('completed seed state skips local seeding', () async {
    final client = FakeSyncClient()..serverMetadata = metadata();
    SettingsStore.syncSeedState = SyncSeedState.done;
    SettingsStore.syncSeedProgress = 1;
    SettingsStore.syncSeedTotal = 1;

    final engine = SyncEngine.forTesting(client);
    await engine.triggerSync();

    // Metadata is still fetched once per cycle for the equality/rollback gate.
    expect(client.metadataCalls, 1);
    expect(client.pushedMutations, isEmpty);
    expect(SettingsStore.syncSeedState, SyncSeedState.done);
  });

  test('full snapshot resumes from the persisted continuation token', () async {
    final client = _RecordingPullClient();
    SettingsStore.syncSeedState = SyncSeedState.done;
    SettingsStore.syncPullProgress = 2;
    SettingsStore.syncPullTotal = 0;
    SettingsStore.syncPullContinuationToken = 'resume-token';

    final engine = SyncEngine.forTesting(client);
    await engine.triggerSync();

    expect(client.continuationTokens, ['resume-token']);
    expect(client.checkpoints, [0]);
    expect(SettingsStore.syncPullProgress, 0);
    expect(SettingsStore.syncPullContinuationToken, isEmpty);
    expect(engine.currentState, SyncState.idle);
  });

  test(
    'an expired snapshot continuation token restarts from checkpoint 0',
    () async {
      final client = _RecordingPullClient(rejectFirstResumedPage: true);
      SettingsStore.syncSeedState = SyncSeedState.done;
      SettingsStore.syncPullProgress = 2;
      SettingsStore.syncPullContinuationToken = 'expired-token';

      final engine = SyncEngine.forTesting(client);
      await engine.triggerSync();

      expect(client.continuationTokens, ['expired-token', null]);
      expect(client.checkpoints, [0, 0]);
      expect(SettingsStore.syncPullProgress, 0);
      expect(SettingsStore.syncPullContinuationToken, isEmpty);
      expect(engine.currentState, SyncState.idle);
    },
  );
}

class _SeedingVaultService extends FakeVaultService {
  static const folderUuid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';

  _SeedingVaultService() : super(hasVault: true);

  @override
  bool isUnlocked() => true;

  @override
  Future<List<rust.Folder>> listFolders() async => [
    rust.Folder(
      uuid: folderUuid,
      name: 'Seed folder',
      favorite: false,
      parentUuid: null,
      createdAt: 1,
      updatedAt: 1,
    ),
  ];

  @override
  Future<List<rust.RecordListItem>> listRecords() async => [];
}

class _EmptyVaultService extends FakeVaultService {
  _EmptyVaultService() : super(hasVault: true);

  @override
  bool isUnlocked() => true;

  @override
  Future<List<rust.Folder>> listFolders() async => [];

  @override
  Future<List<rust.RecordListItem>> listRecords() async => [];
}

class _RecordingPullClient extends FakeSyncClient {
  _RecordingPullClient({this.rejectFirstResumedPage = false});

  final bool rejectFirstResumedPage;
  final List<String?> continuationTokens = [];
  final List<int> checkpoints = [];
  int _pullCalls = 0;

  @override
  Future<PullPageResponse> pullChanges({
    int checkpoint = 0,
    int pageSize = 100,
    String? continuationToken,
  }) async {
    _pullCalls++;
    continuationTokens.add(continuationToken);
    checkpoints.add(checkpoint);
    if (rejectFirstResumedPage &&
        _pullCalls == 1 &&
        continuationToken != null) {
      throw const HttpException('invalid_input: expired continuation token');
    }
    return PullPageResponse(
      items: const [],
      highWatermark: 5,
      pageCursor: 5,
      done: true,
      pageReceipt: 'receipt',
      syncSessionId: 'session',
    );
  }
}
