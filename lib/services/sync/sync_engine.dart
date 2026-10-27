import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import '../../core/constants/settings_store.dart';
import '../../services/vault_service.dart';
import 'sync_client.dart';
import 'sync_crypto.dart';
import 'sync_outbox.dart';
import 'sync_version_store.dart';

enum SyncState { idle, syncing, offline, error }

/// Silent background synchronization engine.
///
/// Orchestrates offline-first mutation flushing, incremental pulling,
/// and acknowledgment loops without blocking UI threads.
class SyncEngine {
  static final SyncEngine instance = SyncEngine._();
  SyncEngine._();

  final SyncClient _client = SyncClient();
  final SyncOutbox _outbox = SyncOutbox.instance;
  final ValueNotifier<SyncState> stateNotifier =
      ValueNotifier<SyncState>(SyncState.idle);

  /// Notifier incremented whenever remote mutations are pulled and merged into local vault.
  final ValueNotifier<int> syncRevisionNotifier = ValueNotifier<int>(0);

  bool _isBusy = false;
  bool _isExecutingPull = false;
  Timer? _debounceTimer;
  Timer? _periodicTimer;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  AppLifecycleListener? _lifecycleListener;
  bool _initialized = false;

  SyncState get currentState => stateNotifier.value;

  /// Starts listening to network connectivity restoration and app lifecycle resume events.
  void initialize() {
    if (_initialized) return;
    _initialized = true;

    // 0. Preload persistence caches
    unawaited(_outbox.init());
    unawaited(SyncVersionStore.instance.init());

    // 1. Listen for network connectivity changes
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final isOnline = results.any((r) => r != ConnectivityResult.none);
      if (isOnline) {
        if (stateNotifier.value == SyncState.offline) {
          stateNotifier.value = SyncState.idle;
        }
        if (SettingsStore.syncEnabled && VaultService.instance.isUnlocked()) {
          debugPrint('[SyncEngine] Network connectivity restored, resuming sync...');
          unawaited(triggerSync(silent: true));
        }
      } else {
        debugPrint('[SyncEngine] Network disconnected.');
        stateNotifier.value = SyncState.offline;
      }
    });

    // 2. Listen for app coming to the foreground (launch or resume)
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        if (SettingsStore.syncEnabled && VaultService.instance.isUnlocked()) {
          debugPrint('[SyncEngine] App resumed, resuming sync check...');
          unawaited(triggerSync(silent: true));
        }
      },
    );

    // 3. Periodic background check every 5 minutes while the app is active
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (SettingsStore.syncEnabled && VaultService.instance.isUnlocked()) {
        debugPrint('[SyncEngine] Periodic sync timer fired.');
        unawaited(triggerSync(silent: true));
      }
    });

    // 4. Initial check on startup
    if (SettingsStore.syncEnabled && VaultService.instance.isUnlocked()) {
      unawaited(triggerSync(silent: true));
    }
  }

  void dispose() {
    _connectivitySub?.cancel();
    _lifecycleListener?.dispose();
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    _initialized = false;
  }

  /// Trigger a background sync cycle.
  ///
  /// Safe to call frequently; debounces rapid triggers and ignores calls
  /// if sync is disabled or if a cycle is already actively in-flight.
  Future<void> triggerSync({bool silent = true}) async {
    if (!SettingsStore.syncEnabled) {
      stateNotifier.value = SyncState.idle;
      return;
    }

    if (_isBusy) return;
    _isBusy = true;
    stateNotifier.value = SyncState.syncing;

    try {
      debugPrint(
          '[SyncEngine] Sync starting (registered: ${SettingsStore.syncRegisteredOnServer}, account: ${SettingsStore.syncAccountId})');

      // 0. Ensure account & primary device are registered on server
      if (!SettingsStore.syncRegisteredOnServer) {
        debugPrint('[SyncEngine] Registering account on server...');
        try {
          await _client.registerAccount();
          debugPrint('[SyncEngine] Registration successful.');
        } on HttpException catch (e) {
          if (e.message.contains('409') || e.message.contains('exists')) {
            SettingsStore.syncRegisteredOnServer = true;
            debugPrint('[SyncEngine] Account already registered (409). Enrolling device...');
            try {
              final devEdPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
              final devXPub =
                  await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
              final label = Platform.isAndroid
                  ? 'Android Phone'
                  : Platform.isIOS
                      ? 'iPhone'
                      : 'NexxPass Device';
              await _client.registerDevice(
                deviceId: SyncCrypto.instance.deviceId,
                deviceEd25519Pub: devEdPub,
                deviceX25519Pub: devXPub,
                deviceLabel: label,
              );
              debugPrint('[SyncEngine] Device enrolled successfully via identity key.');
            } on HttpException catch (devErr) {
              if (devErr.message.contains('409') || devErr.message.contains('exists')) {
                debugPrint('[SyncEngine] Device already enrolled on server.');
              } else {
                debugPrint('[SyncEngine] Device registration error: $devErr');
                rethrow;
              }
            }
          } else {
            debugPrint('[SyncEngine] Registration error: $e');
            rethrow;
          }
        }
      }

      // 1. Initial vault seeding if local records exist and haven't been pushed yet
      if (!SettingsStore.syncInitialSeeded &&
          SettingsStore.syncWatermarkSeq == 0 &&
          VaultService.instance.isUnlocked()) {
        try {
          final localRecords = await VaultService.instance.listRecords();
          if (localRecords.isNotEmpty) {
            debugPrint(
                '[SyncEngine] Local records exist (${localRecords.length}) and not yet seeded. Seeding outbox...');
            await seedOutboxFromVault();
            SettingsStore.syncInitialSeeded = true;
          }
        } catch (e) {
          debugPrint('[SyncEngine] Check local records for seeding error: $e');
        }
      }

      // 2. PULL PHASE: Retrieve remote changes from server
      debugPrint(
          '[SyncEngine] Starting PULL phase (checkpoint: ${SettingsStore.syncWatermarkSeq})...');
      final pulledCount = await _executePullPhase();
      debugPrint('[SyncEngine] PULL phase complete ($pulledCount items imported).');

      // 3. PUSH PHASE: Flush local outbox mutations to server
      debugPrint('[SyncEngine] Starting PUSH phase...');
      await _executePushPhase();
      debugPrint('[SyncEngine] PUSH phase complete.');

      SettingsStore.syncLastSyncedAt = DateTime.now().millisecondsSinceEpoch;
      stateNotifier.value = SyncState.idle;

      if (pulledCount > 0) {
        syncRevisionNotifier.value++;
      }

      debugPrint('[SyncEngine] Sync cycle completed successfully.');
    } on SocketException catch (e) {
      debugPrint('[SyncEngine] Offline / network unreachable: $e');
      stateNotifier.value = SyncState.offline;
    } on TimeoutException catch (e) {
      debugPrint('[SyncEngine] Network request timed out: $e');
      stateNotifier.value = SyncState.offline;
    } on HandshakeException catch (e) {
      debugPrint('[SyncEngine] TLS/SSL handshake dropped: $e');
      stateNotifier.value = SyncState.offline;
    } on TlsException catch (e) {
      debugPrint('[SyncEngine] TLS connection interrupted: $e');
      stateNotifier.value = SyncState.offline;
    } on HttpException catch (e) {
      debugPrint('[SyncEngine] HTTP error: $e');
      if (e.message.contains('invalid_signature')) {
        SettingsStore.syncRegisteredOnServer = false;
      }
      stateNotifier.value = SyncState.error;
    } catch (e, st) {
      debugPrint('[SyncEngine] Unexpected error: $e\n$st');
      stateNotifier.value = SyncState.error;
    } finally {
      _isBusy = false;
      if (stateNotifier.value != SyncState.offline &&
          stateNotifier.value != SyncState.error) {
        stateNotifier.value = SyncState.idle;
      }
    }
  }

  /// Debounced trigger for local changes (e.g. user created or edited a record).
  void notifyLocalChange() {
    if (!SettingsStore.syncEnabled) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 1500), () {
      unawaited(triggerSync(silent: true));
    });
  }

  /// Reads all local vault records and enqueues them into [SyncOutbox] encrypted with K_1.
  Future<int> seedOutboxFromVault() async {
    if (SettingsStore.syncWatermarkSeq > 0 || SettingsStore.syncInitialSeeded) {
      debugPrint('[SyncEngine] Device is already in sync or seeded, skipping seedOutboxFromVault');
      return 0;
    }

    if (!VaultService.instance.isUnlocked()) {
      debugPrint('[SyncEngine] Vault locked, skipping seedOutboxFromVault');
      return 0;
    }

    try {
      final exportJson = await VaultService.instance.exportVaultJson();
      final data = jsonDecode(exportJson) as Map<String, dynamic>;
      final records = data['records'] as List<dynamic>? ?? [];

      if (records.isEmpty) {
        return 0;
      }

      final mutations = <SyncMutation>[];
      final initialVersions = <String, int>{};

      for (final rec in records) {
        if (rec is Map<String, dynamic>) {
          final uuid = rec['uuid'] as String?;
          if (uuid == null || uuid.isEmpty) continue;

          final jsonBytes = utf8.encode(jsonEncode(rec));
          final blob = await SyncCrypto.instance.encryptItemBlob(
            jsonBytes: jsonBytes,
            itemId: uuid,
            newItemVersion: 1,
            keyVersion: 1,
          );

          mutations.add(SyncMutation(
            op: 'put',
            operationId: SyncCrypto.instance.deviceId + '_$uuid',
            itemId: uuid,
            baseVersion: 0,
            keyVersion: 1,
            blob: blob,
          ));
          initialVersions[uuid] = 1;

          if (mutations.length % 25 == 0) {
            await Future<void>.delayed(Duration.zero);
          }
        }
      }

      await _outbox.enqueueBatch(mutations);
      await SyncVersionStore.instance.setVersions(initialVersions);

      debugPrint('[SyncEngine] Enqueued ${mutations.length} local records into sync outbox.');
      return mutations.length;
    } catch (e, st) {
      debugPrint('[SyncEngine] Failed to seed outbox from vault: $e\n$st');
      return 0;
    }
  }

  Future<int> _executePullPhase() async {
    int totalImported = 0;
    String? continuationToken;

    while (true) {
      final currentWatermark =
          continuationToken == null ? SettingsStore.syncWatermarkSeq : 0;
      PullPageResponse page;
      try {
        page = await _client.pullChanges(
          checkpoint: currentWatermark,
          pageSize: 250,
          continuationToken: continuationToken,
        );
      } on HttpException catch (e) {
        if (e.message.contains('invalid_signature') &&
            SettingsStore.syncIdentityPrivateKey.isNotEmpty) {
          debugPrint(
              '[SyncEngine] Received invalid_signature on pull. Auto-enrolling device via identity key...');
          try {
            final devEdPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
            final devXPub =
                await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
            final label = Platform.isAndroid
                ? 'Android Phone'
                : Platform.isIOS
                    ? 'iPhone'
                    : 'NexxPass Device';
            await _client.registerDevice(
              deviceId: SyncCrypto.instance.deviceId,
              deviceEd25519Pub: devEdPub,
              deviceX25519Pub: devXPub,
              deviceLabel: label,
            );
            SettingsStore.syncRegisteredOnServer = true;
            debugPrint('[SyncEngine] Device enrolled, retrying pull...');
            page = await _client.pullChanges(
              checkpoint: currentWatermark,
              pageSize: 250,
              continuationToken: continuationToken,
            );
          } on HttpException catch (enrollErr) {
            debugPrint('[SyncEngine] Auto-enroll failed: $enrollErr');
            rethrow;
          }
        } else if (continuationToken == null &&
            SettingsStore.syncWatermarkSeq != 0 &&
            (e.message.contains('invalid_input') ||
                e.message.contains('resync_required'))) {
          debugPrint(
              '[SyncEngine] Watermark mismatch ($currentWatermark). Resetting checkpoint to 0 for full reconciliation.');
          SettingsStore.syncWatermarkSeq = 0;
          page = await _client.pullChanges(
            checkpoint: 0,
            pageSize: 250,
          );
        } else {
          rethrow;
        }
      }

      if (page.items.isEmpty) {
        break;
      }

      _isExecutingPull = true;
      try {
        final incomingRecords = <Map<String, dynamic>>[];
        final versionUpdates = <String, int>{};
        for (final item in page.items) {
          versionUpdates[item.itemId] = item.version;
          if (item.deleted) {
            try {
              await VaultService.instance.deleteRecord(item.itemId);
              await SyncVersionStore.instance.removeVersion(item.itemId);
            } catch (e) {
              debugPrint('[SyncEngine] Error deleting record ${item.itemId}: $e');
            }
          } else if (item.blob != null && item.blob!.isNotEmpty) {
            try {
              final jsonStr = await SyncCrypto.instance.decryptItemBlob(
                envelopeB64u: item.blob!,
                itemId: item.itemId,
                version: item.version,
                keyVersion: item.keyVersion ?? 1,
              );
              final recordMap = jsonDecode(jsonStr) as Map<String, dynamic>;
              incomingRecords.add(recordMap);
            } catch (e) {
              debugPrint('[SyncEngine] Error decrypting record ${item.itemId}: $e');
            }
          }
          // Yield periodically during large pages to keep UI responsive
          if (incomingRecords.length % 25 == 0) {
            await Future<void>.delayed(Duration.zero);
          }
        }
        await SyncVersionStore.instance.setVersions(versionUpdates);

        if (incomingRecords.isNotEmpty) {
          try {
            final importPayload = jsonEncode({
              'format': 'nexxpass',
              'version': 1,
              'records': incomingRecords,
            });
            await VaultService.instance.importVaultRecords(
              payload: utf8.encode(importPayload),
            );
            totalImported += incomingRecords.length;
            debugPrint(
                '[SyncEngine] Successfully imported ${incomingRecords.length} records into local vault.');
          } catch (e) {
            debugPrint('[SyncEngine] Failed to import synced records: $e');
          }
          // Cooperative yield after SQLite transaction commits
          await Future<void>.delayed(Duration.zero);
        }
      } finally {
        _isExecutingPull = false;
      }

      // Acknowledge receipt to server
      if (page.pageReceipt.isNotEmpty && page.syncSessionId.isNotEmpty) {
        try {
          await _client.ackChanges(
            syncSessionId: page.syncSessionId,
            terminalSeq: page.pageCursor,
            pageReceipt: page.pageReceipt,
          );
        } catch (e) {
          debugPrint('[SyncEngine] Ack error (non-fatal): $e');
        }
      }

      // Advance committed watermark once page or full snapshot is completed
      if (page.done) {
        SettingsStore.syncWatermarkSeq = page.highWatermark;
      } else if (continuationToken != null) {
        // Multi-page sync progression
        SettingsStore.syncWatermarkSeq = page.pageCursor;
      }

      if (page.done || page.continuationToken == null || page.continuationToken!.isEmpty) {
        break;
      }

      continuationToken = page.continuationToken;
    }

    if (totalImported > 0) {
      SettingsStore.syncInitialSeeded = true;
    }

    return totalImported;
  }

  Future<void> _executePushPhase() async {
    while (true) {
      final pending = await _outbox.getPending();
      if (pending.isEmpty) break;

      // Push batch in chunks of 50
      final batch = pending.take(50).toList();
      Map<String, dynamic> response;
      try {
        response = await _client.pushBatch(batch);
      } on HttpException catch (e) {
        if (e.message.contains('invalid_signature') &&
            SettingsStore.syncIdentityPrivateKey.isNotEmpty) {
          debugPrint(
              '[SyncEngine] Received invalid_signature on push. Auto-enrolling device via identity key...');
          try {
            final devEdPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
            final devXPub =
                await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
            final label = Platform.isAndroid
                ? 'Android Phone'
                : Platform.isIOS
                    ? 'iPhone'
                    : 'NexxPass Device';
            await _client.registerDevice(
              deviceId: SyncCrypto.instance.deviceId,
              deviceEd25519Pub: devEdPub,
              deviceX25519Pub: devXPub,
              deviceLabel: label,
            );
            SettingsStore.syncRegisteredOnServer = true;
            debugPrint('[SyncEngine] Device enrolled, retrying push...');
            response = await _client.pushBatch(batch);
          } on HttpException catch (enrollErr) {
            debugPrint('[SyncEngine] Auto-enroll on push failed: $enrollErr');
            rethrow;
          }
        } else {
          rethrow;
        }
      }

      final results = response['results'] as List<dynamic>? ?? [];
      final appliedIds = <String>[];
      final batchVersionUpdates = <String, int>{};

      for (final res in results) {
        final status = res['status'] as String?;
        final opId = res['operation_id'] as String?;
        final version = (res['version'] as num?)?.toInt();
        if (opId != null) {
          SyncMutation? mut;
          for (final m in batch) {
            if (m.operationId == opId) {
              mut = m;
              break;
            }
          }
          if (mut != null &&
              version != null &&
              (status == 'applied' || status == 'duplicate')) {
            batchVersionUpdates[mut.itemId] = version;
          }
          if (status == 'applied' ||
              status == 'duplicate' ||
              status == 'idempotent' ||
              status == 'conflict' ||
              status == 'base_version_conflict' ||
              status == 'item_deleted' ||
              status == 'item_gone' ||
              status == 'stale') {
            appliedIds.add(opId);
          }
        }
      }

      if (batchVersionUpdates.isNotEmpty) {
        await SyncVersionStore.instance.setVersions(batchVersionUpdates);
      }

      if (appliedIds.isNotEmpty) {
        await _outbox.acknowledge(appliedIds);
      } else {
        // If no items were acknowledged in this round, break to prevent spinning
        break;
      }

      // Yield event loop between pushes to keep UI responsive
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Queue a local mutation to be pushed.
  Future<void> recordMutation({
    required String op, // 'put' or 'delete'
    required String itemId,
    required int baseVersion,
    String? blob,
    int? keyVersion,
  }) async {
    await _outbox.enqueue(
      op: op,
      itemId: itemId,
      baseVersion: baseVersion,
      keyVersion: keyVersion,
      blob: blob,
    );
    notifyLocalChange();
  }

  /// Safely enqueues a user-initiated local record creation, update, or deletion.
  Future<void> enqueueLocalMutation({
    required String uuid,
    required bool isDeleted,
  }) async {
    // Only suppress re-enqueuing remote operations during pull phase
    if (!SettingsStore.syncEnabled || _isExecutingPull) return;
    try {
      if (isDeleted) {
        final baseVersion = SyncVersionStore.instance.getVersion(uuid);
        await recordMutation(
          op: 'delete',
          itemId: uuid,
          baseVersion: baseVersion,
        );
        await SyncVersionStore.instance.removeVersion(uuid);
      } else {
        if (!VaultService.instance.isUnlocked()) return;
        final exportJson = await VaultService.instance.exportVaultJson();
        final data = jsonDecode(exportJson) as Map<String, dynamic>;
        final records = data['records'] as List<dynamic>? ?? [];
        final rec = records.firstWhere(
          (r) => r is Map<String, dynamic> && r['uuid'] == uuid,
          orElse: () => null,
        ) as Map<String, dynamic>?;

        if (rec != null) {
          final baseVersion = SyncVersionStore.instance.getVersion(uuid);
          final nextVersion = baseVersion + 1;
          final jsonBytes = utf8.encode(jsonEncode(rec));
          final blob = await SyncCrypto.instance.encryptItemBlob(
            jsonBytes: jsonBytes,
            itemId: uuid,
            newItemVersion: nextVersion,
            keyVersion: 1,
          );
          await recordMutation(
            op: 'put',
            itemId: uuid,
            baseVersion: baseVersion,
            keyVersion: 1,
            blob: blob,
          );
          await SyncVersionStore.instance.setVersion(uuid, nextVersion);
        }
      }
    } catch (e) {
      debugPrint('[SyncEngine] Error enqueuing local mutation for $uuid: $e');
    }
  }
}
