import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants/settings_store.dart';
import '../../core/errors/vault_errors.dart';
import '../../core/rust_api.dart' as rust;
import '../../core/rust/errors.dart' as rust_errors;
import '../../core/rust/frb_generated.dart';
import '../../core/utils/perf_log.dart';
import '../../services/vault_service.dart';
import 'android_background_sync.dart';
import 'sync_client.dart';
import 'sync_live_events.dart';
import 'sync_conflict_service.dart';
import 'sync_crypto.dart';
import 'sync_duplicate_cleanup.dart';
import 'sync_folder_dedup.dart';
import 'sync_outbox.dart';
import 'sync_protocol_error.dart';
import 'sync_rotation.dart';
import 'sync_version_store.dart';

part 'sync_attachment_sync.dart';
part 'sync_device_enrollment.dart';
part 'sync_local_repair.dart';
part 'sync_pull_coordinator.dart';
part 'sync_push_coordinator.dart';
part 'sync_run.dart';
part 'sync_scheduler.dart';
part 'sync_seed.dart';

enum SyncState { idle, syncing, offline, error }

enum _ConflictOutcome { handled, deferred, reconcileFromServer }

class SyncEngine {
  static final SyncEngine instance = SyncEngine._();
  SyncEngine._() : _client = SyncClient(), _liveAllowed = true;

  @visibleForTesting
  SyncEngine.forTesting(SyncClient client, {bool liveEvents = false})
    : _client = client,
      _liveAllowed = liveEvents;

  /// Off in tests unless asked for: a live connection needs a real server.
  final bool _liveAllowed;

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
  final ValueNotifier<bool> localVaultWipedNotifier = ValueNotifier<bool>(
    false,
  );

  void _setSyncError(String reason) {
    lastErrorNotifier.value = reason;
    perfLog('sync.error: $reason');
    stateNotifier.value = SyncState.error;
  }

  /// Incremented whenever the vault changes outside the UI: remote mutations
  /// pulled and merged, or a write from the `nxp` command (`nxp import`).
  /// Open screens reload their lists on it.
  final ValueNotifier<int> syncRevisionNotifier = ValueNotifier<int>(0);
  final ValueNotifier<String> progressNotifier = ValueNotifier<String>('idle');

  void _setProgress(String stage, {int? completed, int? total}) {
    SettingsStore.syncProgressStage = stage;
    if (stage == 'seed' && completed != null) {
      SettingsStore.syncSeedProgress = completed;
      if (total != null) SettingsStore.syncSeedTotal = total;
    } else if (stage == 'pull' && completed != null) {
      SettingsStore.syncPullProgress = completed;
      if (total != null) SettingsStore.syncPullTotal = total;
    }
    progressNotifier.value = stage;
  }

  bool _isBusy = false;
  bool _isExecutingPull = false;
  bool _needsPullReconcile = false;
  bool _forceFullSnapshot = false;
  bool _localDuplicateCleanupDone = false;
  bool _localUnsyncedReconcileDone = false;
  bool _folderDedupDone = false;
  int _suppressLocalEnqueueCount = 0;

  Set<String> _serverCapabilities = const <String>{};

  bool get _serverSupportsDigest =>
      _serverCapabilities.contains(SyncCapabilities.checkpointDigestV1);

  void _applyServerMetadata(SyncServerMetadata metadata) {
    _serverCapabilities = metadata.capabilities;
  }

  /// Runs [action] without enqueuing sync mutations for local vault writes.
  /// Conflict copies use this so they stay local-only in v1. The vault's own
  /// saves record themselves in Rust, so Rust is held off too
  /// (`sync_local_suppress_begin`; the hold lapses by itself after ten
  /// minutes if this never ends).
  Future<T> runWithoutLocalEnqueue<T>(Future<T> Function() action) async {
    _suppressLocalEnqueueCount++;
    final hold = RustLib.instance.initialized
        ? await rust.syncLocalSuppressBegin()
        : null;
    try {
      return await action();
    } finally {
      _suppressLocalEnqueueCount--;
      if (hold != null) await rust.syncLocalSuppressEnd(token: hold);
    }
  }

  /// After a vault save, which Rust records for upload itself
  /// (`api/sync_local.rs`): pick up the new outbox row and push soon.
  Future<void> localWriteRecorded() async {
    if (!SettingsStore.syncEnabled) return;
    try {
      await _outbox.reload();
    } catch (e) {
      debugPrint('[SyncEngine] Outbox reload after a save failed: $e');
    }
    notifyLocalChange();
  }

  int _attachmentUploadCount = 0;
  int _attachmentDownloadCount = 0;
  int _attachmentBytesUploaded = 0;
  int _attachmentBytesDownloaded = 0;
  Timer? _debounceTimer;
  Timer? _periodicTimer;
  Timer? _liveDebounce;
  bool _inForeground = true;
  bool _syncRequestedWhileBusy = false;

