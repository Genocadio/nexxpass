import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants/settings_store.dart';
import '../../core/rust/api/core.dart' as rust;
import '../../services/vault_service.dart';
import 'sync_client.dart';
import 'sync_conflict_service.dart';
import 'sync_crypto.dart';
import 'sync_outbox.dart';
import 'sync_version_store.dart';

enum SyncState { idle, syncing, offline, error }

@visibleForTesting
bool syncConflictPayloadsDiffer(
  String localRecordJson,
  Map<String, dynamic> remoteRecord,
) {
  final localRecord = jsonDecode(localRecordJson) as Map<String, dynamic>;
  return _canonicalConflictPayload(localRecord) !=
      _canonicalConflictPayload(remoteRecord);
}

String _canonicalConflictPayload(Map<String, dynamic> record) {
  Object? normalize(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return <String, Object?>{
        for (final key in keys)
          if (key != 'aid') key: normalize(value[key]),
      };
    }
    if (value is List) {
      return value.map(normalize).toList();
    }
    return value;
  }

  return jsonEncode(normalize(record));
}

const int _maxSyncedAttachmentBytes = 10 * 1024 * 1024;
const int _maxSyncedAttachmentEnvelopeBytes =
    _maxSyncedAttachmentBytes + 64 * 1024;
final RegExp _canonicalUuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

/// Silent background synchronization engine.
///
/// Orchestrates offline-first mutation flushing, incremental pulling,
/// and acknowledgment loops without blocking UI threads.
class SyncEngine {
  static final SyncEngine instance = SyncEngine._();
  SyncEngine._() : _client = SyncClient();

  @visibleForTesting
  SyncEngine.forTesting(SyncClient client) : _client = client;

  final SyncClient _client;
  final SyncOutbox _outbox = SyncOutbox.instance;
  final ValueNotifier<SyncState> stateNotifier = ValueNotifier<SyncState>(
    SyncState.idle,
  );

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
    unawaited(SyncConflictStore.instance.init());

