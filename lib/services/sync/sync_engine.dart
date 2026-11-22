import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants/settings_store.dart';
import '../../core/errors/vault_errors.dart';
import '../../core/rust/api/core.dart' as rust;
import '../../core/utils/perf_log.dart';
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

/// Server accepts up to 1000 changes per pull page. Large pages keep the
/// ~500-item vault to a handful of round trips instead of dozens.
const int _pullPageSize = 1000;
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

  /// Short, secret-free diagnostic reason for the latest [SyncState.error].
  final ValueNotifier<String?> lastErrorNotifier = ValueNotifier<String?>(null);

  /// Fires `true` when this device has wiped its local vault (e.g. after being
  /// revoked/rejected by the server or opting out as a non-last synced device)
  /// so the root app resets cleanly to the onboarding/setup screen.
  final ValueNotifier<bool> localVaultWipedNotifier = ValueNotifier<bool>(false);

  void _setSyncError(String reason) {
    lastErrorNotifier.value = reason;
    perfLog('sync.error: $reason');
    stateNotifier.value = SyncState.error;
  }

  /// Acknowledges a pulled page before its watermark is allowed to advance.
  ///
  /// A failed ACK must never be swallowed: otherwise the client advances past a
  /// page the server still considers unacknowledged, and the next pull is
  /// rejected as an `invalid_input` checkpoint mismatch. Transient failures are
  /// retried in place so no manual "Sync Now" or re-pairing is required.
  Future<void> _acknowledgePullPage(PullPageResponse page) async {
    const maxAttempts = 3;
    Object? lastError;

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        await _client.ackChanges(
          syncSessionId: page.syncSessionId,
          terminalSeq: page.pageCursor,
          pageReceipt: page.pageReceipt,
        );
        return;
      } catch (e) {
        lastError = e;
        if (isDeviceRevokedOrUnauthorized(e)) rethrow;
        if (e is HttpException &&
            (e.message.contains('invalid_input') ||
                e.message.contains('resync_required'))) {
          rethrow;
        }
        if (attempt == maxAttempts) break;
        debugPrint(
          '[SyncEngine] ACK attempt $attempt/$maxAttempts failed ($e); retrying before advancing watermark.',
        );
        perfLog('sync.ack: retry $attempt/$maxAttempts (${e.runtimeType})');
        await Future<void>.delayed(Duration(milliseconds: 150 * attempt));
      }
    }

    throw lastError ?? StateError('Pull page ACK failed without an error');
  }

  /// Notifier incremented whenever remote mutations are pulled and merged into local vault.
  final ValueNotifier<int> syncRevisionNotifier = ValueNotifier<int>(0);

  bool _isBusy = false;
  bool _isExecutingPull = false;
  bool _needsPullReconcile = false;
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
  /// Handles a revoked/rejected device session or a non-last device opting out
  /// of sync: clears all sync credentials, optionally wipes the local vault
  /// database, and notifies the root app to reset to the setup screen.
  Future<void> handleDeviceRevoked({bool wipeLocalVault = true}) async {
    _debounceTimer?.cancel();
    SettingsStore.syncEnabled = false;
    SettingsStore.syncRegisteredOnServer = false;
    SettingsStore.syncInitialSeeded = false;
    SettingsStore.syncWatermarkSeq = 0;
    SettingsStore.syncDeviceId = '';
    SettingsStore.syncAccountId = '';
    try {
      await SettingsStore.setSyncDevicePrivateKeySecure('');
    } catch (_) {}
    try {
      await SettingsStore.setSyncVaultKeySecure('');
    } catch (_) {}
    try {
      await SettingsStore.setSyncIdentityPrivateKeySecure('');
    } catch (_) {}
    try {
      await _outbox.clear();
    } catch (_) {}
    try {
      await SyncVersionStore.instance.clear();
    } catch (_) {}
    SettingsStore.clearSensitiveCaches();
    SyncCrypto.instance.clearMemoryCaches();
    stateNotifier.value = SyncState.error;
    if (wipeLocalVault) {
      try {
        await VaultService.instance.wipeLocalVault();
      } catch (e) {
        debugPrint('[SyncEngine] Failed to wipe local vault on revocation: $e');
      }
      localVaultWipedNotifier.value = true;
    }
  }

  /// Turns off cloud sync on the last/only remaining device in the sync chain
  /// while keeping the local vault and records completely intact.
  Future<void> disableSyncKeepLocalVault() async {
    _debounceTimer?.cancel();
    SettingsStore.syncEnabled = false;
    SettingsStore.syncRegisteredOnServer = false;
    SettingsStore.syncInitialSeeded = false;
    SettingsStore.syncWatermarkSeq = 0;
    SettingsStore.syncDeviceId = '';
    try {
      await SettingsStore.setSyncDevicePrivateKeySecure('');
    } catch (_) {}
    try {
      await _outbox.clear();
    } catch (_) {}
    try {
      await SyncVersionStore.instance.clear();
    } catch (_) {}
    SyncCrypto.instance.clearMemoryCaches();
    lastErrorNotifier.value = null;
    stateNotifier.value = SyncState.idle;
  }

  /// True for auth failures that can be repaired by rotating the per-device
  /// session key with the account identity key. The sync server returns
  /// `invalid_signature` (HTTP 401) when it no longer recognizes this device
  /// key. Explicit revocations and `sync_disabled` are deliberately excluded:
  /// those are permanent remote wipe signals and must never be silently undone.
  /// Generic gateway 401s are also excluded so a proxy blip cannot create
  /// unnecessary device registrations.
  static bool _isRecoverableAuthError(Object error) {
    if (isDeviceRevokedOrUnauthorized(error)) return false;
    return error.toString().contains('invalid_signature');
  }

  String _localDeviceLabel() {
    if (Platform.isAndroid) return 'Android Phone';
    if (Platform.isIOS) return 'iPhone';
    if (Platform.isMacOS) return 'NexxPass macOS';
    return 'NexxPass Device';
  }

  DateTime? _lastDeviceReEnrollmentAttempt;

  /// Repairs a device-session key mismatch in place using the account identity
  /// key, without touching the vault key, recovery material, or local data.
  ///
  /// The server rejects requests signed by a stale/unknown device key with a
  /// generic 401/invalid_signature. Rotating only the device session and
  /// re-enrolling it lets paired devices continue syncing automatically.
  Future<bool> _attemptDeviceReEnrollment() async {
    if (!SettingsStore.syncRegisteredOnServer ||
        SettingsStore.syncIdentityPrivateKey.isEmpty) {
      return false;
    }
    final now = DateTime.now();
    final previousAttempt = _lastDeviceReEnrollmentAttempt;
    if (previousAttempt != null &&
        now.difference(previousAttempt) < const Duration(seconds: 30)) {
      return false;
    }
    _lastDeviceReEnrollmentAttempt = now;

    final previousDeviceId = SettingsStore.syncDeviceId;
    final previousDeviceKey = SettingsStore.syncDevicePrivateKey;
    try {
      await SyncCrypto.instance.generateNewDeviceSession();
      await _client.registerDevice(
        deviceId: SyncCrypto.instance.deviceId,
        deviceEd25519Pub: await SyncCrypto.instance.devicePublicKeyBase64Url,
        deviceX25519Pub:
            await SyncCrypto.instance.deviceX25519PublicKeyBase64Url,
        deviceLabel: _localDeviceLabel(),
      );
      // Best-effort revoke the replaced device session so it doesn't linger
      // in the active device quota or pin the server's replication floor.
      if (previousDeviceId.isNotEmpty &&
          previousDeviceId != SyncCrypto.instance.deviceId) {
        try {
          await _client.revokeDevice(previousDeviceId);
        } catch (revokeErr) {
          debugPrint(
            '[SyncEngine] Could not revoke replaced device $previousDeviceId: $revokeErr',
          );
        }
      }
      // A freshly enrolled device starts at checkpoint 0 on the server.
      SettingsStore.syncWatermarkSeq = 0;
      debugPrint(
        '[SyncEngine] Device session refreshed automatically; resyncing from server snapshot.',
      );
      perfLog('sync.recovery: device session re-enrolled');
      return true;
    } catch (e) {
      debugPrint('[SyncEngine] Automatic device re-enrollment failed: $e');
      if (previousDeviceId.isNotEmpty && previousDeviceKey.isNotEmpty) {
        SettingsStore.syncDeviceId = previousDeviceId;
        await SettingsStore.setSyncDevicePrivateKeySecure(previousDeviceKey);
      }
      SyncCrypto.instance.clearMemoryCaches();
      return false;
    }
  }

  /// Trigger a background sync cycle.
  ///
  /// Safe to call frequently; debounces rapid triggers and ignores calls
  /// if sync is disabled or if a cycle is already actively in-flight.
  /// [silent] keeps background checks unobtrusive: no syncing spinner unless
  /// the user explicitly requested sync. Errors/offline are still surfaced.
  Future<void> triggerSync({bool silent = true}) async {
    if (!SettingsStore.syncEnabled) {
      stateNotifier.value = SyncState.idle;
      return;
    }

    // Sync private keys live inside the encrypted vault and are loaded on
    // unlock. Running sync before unlock would cause SyncCrypto.init() to
    // generate a throwaway key and fail to persist it into the locked vault.
    if (!VaultService.instance.isUnlocked() &&
        SettingsStore.syncIdentityPrivateKey.isEmpty) {
      debugPrint(
        '[SyncEngine] Vault is locked and sync keys are not loaded; deferring sync until unlock.',
      );
      stateNotifier.value = SyncState.idle;
      return;
    }

    if (_isBusy) {
      if (!silent) stateNotifier.value = SyncState.syncing;
      return;
    }
    _isBusy = true;
    lastErrorNotifier.value = null;
    if (!silent) stateNotifier.value = SyncState.syncing;
    var retriedAfterDeviceReEnrollment = false;

    try {
      while (true) {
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
                  await _client.registerDevice(
                    deviceId: SyncCrypto.instance.deviceId,
                    deviceEd25519Pub: devEdPub,
                    deviceX25519Pub: devXPub,
                    deviceLabel: _localDeviceLabel(),
                  );
                  debugPrint(
                    '[SyncEngine] Device enrolled successfully via identity key.',
                  );
                } on HttpException catch (devErr) {
                  if (devErr.message.contains('409') ||
                      devErr.message.contains('exists')) {
                    debugPrint(
                      '[SyncEngine] Device already enrolled on server.',
                    );
                  } else {
                    debugPrint(
                      '[SyncEngine] Device registration error: $devErr',
                    );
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
              debugPrint(
                '[SyncEngine] Check local records for seeding error: $e',
              );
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
          final pullResult = await _executePullPhase();
          var pulledCount = pullResult.imported + pullResult.tombstones;
          if (stateNotifier.value == SyncState.error ||
              stateNotifier.value == SyncState.offline) {
            debugPrint(
              '[SyncEngine] Pull phase aborted or failed (state: ${stateNotifier.value}). Halting sync cycle without clobbering error.',
            );
            return;
          }
          if (!silent && pulledCount > 0) {
            stateNotifier.value = SyncState.syncing;
          }
          debugPrint(
            '[SyncEngine] PULL phase complete ($pulledCount items applied).',
          );

          // 3. PUSH PHASE: Flush local outbox mutations to server
          debugPrint('[SyncEngine] Starting PUSH phase...');
          var hasPendingPush = (await _outbox.getPending()).isNotEmpty;
          if (!silent && hasPendingPush) {
            stateNotifier.value = SyncState.syncing;
          }
          var pushCompleted = await _executePushPhase();
          if (!pushCompleted &&
              _needsPullReconcile &&
              stateNotifier.value != SyncState.offline) {
            // An older server returned base_version_conflict without `version`;
            // run one immediate pull-from-0 + push pass to self-heal in place.
            _needsPullReconcile = false;
            if (!silent) stateNotifier.value = SyncState.syncing;
            perfLog(
              'sync.reconcile: running pull+push recovery after version conflict',
            );
            final recoveryPull = await _executePullPhase();
            pulledCount += recoveryPull.imported + recoveryPull.tombstones;
            if (stateNotifier.value == SyncState.error ||
                stateNotifier.value == SyncState.offline) {
              return;
            }
            pushCompleted = await _executePushPhase();
          }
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

          SettingsStore.syncLastSyncedAt =
              DateTime.now().millisecondsSinceEpoch;
          stateNotifier.value = SyncState.idle;
          lastErrorNotifier.value = null;

          if (pulledCount > 0) {
            syncRevisionNotifier.value++;
          }

          debugPrint('[SyncEngine] Sync cycle completed successfully.');
          return;
        } on SocketException catch (e) {
          debugPrint('[SyncEngine] Offline / network unreachable: $e');
          stateNotifier.value = SyncState.offline;
          return;
        } on TimeoutException catch (e) {
          debugPrint('[SyncEngine] Network request timed out: $e');
          stateNotifier.value = SyncState.offline;
          return;
        } on HandshakeException catch (e) {
          debugPrint('[SyncEngine] TLS/SSL handshake dropped: $e');
          stateNotifier.value = SyncState.offline;
          return;
        } on TlsException catch (e) {
          debugPrint('[SyncEngine] TLS connection interrupted: $e');
          stateNotifier.value = SyncState.offline;
          return;
        } on HttpException catch (e) {
          debugPrint('[SyncEngine] HTTP error: $e');
          if (isDeviceRevokedOrUnauthorized(e)) {
            await handleDeviceRevoked();
            lastErrorNotifier.value = 'Device session revoked';
            return;
          }
          if (!retriedAfterDeviceReEnrollment &&
              _isRecoverableAuthError(e) &&
              await _attemptDeviceReEnrollment()) {
            retriedAfterDeviceReEnrollment = true;
            stateNotifier.value = SyncState.syncing;
            debugPrint(
              '[SyncEngine] Retrying sync with refreshed device session.',
            );
            continue;
          }
          _setSyncError('Server error (${e.message})');
          return;
        } catch (e, st) {
          debugPrint('[SyncEngine] Unexpected error: $e\n$st');
          _setSyncError('${e.runtimeType}: $e');
          return;
        }
      }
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
      final folders = await VaultService.instance.listFolders();
      final records = await VaultService.instance.listRecords();

      if (folders.isEmpty && records.isEmpty) {
        return 0;
      }

      final mutations = <SyncMutation>[];
      final initialVersions = <String, int>{};

      // Seed folders BEFORE records so newly paired devices receive the real
      // folder UUIDs first instead of inventing a local fallback "Personal"
      // folder and triggering folder/record conflicts back to the source.
      for (final folder in folders) {
        final uuid = folder.uuid;
        if (uuid.isEmpty) continue;
        final folderPayload = {
          'item_type': 'folder',
          'uuid': folder.uuid,
          'name': folder.name,
          'parent_uuid': folder.parentUuid,
          'favorite': folder.favorite,
          'created_at': folder.createdAt,
          'updated_at': folder.updatedAt,
        };
        final blob = await SyncCrypto.instance.encryptItemBlob(
          jsonBytes: utf8.encode(jsonEncode(folderPayload)),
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
      }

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

      debugPrint(
        '[SyncEngine] Enqueued ${mutations.length} local records/folders into sync outbox.',
      );
      return mutations.length;
    } catch (e, st) {
      debugPrint('[SyncEngine] Failed to seed outbox from vault: $e\n$st');
      rethrow;
    }
  }

  /// Reads the server's authoritative checkpoint for this device so a stale
  /// local watermark can be reconciled without forcing a full resnapshot.
  Future<int?> _serverAcknowledgedCheckpoint() async {
    try {
      final deviceId = SettingsStore.syncDeviceId;
      for (final device in await _client.listDevices()) {
        if (device.deviceId == deviceId && !device.isRevoked) {
          return device.lastSeenSeq;
        }
      }
    } catch (e) {
      debugPrint(
        '[SyncEngine] Could not read authoritative sync checkpoint: $e',
      );
    }
    return null;
  }

  Future<({int imported, int tombstones})> _executePullPhase() async {
    int totalImported = 0;
    int appliedTombstones = 0;
    String? continuationToken;
    var pagesPulled = 0;
    var lastPageCursor = -1;
    String? lastContinuationToken;

    while (true) {
      pagesPulled++;
      if (pagesPulled > 500) {
        _setSyncError('Pull exceeded page limit; will retry later');
        break;
      }
      final currentWatermark = continuationToken == null
          ? SettingsStore.syncWatermarkSeq
          : 0;
      PullPageResponse page;
      try {
        page = await _client.pullChanges(
          checkpoint: currentWatermark,
          pageSize: _pullPageSize,
          continuationToken: continuationToken,
        );
      } on HttpException catch (e) {
        if (isDeviceRevokedOrUnauthorized(e)) {
          // Handled once by triggerSync so revocation cannot be silently
          // re-enrolled and so the error state is set consistently.
          rethrow;
        } else if (continuationToken == null &&
            SettingsStore.syncWatermarkSeq != 0 &&
            (e.message.contains('invalid_input') ||
                e.message.contains('resync_required'))) {
          final authoritative = await _serverAcknowledgedCheckpoint();
          if (authoritative != null &&
              authoritative > 0 &&
              authoritative != currentWatermark) {
            debugPrint(
              '[SyncEngine] Watermark mismatch ($currentWatermark). Reconciling to server checkpoint $authoritative.',
            );
            SettingsStore.syncWatermarkSeq = authoritative;
            try {
              page = await _client.pullChanges(
                checkpoint: authoritative,
                pageSize: _pullPageSize,
              );
            } on HttpException catch (retryError) {
              if (isDeviceRevokedOrUnauthorized(retryError)) rethrow;
              if (!retryError.message.contains('invalid_input') &&
                  !retryError.message.contains('resync_required')) {
                rethrow;
              }
              debugPrint(
                '[SyncEngine] Server checkpoint $authoritative is also stale. Falling back to a full snapshot.',
              );
              SettingsStore.syncWatermarkSeq = 0;
              page = await _client.pullChanges(
                checkpoint: 0,
                pageSize: _pullPageSize,
              );
            }
          } else {
            debugPrint(
              '[SyncEngine] Watermark mismatch ($currentWatermark). Resetting checkpoint to 0 for full reconciliation.',
            );
            SettingsStore.syncWatermarkSeq = 0;
            page = await _client.pullChanges(
              checkpoint: 0,
              pageSize: _pullPageSize,
            );
          }
        } else {
          rethrow;
        }
      }

      // Rollback protection: reject highWatermark decreasing
      if (page.highWatermark < SettingsStore.syncWatermarkSeq) {
        debugPrint(
          '[SyncEngine] Server high_watermark rollback detected: ${page.highWatermark} < ${SettingsStore.syncWatermarkSeq}. Halting pull.',
        );
        _setSyncError(
          'Watermark rollback (${page.highWatermark} < ${SettingsStore.syncWatermarkSeq})',
        );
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
          final hasPendingPut = pendingLocalMutations.any(
            (m) => m.itemId == item.itemId && m.op == 'put',
          );
          if (item.version < storedVer && !hasPendingPut) {
            debugPrint(
              '[SyncEngine] Per-item rollback detected for ${item.itemId}: incoming ${item.version} < stored $storedVer. Rejecting page.',
            );
            lastErrorNotifier.value =
                'Version rollback (${item.version} < $storedVer)';
            perfLog(
              'sync.error: per-item rollback (incoming=${item.version} < stored=$storedVer)',
            );
            pageErrorOccurred = true;
            break;
          }

          // Skip items whose exact version we already hold locally (e.g. our
          // own just-pushed items echoed back before the pull watermark catches
          // up, or a tombstone that was applied before an ACK retry). Without
          // this check, the source device re-imports all of its own records and
          // triggers false conflicts against pending local edits.
          if (storedVer > 0 && item.version == storedVer) {
            continue;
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
              final reason = proof == null
                  ? 'Unverified tombstone (missing proof from server)'
                  : 'Unverified tombstone (identity key mismatch — re-pair device)';
              debugPrint(
                '[SyncEngine] $reason for ${item.itemId} (v${item.version}); preserving local data and halting sync without acknowledging this page.',
              );
              lastErrorNotifier.value = reason;
              perfLog(
                'sync.error: unverified tombstone (${proof == null ? "missing_proof" : "invalid_signature"})',
              );
              pageErrorOccurred = true;
              break;
            }
            try {
              cachedFolderUuids ??= (await VaultService.instance.listFolders())
                  .map((f) => f.uuid)
                  .toSet();
              if (cachedFolderUuids.remove(item.itemId)) {
                try {
                  await VaultService.instance.deleteFolder(item.itemId);
                } on FolderNotFoundError catch (_) {
                  // Double-check the record store before treating as already absent.
                  try {
                    await VaultService.instance.deleteRecord(item.itemId);
                  } on RecordNotFoundError catch (_) {
                    debugPrint(
                      '[SyncEngine] Tombstone ${item.itemId} already applied; absent from both folder and record stores.',
                    );
                  }
                }
              } else {
                try {
                  await VaultService.instance.deleteRecord(item.itemId);
                } on RecordNotFoundError catch (_) {
                  // Double-check the folder store in case the folder was created
                  // after cachedFolderUuids was populated.
                  try {
                    await VaultService.instance.deleteFolder(item.itemId);
                    cachedFolderUuids.remove(item.itemId);
                  } on FolderNotFoundError catch (_) {
                    debugPrint(
                      '[SyncEngine] Tombstone ${item.itemId} already applied; absent from both record and folder stores.',
                    );
                  }
                }
              }
            } catch (e) {
              lastErrorNotifier.value =
                  'Delete apply failed (${e.runtimeType})';
              debugPrint(
                '[SyncEngine] Error deleting record/folder ${item.itemId}: $e',
              );
              perfLog('sync.error: delete apply failed (${e.runtimeType})');
              pageErrorOccurred = true;
              break;
            }
            versionUpdates[item.itemId] = item.version;
            appliedTombstones++;
          } else if (item.blob != null && item.blob!.isNotEmpty) {
            try {
              final conflictingMutation = pendingLocalMutations
                  .cast<SyncMutation?>()
                  .firstWhere(
                    (m) => m?.itemId == item.itemId,
                    orElse: () => null,
                  );

              var skipRemoteOverride = false;
              if (conflictingMutation != null) {
                // Last-Write-Wins (newer overrides) — no conflict prompts or
                // duplicate "(Conflicted Copy)" forks.
                try {
                  final remoteUpdatedMs =
                      DateTime.tryParse(item.updatedAt)
                          ?.millisecondsSinceEpoch ??
                      0;
                  int localUpdatedMs = 0;
                  try {
                    final localRecord = await VaultService.instance.getRecord(
                      item.itemId,
                    );
                    localUpdatedMs = localRecord.updatedAt * 1000;
                  } catch (_) {
                    // Folder or missing local record: let remote win cleanly.
                  }

                  if (localUpdatedMs > remoteUpdatedMs + 1000 &&
                      conflictingMutation.op == 'put') {
                    // Local edit is strictly newer: rebase the pending local
                    // mutation onto `item.version` and keep local data so the
                    // push phase cleanly publishes the newer edit.
                    final rebasedBlob = await SyncCrypto.instance
                        .encryptRecordBlob(
                          itemId: item.itemId,
                          newItemVersion: item.version + 1,
                          keyVersion: 1,
                        );
                    await _outbox.acknowledge([
                      conflictingMutation.operationId,
                    ]);
                    await _outbox.enqueue(
                      op: 'put',
                      itemId: item.itemId,
                      baseVersion: item.version,
                      keyVersion: 1,
                      blob: rebasedBlob,
                    );
                    versionUpdates[item.itemId] = item.version;
                    skipRemoteOverride = true;
                  } else {
                    // Remote is newer (or equal): drop stale local mutation
                    // and let the incoming remote version override cleanly.
                    await _outbox.acknowledge([
                      conflictingMutation.operationId,
                    ]);
                  }
                } catch (lwwErr) {
                  debugPrint(
                    '[SyncEngine] LWW resolution fallback to remote for ${item.itemId}: $lwwErr',
                  );
                  await _outbox.acknowledge([conflictingMutation.operationId]);
                }
              }

              if (!skipRemoteOverride) {
                incomingItems.add(
                  rust.SyncPullItem(
                    itemId: item.itemId,
                    version: item.version,
                    keyVersion: item.keyVersion ?? 1,
                    blob: item.blob!,
                  ),
                );
                versionUpdates[item.itemId] = item.version;
              }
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
            Map<String, int>? localAttachmentCounts;
            final recordsNeedingAttachmentWork = importedRecords.where((
              record,
            ) {
              if (record.attachments.isNotEmpty) return true;
              return false;
            }).toList();
            if (recordsNeedingAttachmentWork.length < importedRecords.length) {
              try {
                localAttachmentCounts = {
                  for (final r in await VaultService.instance.listRecords())
                    r.uuid: r.attachmentCount,
                };
              } catch (_) {}
            }
            for (final record in importedRecords) {
              if (record.attachments.isEmpty &&
                  localAttachmentCounts != null &&
                  (localAttachmentCounts[record.recordId] ?? 0) == 0) {
                continue;
              }
              await _pullRecordAttachments(record.recordId, record.attachments);
            }
          } catch (e) {
            debugPrint(
              '[SyncEngine] Failed to import synced records or attachments: $e',
            );
            lastErrorNotifier.value = 'Import failed (${e.runtimeType})';
            perfLog('sync.error: pull import failed (${e.runtimeType})');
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

      // Fast-path: an incremental cursor check with zero new items and an
      // unchanged watermark needs no second round-trip ACK.
      final isNoOpCursorCheck =
          page.done &&
          page.items.isEmpty &&
          continuationToken == null &&
          SettingsStore.syncWatermarkSeq > 0 &&
          page.highWatermark == SettingsStore.syncWatermarkSeq;

      if (!isNoOpCursorCheck) {
        // A page is only committed after the server confirms receipt. Never
        // swallow an ACK failure: the local watermark must stay at the last
        // server-acknowledged checkpoint so the next pull can replay safely.
        if (page.pageReceipt.isEmpty || page.syncSessionId.isEmpty) {
          _setSyncError('Pull response missing ACK receipt');
          break;
        }
        await _acknowledgePullPage(page);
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

      if (page.pageCursor == lastPageCursor &&
          page.continuationToken == lastContinuationToken) {
        _setSyncError('Pull page cursor did not advance; retrying later');
        break;
      }
      lastPageCursor = page.pageCursor;
      lastContinuationToken = page.continuationToken;
      continuationToken = page.continuationToken;
    }

    if (totalImported > 0 || appliedTombstones > 0) {
      SettingsStore.syncInitialSeeded = true;
    }

    return (imported: totalImported, tombstones: appliedTombstones);
  }

  Future<bool> _executePushPhase() async {
    Map<String, int>? localAttachmentCounts;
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
        localAttachmentCounts ??= {
          for (final record in await VaultService.instance.listRecords())
            record.uuid: record.attachmentCount,
        };
      }

      // Deduplicate by itemId before pushing: NexxPassSync rejects any batch
      // containing two operations for the same item_id with 400 invalid_input.
      // Keep the latest mutation for each itemId and drop superseded older ones.
      final latestByItemId = <String, SyncMutation>{};
      final supersededOpIds = <String>[];
      for (final m in pending) {
        final prev = latestByItemId[m.itemId];
        if (prev != null) {
          supersededOpIds.add(prev.operationId);
        }
        latestByItemId[m.itemId] = m;
      }
      if (supersededOpIds.isNotEmpty) {
        await _outbox.acknowledge(supersededOpIds);
      }

      // Push batch in chunks of up to 100 unique items (matching server MAX_BATCH_OPERATIONS;
      // SyncClient.pushBatch further splits if JSON byte size nears the request limit).
      final batch = latestByItemId.values.take(100).toList();
      final attachmentIdsByRecord = <String, List<String>>{};
      final mutationBaseVersionByRecord = <String, int>{};
      for (final mutation in batch) {
        if (mutation.op == 'put' &&
            (localAttachmentCounts?.containsKey(mutation.itemId) ?? false)) {
          mutationBaseVersionByRecord[mutation.itemId] = mutation.baseVersion;
          final attCount = localAttachmentCounts?[mutation.itemId] ?? 0;
          if (attCount > 0) {
            attachmentIdsByRecord[mutation.itemId] =
                await _uploadRecordAttachments(mutation.itemId);
          } else {
            attachmentIdsByRecord[mutation.itemId] = const <String>[];
          }
        }
      }
      Map<String, dynamic> response;
      try {
        response = await _client.pushBatch(batch);
      } on HttpException catch (e) {
        if (isDeviceRevokedOrUnauthorized(e)) {
          // Handled once by triggerSync so revocation cannot be silently
          // re-enrolled and so the error state is set consistently.
          rethrow;
        } else if (e.message.contains('delete_proof_required')) {
          debugPrint(
            '[SyncEngine] Sync server requires tombstone-proof support. Update this app before syncing deletions.',
          );
          perfLog('sync.error: push delete_proof_required');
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
      final versionConflicts = <(SyncMutation, int?)>[];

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
          } else if (status == 'base_version_conflict' && mut != null) {
            versionConflicts.add((mut, version));
          }
        }
      }

      // If the server confirmed our pushed batch was contiguous with our
      // checkpoint (no other device wrote in between), advance our local
      // watermark immediately so the next pull doesn't echo our own pushes back.
      final newWatermark = (response['new_watermark'] as num?)?.toInt();
      if (newWatermark != null &&
          versionConflicts.isEmpty &&
          newWatermark > SettingsStore.syncWatermarkSeq) {
        SettingsStore.syncWatermarkSeq = newWatermark;
      }

      // Resolve base_version_conflict with Last-Write-Wins auto-rebase so
      // stale baseVersions never permanently wedge the outbox.
      var needsFullPullReconcile = false;
      var rebaseDeferred = false;
      for (final (mut, serverVersion) in versionConflicts) {
        final knownServerVer =
            serverVersion ?? SyncVersionStore.instance.getVersion(mut.itemId);
        if (knownServerVer > mut.baseVersion) {
          try {
            if (mut.op == 'put') {
              String? rebasedBlob;
              if (localAttachmentCounts?.containsKey(mut.itemId) ?? false) {
                rebasedBlob = await SyncCrypto.instance.encryptRecordBlob(
                  itemId: mut.itemId,
                  newItemVersion: knownServerVer + 1,
                  keyVersion: 1,
                );
              } else {
                final folders = await VaultService.instance.listFolders();
                rust.Folder? folder;
                for (final f in folders) {
                  if (f.uuid == mut.itemId) {
                    folder = f;
                    break;
                  }
                }
                if (folder != null) {
                  final folderPayload = {
                    'item_type': 'folder',
                    'uuid': folder.uuid,
                    'name': folder.name,
                    'parent_uuid': folder.parentUuid,
                    'favorite': folder.favorite,
                    'created_at': folder.createdAt,
                    'updated_at': folder.updatedAt,
                  };
                  rebasedBlob = await SyncCrypto.instance.encryptItemBlob(
                    jsonBytes: utf8.encode(jsonEncode(folderPayload)),
                    itemId: mut.itemId,
                    newItemVersion: knownServerVer + 1,
                    keyVersion: 1,
                  );
                }
              }
              if (rebasedBlob != null) {
                await _outbox.enqueue(
                  op: 'put',
                  itemId: mut.itemId,
                  baseVersion: knownServerVer,
                  keyVersion: 1,
                  blob: rebasedBlob,
                );
              }
              batchVersionUpdates[mut.itemId] = knownServerVer;
              appliedIds.add(mut.operationId);
            } else if (mut.op == 'delete') {
              await _outbox.enqueue(
                op: 'delete',
                itemId: mut.itemId,
                baseVersion: knownServerVer,
              );
              batchVersionUpdates[mut.itemId] = knownServerVer;
              appliedIds.add(mut.operationId);
            }
          } catch (e) {
            // Keep the mutation queued and defer to the next automatic cycle
            // instead of surfacing a manual-handling error.
            rebaseDeferred = true;
            debugPrint(
              '[SyncEngine] Failed to rebase conflicted item ${mut.itemId}: $e',
            );
          }
        } else {
          // Older server didn't return `version` on conflict: reconcile from
          // the server's authoritative checkpoint instead of forcing a full
          // snapshot resync.
          needsFullPullReconcile = true;
        }
      }
      if (needsFullPullReconcile) {
        final authoritative = await _serverAcknowledgedCheckpoint();
        if (authoritative != null && authoritative > 0) {
          SettingsStore.syncWatermarkSeq = authoritative;
        }
        _needsPullReconcile = true;
      }

      // Only reconcile attachments on the server when the record either has
      // attachments or is an update (`baseVersion > 0`) that might have
      // removed a previous attachment. Skipping empty initial puts avoids
      // hundreds of sequential HTTPS round-trips during initial vault sync.
      final recordsToReconcile = successfulRecordPuts.where((recordId) {
        final keepIds = attachmentIdsByRecord[recordId]!;
        final baseVer = mutationBaseVersionByRecord[recordId] ?? 0;
        return keepIds.isNotEmpty || baseVer > 0;
      }).toList();
      for (var i = 0; i < recordsToReconcile.length; i += 6) {
        final chunk = recordsToReconcile.sublist(
          i,
          (i + 6).clamp(0, recordsToReconcile.length),
        );
        await Future.wait(
          chunk.map(
            (recordId) => _client.reconcileAttachments(
              recordId: recordId,
              keepIds: attachmentIdsByRecord[recordId]!,
            ),
          ),
        );
      }

      if (batchVersionUpdates.isNotEmpty) {
        await SyncVersionStore.instance.setVersions(batchVersionUpdates);
      }

      if (appliedIds.isNotEmpty) {
        await _outbox.acknowledge(appliedIds);
      } else if (rebaseDeferred) {
        // The local rebase failed transiently. Leave mutations queued for the
        // next automatic cycle; never require the user to press Sync Now.
        debugPrint(
          '[SyncEngine] Deferring ${batch.length} conflicted mutation(s) to the next sync cycle after a transient rebase failure.',
        );
        return false;
      } else {
        // Unacknowledged mutations remain in the outbox — surface an error
        // instead of silently marking the sync cycle "complete".
        debugPrint(
          '[SyncEngine] Push batch returned 0 acknowledged items (${batch.length} still pending); marking sync error.',
        );
        _setSyncError(
          'Push stalled (0/${batch.length} acked, conflicts=${versionConflicts.length})',
        );
        return false;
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
    final crypto = SyncCrypto.instance;
    final accountId = crypto.accountId;
    final syncKey = crypto.getSyncKey(keyVersion: 1);
    final uploadedIds = <String>[];

    // Encrypt sequentially (local SQLite access) and upload in bounded chunks
    // of 2 attachments at a time so peak RAM stays bounded even for records
    // with many large attachments.
    const maxInFlightUploads = 2;
    for (var i = 0; i < manifest.length; i += maxInFlightUploads) {
      final chunkEnd = (i + maxInFlightUploads).clamp(0, manifest.length);
      final preparedChunk = <({String attachmentId, List<int> envelope})>[];
      for (var j = i; j < chunkEnd; j++) {
        final attachment = manifest[j];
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
        preparedChunk.add((attachmentId: attachmentId, envelope: envelope));
      }

      await Future.wait(
        preparedChunk.map(
          (item) => _client.putAttachment(
            recordId: recordId,
            attachmentId: item.attachmentId,
            keyVersion: 1,
            envelope: item.envelope,
          ),
        ),
      );
      uploadedIds.addAll(preparedChunk.map((item) => item.attachmentId));
    }
    return uploadedIds;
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
    final validated =
        <
          ({
            String attachmentId,
            String filename,
            String mime,
            int size,
            int createdAt,
          })
        >[];
    final seen = <String>{};

    for (final value in rawAttachments) {
      final attachmentId = value.attachmentId;
      if (attachmentId.isEmpty) {
        hasLegacyAttachmentIds = true;
        continue;
      }
      final size = value.size.toInt();
      final createdAt = value.createdAt.toInt();
      if (!_canonicalUuid.hasMatch(attachmentId) ||
          !seen.add(attachmentId) ||
          size <= 0 ||
          size > _maxSyncedAttachmentBytes) {
        throw const FormatException('Synced attachment metadata is invalid.');
      }
      validated.add((
        attachmentId: attachmentId,
        filename: value.filename,
        mime: value.mime,
        size: size,
        createdAt: createdAt,
      ));
    }

    // Download and import in small bounded chunks (2 attachments at a time)
    // so peak memory stays bounded even for records with many large attachments
    // while local SQLite writes remain serialized.
    const maxInFlightAttachments = 2;
    for (var i = 0; i < validated.length; i += maxInFlightAttachments) {
      final chunkEnd = (i + maxInFlightAttachments).clamp(0, validated.length);
      final chunk = validated.sublist(i, chunkEnd);
      final chunkResponses = await Future.wait(
        chunk.map(
          (value) => _client.getAttachment(
            recordId: recordId,
            attachmentId: value.attachmentId,
          ),
        ),
      );

      for (var j = 0; j < chunk.length; j++) {
        final value = chunk[j];
        final response = chunkResponses[j];
        if (response['record_id'] != recordId ||
            response['attachment_id'] != value.attachmentId ||
            response['key_version'] is! num ||
            response['blob'] is! String) {
          throw const FormatException(
            'Attachment download response is invalid.',
          );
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
          attachmentId: value.attachmentId,
          accountId: crypto.accountId,
          keyVersion: keyVersion,
          syncKey: crypto.getSyncKey(keyVersion: keyVersion),
          filename: value.filename,
          mime: value.mime,
          size: value.size,
          createdAt: value.createdAt,
          envelope: envelope,
        );
        keepIds.add(value.attachmentId);
      }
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
      }
    } catch (e) {
      debugPrint('[SyncEngine] Error enqueuing folder mutation for $uuid: $e');
    }
  }
}