  late final SyncRotation _rotation = SyncRotation(_client);
  DateTime? _lastRotationCheck;
  Timer? _rotationHeartbeat;
  bool _rotating = false;

  /// Whether this device is rotating the sync key right now (for the UI).
  bool get isRotatingKey => _rotating;

  /// Rotates the account's sync key from this device: starts the rotation,
  /// re-encrypts every synced item (live and in Recently Deleted, records
  /// and folders) under the new key, and completes it. [onProgress] gets
  /// short status lines for the UI. Safe to run again after a failure: it
  /// resumes a rotation this device holds the key for.
  Future<void> rotateSyncKey({
    String mode = 'routine',
    void Function(String status)? onProgress,
  }) async {
    if (_rotating) return;
    if (!SettingsStore.syncEnabled || !VaultService.instance.isUnlocked()) {
      throw StateError('Unlock the vault with sync on to rotate the key.');
    }
    _rotating = true;
    try {
      onProgress?.call('Syncing first');
      await triggerSync(silent: false);
      if (stateNotifier.value == SyncState.error) {
        throw StateError(lastErrorNotifier.value ?? 'Sync failed.');
      }

      if (SyncCrypto.pendingKeyVersion == null) {
        onProgress?.call('Creating the new key');
        await _rotation.start(mode: mode);
      } else {
        // A rotation already holds a target key here: claim its lease if
        // the owner went away, then carry on with the sweep.
        try {
          await _client.resumeRotation();
        } catch (_) {
          // Already the owner, or the lease is still live elsewhere.
        }
      }
      _rotationHeartbeat?.cancel();
      _rotationHeartbeat = Timer.periodic(const Duration(minutes: 5), (_) {
        unawaited(
          _client.heartbeatRotation().catchError((Object e) {
            debugPrint('[SyncEngine] Rotation heartbeat failed: $e');
            return <String, dynamic>{};
          }),
        );
      });

      onProgress?.call('Re-encrypting items');
      final folders = await VaultService.instance.listFolders();
      final records = await VaultService.instance.listRecords();
      final trashed = await VaultService.instance.listTrashedRecords();
      for (final folder in folders) {
        await enqueueFolderMutation(uuid: folder.uuid, isDeleted: false);
      }
      for (final record in [...records, ...trashed]) {
        await enqueueLocalMutation(uuid: record.uuid, isDeleted: false);
      }

      for (var attempt = 1; ; attempt++) {
        onProgress?.call('Uploading');
        await triggerSync(silent: false);
        if (stateNotifier.value == SyncState.error) {
          throw StateError(lastErrorNotifier.value ?? 'Sync failed.');
        }
        try {
          onProgress?.call('Finishing');
          await _client.completeRotation();
          break;
        } on SyncProtocolError catch (e) {
          // A conflict means items remain under the old key (an edit raced
          // the sweep); sync again and retry a few times.
          if (e.code != SyncErrorCode.conflict || attempt >= 3) rethrow;
        }
      }
      await _rotation.promotePending();
      _lastRotationCheck = DateTime.now();
      onProgress?.call('Done');
    } finally {
      _rotationHeartbeat?.cancel();
      _rotationHeartbeat = null;
      _rotating = false;
    }
  }

  /// Set when the account key was rotated by another device (see
  /// [SyncKeyRotatedError]); cleared by re-pairing or turning sync off.
  bool _keyRotatedElsewhere = false;
  int _periodicTicks = 0;

  /// The live connection to the server's event stream (see
  /// [SyncLiveEvents]); open while sync works, the app is in front and the
  /// vault is unlocked.
  late final SyncLiveEvents _live = SyncLiveEvents(
    open: _client.openSyncEvents,
    onEvent: _onLiveEvent,
    onReconnected: () => unawaited(triggerSync(silent: true)),
  );

  /// WorkManager jobs on Android (see [AndroidBackgroundSync]).
  late final AndroidBackgroundSync _background = AndroidBackgroundSync(
    syncNow: _syncForBackgroundJob,
    isAndroid: _liveAllowed ? null : false,
  );

  /// Whether changes from other devices arrive live (for status UI/tests).
  bool get liveEventsConnected => _live.isConnected;

  /// The vault locked: no live connection without the device key in memory.
  void stopLiveEvents() {
    _liveDebounce?.cancel();
    _live.stop();
  }

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  AppLifecycleListener? _lifecycleListener;
  bool _initialized = false;

  SyncState get currentState => stateNotifier.value;