    // 1. Listen for network connectivity changes
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final isOnline = results.any((r) => r != ConnectivityResult.none);
      if (isOnline) {
        if (stateNotifier.value == SyncState.offline) {
          stateNotifier.value = SyncState.idle;
        }
        if (SettingsStore.syncEnabled && VaultService.instance.isUnlocked()) {
          debugPrint(
            '[SyncEngine] Network connectivity restored, resuming sync...',
          );
          unawaited(triggerSync(silent: true));
        }
      } else {
        debugPrint('[SyncEngine] Network disconnected.');
        stateNotifier.value = SyncState.offline;
      }
    });

    // 2. Listen for app lifecycle transitions (pause timer in background to save mobile battery)
    _lifecycleListener = AppLifecycleListener(
      onPause: () {
        _periodicTimer?.cancel();
        _periodicTimer = null;
      },
      onResume: () {
        _startPeriodicTimer();
        if (SettingsStore.syncEnabled && VaultService.instance.isUnlocked()) {
          debugPrint('[SyncEngine] App resumed, resuming sync check...');
          unawaited(triggerSync(silent: true));
        }
      },
    );

    // 3. Periodic background check every 5 minutes while the app is active
    _startPeriodicTimer();

    // 4. Initial check on startup
    if (SettingsStore.syncEnabled && VaultService.instance.isUnlocked()) {
      unawaited(triggerSync(silent: true));
    }
  }

  void _startPeriodicTimer() {
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (SettingsStore.syncEnabled && VaultService.instance.isUnlocked()) {
        debugPrint('[SyncEngine] Periodic sync timer fired.');
        unawaited(triggerSync(silent: true));
      }
    });
  }

  void dispose() {
    _connectivitySub?.cancel();
    _lifecycleListener?.dispose();
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    _initialized = false;
  }

  /// Returns true when [error] indicates the server permanently rejected this
  /// device's session with the structured `device_revoked` or `sync_disabled`
  /// protocol code.
  ///
  /// Generic HTTP 401 or `invalid_signature` responses (which can arise from
  /// reverse proxies, CDNs, or clock skew) are treated as transient/auth
  /// errors rather than permanent device revocation so keys are never wiped
  /// on a false positive.
  static bool isDeviceRevokedOrUnauthorized(Object error) {
    final msg = error.toString();
    return msg.contains('device_revoked') || msg.contains('sync_disabled');
  }

  /// Disables cloud sync and clears only the per-device session signing key
  /// when the server reports `device_revoked`.
  ///
  /// Deliberately preserves `sync_vault_key` (K_v) and
  /// `sync_identity_private_key` so the account's master sync encryption key
  /// and recovery material are never destroyed on this device.
  Future<void> handleDeviceRevoked() async {
    _debounceTimer?.cancel();
    SettingsStore.syncEnabled = false;
    SettingsStore.syncRegisteredOnServer = false;
    SettingsStore.syncDeviceId = '';
    try {
      await SettingsStore.setSyncDevicePrivateKeySecure('');
    } catch (_) {}
    SettingsStore.clearSensitiveCaches();
    SyncCrypto.instance.clearMemoryCaches();
    stateNotifier.value = SyncState.error;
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
        '[SyncEngine] Sync starting (registered: ${SettingsStore.syncRegisteredOnServer}, account: ${SettingsStore.syncAccountId})',
      );

      // 0. Ensure account & primary device are registered on server
      if (!SettingsStore.syncRegisteredOnServer) {
        debugPrint('[SyncEngine] Registering account on server...');
        try {
          await _client.registerAccount();
          debugPrint('[SyncEngine] Registration successful.');
        } on HttpException catch (e) {
          if (e.message.contains('409') || e.message.contains('exists')) {
            SettingsStore.syncRegisteredOnServer = true;
            debugPrint(
              '[SyncEngine] Account already registered (409). Enrolling device...',
            );
            try {
              final devEdPub =
                  await SyncCrypto.instance.devicePublicKeyBase64Url;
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
              debugPrint(
                '[SyncEngine] Device enrolled successfully via identity key.',
              );
            } on HttpException catch (devErr) {
              if (devErr.message.contains('409') ||
                  devErr.message.contains('exists')) {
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
              '[SyncEngine] Local records exist (${localRecords.length}) and not yet seeded. Seeding outbox...',
            );
            await seedOutboxFromVault();
            SettingsStore.syncInitialSeeded = true;
          }
        } catch (e) {
          debugPrint('[SyncEngine] Check local records for seeding error: $e');
        }
      }

      // Ensure local sync state and version store are loaded from SQLite
      // before checking incoming versions, eliminating the cold-start rollback hole (§13).
      await SyncVersionStore.instance.init();
      await _outbox.init();
      await SyncConflictStore.instance.init();

      // 2. PULL PHASE: Retrieve remote changes from server
      debugPrint(
        '[SyncEngine] Starting PULL phase (checkpoint: ${SettingsStore.syncWatermarkSeq})...',
      );
      final pulledCount = await _executePullPhase();
      if (stateNotifier.value == SyncState.error ||
          stateNotifier.value == SyncState.offline) {
        debugPrint(
          '[SyncEngine] Pull phase aborted or failed (state: ${stateNotifier.value}). Halting sync cycle without clobbering error.',
        );
        return;
      }
      debugPrint(
        '[SyncEngine] PULL phase complete ($pulledCount items imported).',
      );

      // 3. PUSH PHASE: Flush local outbox mutations to server
      debugPrint('[SyncEngine] Starting PUSH phase...');
      final pushCompleted = await _executePushPhase();
      if (stateNotifier.value == SyncState.error ||
          stateNotifier.value == SyncState.offline) {
        debugPrint(
          '[SyncEngine] Push phase failed (state: ${stateNotifier.value}). Halting sync cycle without clobbering error.',
        );
        return;
      }
      if (!pushCompleted) {
        debugPrint(
          '[SyncEngine] Push phase deferred until the vault is unlocked; local mutations remain queued.',
        );
        stateNotifier.value = SyncState.idle;
        return;
      }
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
      if (isDeviceRevokedOrUnauthorized(e)) {
        await handleDeviceRevoked();
      } else {
        stateNotifier.value = SyncState.error;
      }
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
      debugPrint(
        '[SyncEngine] Device is already in sync or seeded, skipping seedOutboxFromVault',
      );
      return 0;
    }

    if (!VaultService.instance.isUnlocked()) {
      debugPrint('[SyncEngine] Vault locked, skipping seedOutboxFromVault');
      return 0;
    }

    try {
      final records = await VaultService.instance.listRecords();

      if (records.isEmpty) {
        return 0;
      }

      final mutations = <SyncMutation>[];
      final initialVersions = <String, int>{};

      for (final record in records) {
        final uuid = record.uuid;
        if (uuid.isEmpty) continue;

        final blob = await SyncCrypto.instance.encryptRecordBlob(
          itemId: uuid,
          newItemVersion: 1,
          keyVersion: 1,
        );
        mutations.add(
          SyncMutation(
            op: 'put',
            operationId: const Uuid().v4(),
            itemId: uuid,
            baseVersion: 0,
            keyVersion: 1,
            blob: blob,
          ),
        );
        initialVersions[uuid] = 1;

        if (mutations.length % 25 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      await _outbox.enqueueBatch(mutations);
      await SyncVersionStore.instance.setVersions(initialVersions);

      debugPrint(
        '[SyncEngine] Enqueued ${mutations.length} local records into sync outbox.',
      );
      return mutations.length;
    } catch (e, st) {
      debugPrint('[SyncEngine] Failed to seed outbox from vault: $e\n$st');
      rethrow;
    }
  }

  Future<int> _executePullPhase() async {
    int totalImported = 0;
    String? continuationToken;

    while (true) {
      final currentWatermark = continuationToken == null
          ? SettingsStore.syncWatermarkSeq
          : 0;
      PullPageResponse page;
      try {
        page = await _client.pullChanges(
          checkpoint: currentWatermark,
          pageSize: 250,
          continuationToken: continuationToken,
        );
      } on HttpException catch (e) {
        if (isDeviceRevokedOrUnauthorized(e)) {
          debugPrint(
            '[SyncEngine] Received revocation/auth rejection ($e) on pull. Disabling sync and clearing session keys.',
          );
          await handleDeviceRevoked();
          return 0;
        } else if (continuationToken == null &&
            SettingsStore.syncWatermarkSeq != 0 &&
            (e.message.contains('invalid_input') ||
                e.message.contains('resync_required'))) {
          debugPrint(
            '[SyncEngine] Watermark mismatch ($currentWatermark). Resetting checkpoint to 0 for full reconciliation.',
          );
          SettingsStore.syncWatermarkSeq = 0;
          page = await _client.pullChanges(checkpoint: 0, pageSize: 250);
        } else {
          rethrow;
        }
      }

      // Rollback protection: reject highWatermark decreasing
      if (page.highWatermark < SettingsStore.syncWatermarkSeq) {
        debugPrint(
          '[SyncEngine] Server high_watermark rollback detected: ${page.highWatermark} < ${SettingsStore.syncWatermarkSeq}. Halting pull.',
        );
        stateNotifier.value = SyncState.error;
        break;
      }

      _isExecutingPull = true;
      bool pageErrorOccurred = false;
      try {
        final incomingItems = <rust.SyncPullItem>[];
        final versionUpdates = <String, int>{};
        final pendingLocalMutations = await _outbox.getPending();
        Set<String>? cachedFolderUuids;
        for (final item in page.items) {
          final storedVer = SyncVersionStore.instance.getVersion(item.itemId);
          if (item.version < storedVer) {
            debugPrint(
              '[SyncEngine] Per-item rollback detected for ${item.itemId}: incoming ${item.version} < stored $storedVer. Rejecting page.',
            );
            pageErrorOccurred = true;
            break;
          }

          if (item.deleted) {
            final proof = item.deleteProof;
            final isVerified =
                proof != null &&
                await SyncCrypto.instance.verifyDeleteProof(
                  itemId: item.itemId,
                  version: item.version,
                  proof: proof,
                );
            if (!isVerified) {
              debugPrint(
                '[SyncEngine] Unverified tombstone for ${item.itemId}; preserving local data and halting sync without acknowledging this page. Update the server to provide a valid proof or resolve the legacy deletion.',
              );
              pageErrorOccurred = true;
              break;
            }
            try {
              cachedFolderUuids ??= (await VaultService.instance.listFolders())
                  .map((f) => f.uuid)
                  .toSet();
              if (cachedFolderUuids.remove(item.itemId)) {
                await VaultService.instance.deleteFolder(item.itemId);
              } else {
                await VaultService.instance.deleteRecord(item.itemId);
              }
              versionUpdates[item.itemId] = item.version;
            } catch (e) {
              debugPrint(
                '[SyncEngine] Error deleting record/folder ${item.itemId}: $e',
              );
              pageErrorOccurred = true;
              break;
            }
          } else if (item.blob != null && item.blob!.isNotEmpty) {
            try {
              final conflictingMutation = pendingLocalMutations
                  .cast<SyncMutation?>()
                  .firstWhere(
                    (m) => m?.itemId == item.itemId,
                    orElse: () => null,
                  );

              if (conflictingMutation != null) {
                try {
                  final crypto = SyncCrypto.instance;
                  final keyVersion = item.keyVersion ?? 1;
                  final syncKey = crypto.getSyncKey(keyVersion: keyVersion);
                  late final bool isDifferent;
                  try {
                    isDifferent = await rust.syncRecordConflicts(
                      itemId: item.itemId,
                      version: item.version,
                      keyVersion: keyVersion,
                      blob: item.blob!,
                      accountId: crypto.accountId,
                      syncKey: syncKey,
                    );
                  } finally {
                    syncKey.fillRange(0, syncKey.length, 0);
                  }

                  if (isDifferent) {
                    final localRecord = await VaultService.instance.getRecord(
                      item.itemId,
                    );
                    debugPrint(
                      '[SyncEngine] Conflict detected on ${item.itemId} ("${localRecord.title}"). Preserving local fork...',
                    );
                    final forkTitle = '${localRecord.title} (Conflicted Copy)';
                    final forkRecord = rust.NewRecord(
                      title: forkTitle,
                      username: localRecord.username,
                      password: localRecord.password,
                      url: localRecord.url,
                      totpSecret: localRecord.totpSecret,
                      uris: localRecord.uris,
                      notes: localRecord.notes,
                      tags: localRecord.tags,
                      favorite: false,
                      archived: localRecord.archived,
                      recordType: localRecord.recordType,
                      login: localRecord.login,
                      secureNote: localRecord.secureNote,
                      card: localRecord.card,
                      identity: localRecord.identity,
                      sshKey: localRecord.sshKey,
                      wifi: localRecord.wifi,
                      database: localRecord.database,
                      apiCredential: localRecord.apiCredential,
                      passkey: localRecord.passkey,
                      customFields: localRecord.customFields,
                      securityQuestions: localRecord.securityQuestions,
                      passwordHistory: localRecord.passwordHistory,
                      linkedRecords: localRecord.linkedRecords,
                      folderUuid: localRecord.folderUuid,
                    );
                    final forkedId = await VaultService.instance.addRecord(
                      forkRecord,
                    );
                    if (localRecord.attachments.isNotEmpty) {
                      await rust.syncCloneAttachments(
                        sourceRecordId: item.itemId,
                        targetRecordId: forkedId,
                      );
                    }
                    final forkBlob = await SyncCrypto.instance
                        .encryptRecordBlob(
                          itemId: forkedId,
                          newItemVersion: 1,
                          keyVersion: 1,
                        );
                    await _outbox.enqueue(
                      op: 'put',
                      itemId: forkedId,
                      baseVersion: 0,
                      keyVersion: 1,
                      blob: forkBlob,
                    );
                    await SyncVersionStore.instance.setVersion(forkedId, 1);

                    await SyncConflictStore.instance.recordConflict(
                      originalUuid: item.itemId,
                      originalTitle: localRecord.title,
                      conflictedCopyUuid: forkedId,
                      remoteVersion: item.version,
                    );

                    await _outbox.acknowledge([
                      conflictingMutation.operationId,
                    ]);
                  }
                } catch (conflictErr) {
                  debugPrint(
                    '[SyncEngine] Error during conflict fork: $conflictErr',
                  );
                  pageErrorOccurred = true;
                  break;
                }
              }

              incomingItems.add(
                rust.SyncPullItem(
                  itemId: item.itemId,
                  version: item.version,
                  keyVersion: item.keyVersion ?? 1,
                  blob: item.blob!,
                ),
              );
              versionUpdates[item.itemId] = item.version;
            } catch (e) {
              debugPrint(
                '[SyncEngine] Error validating remote item ${item.itemId}: $e',
              );
              pageErrorOccurred = true;
              break;
            }
          }
          // Yield periodically during large pages to keep UI responsive
          if (incomingItems.isNotEmpty && incomingItems.length % 25 == 0) {
            await Future<void>.delayed(Duration.zero);
          }
        }

        if (pageErrorOccurred) {
          debugPrint(
            '[SyncEngine] Halting page progression due to decryption/integrity failure. Watermark will NOT advance.',
          );
          stateNotifier.value = SyncState.error;
          break;
        }

        if (incomingItems.isNotEmpty) {
          try {
            final crypto = SyncCrypto.instance;
            final syncKeys = <Uint8List>[];
            late final List<rust.SyncPullRecord> importedRecords;
            try {
              for (final item in incomingItems) {
                final key = crypto.getSyncKey(keyVersion: item.keyVersion);
                try {
                  syncKeys.add(Uint8List.fromList(key));
                } finally {
                  key.fillRange(0, key.length, 0);
                }
              }
              importedRecords = await rust.syncDecryptAndImportBatch(
                items: incomingItems,
                accountId: crypto.accountId,
                syncKeys: syncKeys,
              );
            } finally {
              for (final syncKey in syncKeys) {
                syncKey.fillRange(0, syncKey.length, 0);
              }
            }
            totalImported += importedRecords.length;
            debugPrint(
              '[SyncEngine] Successfully imported ${importedRecords.length} records into local vault.',
            );
            for (final record in importedRecords) {
              await _pullRecordAttachments(record.recordId, record.attachments);
            }
          } catch (e) {
            debugPrint(
              '[SyncEngine] Failed to import synced records or attachments: $e',
            );
            pageErrorOccurred = true;
          }
          // Cooperative yield after SQLite transaction commits
          await Future<void>.delayed(Duration.zero);
        }

        if (!pageErrorOccurred && versionUpdates.isNotEmpty) {
          await SyncVersionStore.instance.setVersions(versionUpdates);
        }

        if (pageErrorOccurred) {
          stateNotifier.value = SyncState.error;
          break;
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

      if (page.done ||
          page.continuationToken == null ||
          page.continuationToken!.isEmpty) {
        break;
      }

      continuationToken = page.continuationToken;
    }

    if (totalImported > 0) {
      SettingsStore.syncInitialSeeded = true;
    }

    return totalImported;
  }

  Future<bool> _executePushPhase() async {
    Set<String>? localRecordIds;
    while (true) {
      final pending = await _outbox.getPending();
      if (pending.isEmpty) break;
      if (pending.any((mutation) => mutation.op == 'put')) {
        if (!VaultService.instance.isUnlocked()) {
          debugPrint(
            '[SyncEngine] Deferring record pushes until the vault is unlocked so attachment blobs can be prepared safely.',
          );
          return false;
        }
        localRecordIds ??= (await VaultService.instance.listRecords())
            .map((record) => record.uuid)
            .toSet();
      }

      // Push batch in chunks of 50
      final batch = pending.take(50).toList();
      final attachmentIdsByRecord = <String, List<String>>{};
      for (final mutation in batch) {
        if (mutation.op == 'put' &&
            (localRecordIds?.contains(mutation.itemId) ?? false)) {
          attachmentIdsByRecord[mutation.itemId] =
              await _uploadRecordAttachments(mutation.itemId);
        }
      }
      Map<String, dynamic> response;
      try {
        response = await _client.pushBatch(batch);
      } on HttpException catch (e) {
        if (isDeviceRevokedOrUnauthorized(e)) {
          debugPrint(
            '[SyncEngine] Received device_revoked on push. Disabling sync and clearing device session key.',
          );
          await handleDeviceRevoked();
          return false;
        } else if (e.message.contains('invalid_signature') ||
            e.message.contains('401') ||
            e.message.contains('http_401')) {
          debugPrint(
            '[SyncEngine] Received invalid_signature or 401 on push. Halting push without auto-re-enrolling.',
          );
          stateNotifier.value = SyncState.error;
          return false;
        } else if (e.message.contains('delete_proof_required')) {
          debugPrint(
            '[SyncEngine] Sync server requires tombstone-proof support. Update this app before syncing deletions.',
          );
          stateNotifier.value = SyncState.error;
          return false;
        } else {
          rethrow;
        }
      }

      final results = response['results'] as List<dynamic>? ?? [];
      final appliedIds = <String>[];
      final batchVersionUpdates = <String, int>{};
      final successfulRecordPuts = <String>{};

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
          if (mut != null &&
              mut.op == 'put' &&
              attachmentIdsByRecord.containsKey(mut.itemId) &&
              (status == 'applied' ||
                  status == 'duplicate' ||
                  status == 'idempotent')) {
            successfulRecordPuts.add(mut.itemId);
          }
          if (status == 'applied' ||
              status == 'duplicate' ||
              status == 'idempotent' ||
              status == 'item_deleted' ||
              status == 'item_gone' ||
              status == 'stale') {
            appliedIds.add(opId);
          }
        }
      }

      for (final recordId in successfulRecordPuts) {
        await _client.reconcileAttachments(
          recordId: recordId,
          keepIds: attachmentIdsByRecord[recordId]!,
        );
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
    return true;
  }

  Future<List<Map<String, dynamic>>> _readAttachmentManifest(
    String recordId,
  ) async {
    final encoded = await rust.syncAttachmentManifestJson(recordId: recordId);
    final decoded = jsonDecode(encoded);
    if (decoded is! List || decoded.length > 100) {
      throw const FormatException('Attachment manifest is invalid.');
    }
    final result = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final value in decoded) {
      if (value is! Map<String, dynamic>) {
        throw const FormatException('Attachment manifest entry is invalid.');
      }
      final attachmentId = value['attachment_id'];
      final aid = value['aid'];
      final size = value['size'];
      final createdAt = value['created_at'];
      if (attachmentId is! String ||
          !_canonicalUuid.hasMatch(attachmentId) ||
          !seen.add(attachmentId) ||
          aid is! num ||
          aid <= 0 ||
          size is! num ||
          size <= 0 ||
          size > _maxSyncedAttachmentBytes ||
          createdAt is! num ||
          value['filename'] is! String ||
          value['mime'] is! String) {
        throw const FormatException('Attachment manifest metadata is invalid.');
      }
      result.add(value);
    }
    return result;
  }

  Future<List<String>> _uploadRecordAttachments(String recordId) async {
    final manifest = await _readAttachmentManifest(recordId);
    final keepIds = <String>[];
    final crypto = SyncCrypto.instance;
    final accountId = crypto.accountId;
    final syncKey = crypto.getSyncKey(keyVersion: 1);
    for (final attachment in manifest) {
      final attachmentId = attachment['attachment_id'] as String;
      final envelope = await rust.syncEncryptAttachment(
        recordId: recordId,
        aid: (attachment['aid'] as num).toInt(),
        attachmentId: attachmentId,
        accountId: accountId,
        keyVersion: 1,
        syncKey: syncKey,
      );
      if (envelope.isEmpty ||
          envelope.length > _maxSyncedAttachmentEnvelopeBytes) {
        throw const FormatException('Attachment envelope size is invalid.');
      }
      await _client.putAttachment(
        recordId: recordId,
        attachmentId: attachmentId,
        keyVersion: 1,
        envelope: envelope,
      );
      keepIds.add(attachmentId);
    }
    return keepIds;
  }

  Future<void> _pullRecordAttachments(
    String recordId,
    List<rust.SyncPullAttachment> rawAttachments,
  ) async {
    if (!_canonicalUuid.hasMatch(recordId)) {
      throw const FormatException('Synced record UUID is invalid.');
    }
    if (rawAttachments.length > 100) {
      throw const FormatException('Synced attachment list is invalid.');
    }

    final crypto = SyncCrypto.instance;
    final keepIds = <String>[];
    var hasLegacyAttachmentIds = false;
    for (final value in rawAttachments) {
      final attachmentId = value.attachmentId;
      if (attachmentId.isEmpty) {
        hasLegacyAttachmentIds = true;
        continue;
      }
      final filename = value.filename;
      final mime = value.mime;
      final size = value.size.toInt();
      final createdAt = value.createdAt.toInt();
      if (!_canonicalUuid.hasMatch(attachmentId) ||
          keepIds.contains(attachmentId) ||
          size <= 0 ||
          size > _maxSyncedAttachmentBytes) {
        throw const FormatException('Synced attachment metadata is invalid.');
      }

      final response = await _client.getAttachment(
        recordId: recordId,
        attachmentId: attachmentId,
      );
      if (response['record_id'] != recordId ||
          response['attachment_id'] != attachmentId ||
          response['key_version'] is! num ||
          response['blob'] is! String) {
        throw const FormatException('Attachment download response is invalid.');
      }
      final keyVersion = (response['key_version'] as num).toInt();
      final encodedEnvelope = response['blob'] as String;
      final envelope = SyncCrypto.decodeBase64Url(encodedEnvelope);
      if (keyVersion <= 0 ||
          SyncCrypto.base64UrlNoPad(envelope) != encodedEnvelope ||
          envelope.length < 41 ||
          envelope.length > _maxSyncedAttachmentEnvelopeBytes) {
        throw const FormatException(
          'Downloaded attachment envelope is invalid.',
        );
      }
      await rust.syncImportAttachment(
        recordId: recordId,
        attachmentId: attachmentId,
        accountId: crypto.accountId,
        keyVersion: keyVersion,
        syncKey: crypto.getSyncKey(keyVersion: keyVersion),
        filename: filename,
        mime: mime,
        size: size,
        createdAt: createdAt,
        envelope: envelope,
      );
      keepIds.add(attachmentId);
    }

    if (!hasLegacyAttachmentIds) {
      await rust.syncReconcileAttachments(
        recordId: recordId,
        keepAttachmentIds: keepIds,
      );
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
        await SyncVersionStore.instance.setVersion(uuid, baseVersion + 1);
      } else {
        if (!VaultService.instance.isUnlocked()) return;
        final baseVersion = SyncVersionStore.instance.getVersion(uuid);
        final nextVersion = baseVersion + 1;
        final blob = await SyncCrypto.instance.encryptRecordBlob(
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
    } catch (e) {
      debugPrint('[SyncEngine] Error enqueuing local mutation for $uuid: $e');
    }
  }

  /// Safely enqueues a user-initiated local folder creation, update, or deletion.
  Future<void> enqueueFolderMutation({
    required String uuid,
    required bool isDeleted,
  }) async {
    if (!SettingsStore.syncEnabled || _isExecutingPull) return;
    try {
      if (isDeleted) {
        final baseVersion = SyncVersionStore.instance.getVersion(uuid);
        await recordMutation(
          op: 'delete',
          itemId: uuid,
          baseVersion: baseVersion,
        );
        await SyncVersionStore.instance.setVersion(uuid, baseVersion + 1);
      } else {
        if (!VaultService.instance.isUnlocked()) return;
        final folders = await VaultService.instance.listFolders();
        final folder = folders.cast<rust.Folder?>().firstWhere(
          (f) => f?.uuid == uuid,
          orElse: () => null,
        );
        if (folder == null) return;
        final folderPayload = {
          'item_type': 'folder',
          'uuid': folder.uuid,
          'name': folder.name,
          'parent_uuid': folder.parentUuid,
          'favorite': folder.favorite,
          'created_at': folder.createdAt,
          'updated_at': folder.updatedAt,
        };
        final baseVersion = SyncVersionStore.instance.getVersion(uuid);
        final nextVersion = baseVersion + 1;
        final jsonBytes = utf8.encode(jsonEncode(folderPayload));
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
    } catch (e) {
      debugPrint('[SyncEngine] Error enqueuing folder mutation for $uuid: $e');
    }
  }
}