  /// Starts listening to network connectivity restoration and app lifecycle resume events.
  void initialize() {
    if (_initialized) return;
    _initialized = true;

    _background.attach();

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
        _inForeground = false;
        _live.stop();
        // Edits made just before switching apps still reach the server.
        if (SettingsStore.syncEnabled && _outbox.pendingCount > 0) {
          _background.syncSoon();
        }
      },
      onResume: () {
        _inForeground = true;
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

  void dispose() {
    _connectivitySub?.cancel();
    _lifecycleListener?.dispose();
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    _rateLimitTimer?.cancel();
    _rotationHeartbeat?.cancel();
    stopLiveEvents();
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
    if (matchesAnySyncErrorCode(error, const <String>{
      SyncErrorCode.deviceRevoked,
      SyncErrorCode.syncDisabled,
    })) {
      return true;
    }
    // Non-HTTP errors from the Rust bridge still carry plain text.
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
    _keyRotatedElsewhere = false;
    stopLiveEvents();
    SettingsStore.syncEnabled = false;
    SettingsStore.syncRegisteredOnServer = false;
    SettingsStore.syncSeedState = SyncSeedState.needed;
    SettingsStore.syncSeedProgress = 0;
    SettingsStore.syncSeedTotal = 0;
    SettingsStore.syncPullProgress = 0;
    SettingsStore.syncPullTotal = 0;
    SettingsStore.syncPullContinuationToken = '';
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
    SettingsStore.syncSeedState = SyncSeedState.needed;
    SettingsStore.syncSeedProgress = 0;
    SettingsStore.syncSeedTotal = 0;
    SettingsStore.syncPullProgress = 0;
    SettingsStore.syncPullTotal = 0;
    SettingsStore.syncPullContinuationToken = '';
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

  DateTime? _lastDeviceReEnrollmentAttempt;

  /// Self-heals duplicate sibling folders (same normalized name and parent),
  /// deterministically merging them into a single canonical folder across all
  /// synced devices.
  ///
  /// Records and child folders are re-parented to the canonical winner *before*
  /// duplicate folders are deleted (so `delete_folder` never trashes live
  /// records). Synced duplicates (`version > 0`) enqueue signed folder
  /// tombstones so every paired device converges cleanly.
  Future<int> deduplicateFolders({bool force = false}) =>
      _deduplicateFolders(force: force);

  /// Trigger a background sync cycle.
  ///
  /// Safe to call frequently; debounces rapid triggers and ignores calls
  /// if sync is disabled or if a cycle is already actively in-flight.
  /// [silent] keeps background checks unobtrusive: no syncing spinner unless
  /// the user explicitly requested sync. Errors/offline are still surfaced.
  Future<void> triggerSync({bool silent = true}) =>
      _triggerSync(silent: silent);

  Timer? _rateLimitTimer;

  /// Debounced trigger for local changes (e.g. user created or edited a record).
  void notifyLocalChange() {
    if (!SettingsStore.syncEnabled) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 1500), () {
      unawaited(triggerSync(silent: true));
    });
  }

  /// Marks local unsynced items for reconciliation on the next sync cycle
  /// (for example after a bulk vault import) and schedules a debounced sync.
  void requestLocalReconcile() {
    _localUnsyncedReconcileDone = false;
    _folderDedupDone = false;
    notifyLocalChange();
  }

  /// Reads all local vault records and enqueues them into [SyncOutbox] encrypted with K_1.

  Future<int> seedOutboxFromVault() => _seedOutboxFromVault();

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
    // Only suppress re-enqueuing remote operations during pull phase,
    // conflict copies, and intentional local-only vault writes.
    if (!SettingsStore.syncEnabled ||
        _isExecutingPull ||
        _suppressLocalEnqueueCount > 0 ||
        SyncConflictStore.instance.isConflictCopy(uuid)) {
      return;
    }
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
        await _recordLocalPut(uuid);
      }
    } catch (e) {
      debugPrint('[SyncEngine] Error enqueuing local mutation for $uuid: $e');
    }
  }

  /// Test seam for [_recordLocalPut]: the real one needs the Rust vault.
  @visibleForTesting
  Future<bool> Function(String itemId)? localPutRecorderOverride;

  /// A local create or edit of a record or folder, recorded by Rust: it reads
  /// the version, encrypts under the session's sync key and writes the
  /// outbox row (`api/sync_local.rs`). Rust answers `false` when its copy of
  /// the sync setting is off; since Dart's says on, that copy is stale (the
  /// first unlock after an update), so it is written again and tried once more.
  Future<void> _recordLocalPut(String uuid) async {
    final record =
        localPutRecorderOverride ??
        (String id) => rust.syncRecordLocalPut(itemId: id);
    var recorded = await record(uuid);
    if (!recorded && localPutRecorderOverride == null) {
      await SettingsStore.publishLocalSyncConfig();
      recorded = await record(uuid);
    }
    if (!recorded) return;
    await _outbox.reload();
    notifyLocalChange();
  }

  /// Safely enqueues a user-initiated local folder creation, update, or deletion.
  Future<void> enqueueFolderMutation({
    required String uuid,
    required bool isDeleted,
  }) async {
    if (!SettingsStore.syncEnabled ||
        _isExecutingPull ||
        _suppressLocalEnqueueCount > 0 ||
        SyncConflictStore.instance.isConflictCopy(uuid)) {
      return;
    }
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
        await _recordLocalPut(uuid);
      }
    } catch (e) {
      debugPrint('[SyncEngine] Error enqueuing folder mutation for $uuid: $e');
    }
  }
}
