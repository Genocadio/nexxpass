import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants/settings_store.dart';
import '../../core/errors/vault_errors.dart';
import '../../core/rust/api/core.dart' as rust;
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

enum SyncState { idle, syncing, offline, error }

enum _ConflictOutcome { handled, deferred, reconcileFromServer }

@visibleForTesting
bool syncConflictPayloadsDiffer(
  String localRecordJson,
  Map<String, dynamic> remoteRecord,
) {
  final localRecord = jsonDecode(localRecordJson) as Map<String, dynamic>;
  return _canonicalConflictPayload(localRecord) !=
      _canonicalConflictPayload(remoteRecord);
}

const Set<String> _conflictVolatileKeys = <String>{
  'aid',
  'created_at',
  'createdAt',
  'updated_at',
  'updatedAt',
  'trashed_at',
  'trashedAt',
};

String _canonicalConflictPayload(Map<String, dynamic> record) {
  Object? normalize(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return <String, Object?>{
        for (final key in keys)
          if (!_conflictVolatileKeys.contains(key)) key: normalize(value[key]),
      };
    }
    if (value is List) {
      return value.map(normalize).toList();
    }
    return value;
  }

  return jsonEncode(normalize(record));
}

/// The Rust pull importer accepts at most 250 items per batch.
const int _pullPageSize = 250;
const int _maxSyncedAttachmentBytes = 10 * 1024 * 1024;
const int _maxSyncedAttachmentEnvelopeBytes =
    _maxSyncedAttachmentBytes + 64 * 1024;
final RegExp _canonicalUuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

@visibleForTesting
String syncImportFailureMessage(Object error) {
  if (error is rust_errors.NexxError_CryptoError) {
    return 'Import failed: ${error.field0}';
  }
  return 'Import failed (${error.runtimeType})';
}

/// Silent background synchronization engine.
///
/// Orchestrates offline-first mutation flushing, incremental pulling,
/// and acknowledgment loops without blocking UI threads.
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

  /// Acknowledges a pulled page before its watermark is allowed to advance.
  ///
  /// A failed ACK must never be swallowed: otherwise the client advances past a
  /// page the server still considers unacknowledged, and the next pull is
  /// rejected as an `invalid_input` checkpoint mismatch. Transient failures are
  /// retried in place so no manual "Sync Now" or re-pairing is required.
  Future<void> _acknowledgePullPage(
    PullPageResponse page, {
    String? checkpointMac,
  }) async {
    const maxAttempts = 3;
    Object? lastError;

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        await _client.ackChanges(
          syncSessionId: page.syncSessionId,
          terminalSeq: page.pageCursor,
          pageReceipt: page.pageReceipt,
          checkpointMac: checkpointMac,
        );
        return;
      } catch (e) {
        lastError = e;
        if (isDeviceRevokedOrUnauthorized(e)) rethrow;
        if (isPullCheckpointResetError(e)) rethrow;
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

  /// Resolves the one-time local-vault seeding decision.
  ///
  /// Fresh devices start in [SyncSeedState.needed] (`0/0` counters), so the
  /// old `progress < total` gate could never ask the server for metadata.
  /// Explicit state also lets an interrupted seed resume without re-deciding
  /// whether this device is allowed to seed.
  Future<void> _prepareInitialSeed({
    SyncServerMetadata? metadata,
    bool metadataLoaded = false,
  }) async {
    if (!VaultService.instance.isUnlocked()) return;

    // Rollback protection applies in every seed state, including `done`.
    // A lower server seq can be a legitimate restore-from-backup or migration,
    // not just an attack. Never overwrite local data in either case: surface it
    // and let the user decide whether to re-upload local items or accept the
    // server snapshot.
    if (metadata != null &&
        metadata.highWatermark < SettingsStore.syncWatermarkSeq) {
      debugPrint(
        '[SyncEngine] Server seq rolled back (${metadata.highWatermark} < ${SettingsStore.syncWatermarkSeq}). Preserving local data.',
      );
      perfLog(
        'sync.rollback detected server_seq=${metadata.highWatermark} local_seq=${SettingsStore.syncWatermarkSeq} action=preserve_local',
      );
      _setSyncError(
        'Server seq rolled back (${metadata.highWatermark} < ${SettingsStore.syncWatermarkSeq}); local data preserved',
      );
      return;
    }

    final state = SettingsStore.syncSeedState;
    if (state == SyncSeedState.done) return;

    if (state == SyncSeedState.inProgress) {
      try {
        final count = await seedOutboxFromVault();
        SettingsStore.syncSeedTotal = count;
        SettingsStore.syncSeedState = SyncSeedState.done;
      } catch (e) {
        debugPrint('[SyncEngine] Interrupted seed resume failed: $e');
        // Keep `inProgress` so the next cycle retries the durable catch-up.
      }
      return;
    }

    if (!metadataLoaded) {
      metadata = await _client.getSyncServerMetadata();
    }
    if (metadata == null) {
      debugPrint(
        '[SyncEngine] Server seeding metadata unavailable; retrying on the next sync cycle.',
      );
      return;
    }
    _applyServerMetadata(metadata);

    if (!metadata.hasSyncedItems &&
        metadata.highWatermark == 0 &&
        metadata.isAccountCreator) {
      try {
        final count = await seedOutboxFromVault();
        SettingsStore.syncSeedTotal = count;
        SettingsStore.syncSeedState = SyncSeedState.done;
      } catch (e) {
        debugPrint('[SyncEngine] Initial seed failed: $e');
        // seedOutboxFromVault already moved the state to `inProgress`.
      }
      return;
    }

    debugPrint(
      '[SyncEngine] Server already owns sync data; marking initial seed complete and pulling instead.',
    );
    SettingsStore.syncSeedState = SyncSeedState.done;
    _setProgress('pull');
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
  /// Conflict copies use this so they stay local-only in v1.
  Future<T> runWithoutLocalEnqueue<T>(Future<T> Function() action) async {
    _suppressLocalEnqueueCount++;
    try {
      return await action();
    } finally {
      _suppressLocalEnqueueCount--;
    }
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

  /// About once an hour, see whether a rotation started or finished on
  /// another device. Items under a new key also trigger this, but a
  /// completed rotation is otherwise invisible until then.
  Future<void> _maybeCheckRotation() async {
    if (!_liveAllowed || _rotating) return;
    final last = _lastRotationCheck;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(hours: 1)) {
      return;
    }
    _lastRotationCheck = DateTime.now();
    await _rotation.follow();
  }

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

  /// A background job's request: sync only if the keys are in memory.
  Future<String> _syncForBackgroundJob() async {
    if (!SettingsStore.syncEnabled || !VaultService.instance.isUnlocked()) {
      return 'skipped';
    }
    await triggerSync(silent: true);
    return switch (stateNotifier.value) {
      SyncState.error || SyncState.offline => 'failed',
      _ => 'synced',
    };
  }

  /// Whether changes from other devices arrive live (for status UI/tests).
  bool get liveEventsConnected => _live.isConnected;

  void _onLiveEvent(SyncLiveEvent event) {
    switch (event) {
      case SyncLiveChanged(:final seq):
        // Our own push also produces an event; once pulled past it, skip.
        if (seq != null && seq <= SettingsStore.syncWatermarkSeq) return;
      case SyncLiveRevoked():
        break;
    }
    // A burst of commits (a batch from another device) becomes one pull.
    _liveDebounce?.cancel();
    _liveDebounce = Timer(const Duration(milliseconds: 400), () {
      unawaited(triggerSync(silent: true));
    });
  }

  /// Opens the live stream if everything it needs is in place; closes it
  /// otherwise. Called after each sync and on lifecycle changes.
  void _updateLiveEvents() {
    final wanted =
        _inForeground &&
        SettingsStore.syncEnabled &&
        SettingsStore.syncRegisteredOnServer &&
        SettingsStore.syncDeviceId.isNotEmpty &&
        VaultService.instance.isUnlocked() &&
        _liveAllowed;
    if (wanted) {
      _live.start();
    } else {
      _live.stop();
    }
    _background.setPeriodic(
      SettingsStore.syncEnabled && SettingsStore.syncRegisteredOnServer,
    );
  }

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

  void _startPeriodicTimer() {
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      // With the live stream up, polling is only a safety net: every 15 min.
      _periodicTicks++;
      if (_live.isConnected && _periodicTicks % 3 != 0) return;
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
      SettingsStore.syncPullProgress = 0;
      SettingsStore.syncPullContinuationToken = '';
      SettingsStore.syncSeedState = SyncSeedState.needed;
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

  static rust.Record _copyRecordWithFolder(
    rust.Record record,
    String folderUuid,
  ) {
    return rust.Record(
      uuid: record.uuid,
      title: record.title,
      username: record.username,
      password: record.password,
      url: record.url,
      totpSecret: record.totpSecret,
      uris: record.uris,
      notes: record.notes,
      tags: record.tags,
      favorite: record.favorite,
      archived: record.archived,
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      recordType: record.recordType,
      login: record.login,
      secureNote: record.secureNote,
      card: record.card,
      identity: record.identity,
      sshKey: record.sshKey,
      wifi: record.wifi,
      database: record.database,
      apiCredential: record.apiCredential,
      passkey: record.passkey,
      customFields: record.customFields,
      securityQuestions: record.securityQuestions,
      passwordHistory: record.passwordHistory,
      linkedRecords: record.linkedRecords,
      folderUuid: folderUuid,
      attachments: record.attachments,
      trashedAt: record.trashedAt,
    );
  }

  /// Self-heals duplicate sibling folders (same normalized name and parent),
  /// deterministically merging them into a single canonical folder across all
  /// synced devices.
  ///
  /// Records and child folders are re-parented to the canonical winner *before*
  /// duplicate folders are deleted (so `delete_folder` never trashes live
  /// records). Synced duplicates (`version > 0`) enqueue signed folder
  /// tombstones so every paired device converges cleanly.
  Future<int> deduplicateFolders({bool force = false}) async {
    if (!force && _folderDedupDone) return 0;
    if (!VaultService.instance.isUnlocked()) return 0;
    _folderDedupDone = true;
    try {
      final folders = await VaultService.instance.listFolders();
      if (folders.length < 2) return 0;

      final syncedUuids = <String>{
        for (final f in folders)
          if (SyncVersionStore.instance.getVersion(f.uuid) > 0) f.uuid,
      };
      final plan = planFolderDeduplication(
        folders.map(
          (f) => FolderDedupEntry(
            uuid: f.uuid,
            name: f.name,
            parentUuid: f.parentUuid,
            favorite: f.favorite,
          ),
        ),
        syncedUuids: syncedUuids,
      );
      if (!plan.hasChanges) return 0;

      // 1. Re-parent live records from duplicate folders to canonical winners.
      var reparentedRecords = 0;
      final records = await VaultService.instance.listRecords();
      for (final item in records) {
        final targetFolder = plan.mergedToCanonical[item.folderUuid];
        if (targetFolder == null) continue;
        try {
          final full = await VaultService.instance.getRecord(item.uuid);
          final updated = _copyRecordWithFolder(full, targetFolder);
          await runWithoutLocalEnqueue(
            () => VaultService.instance.updateRecord(updated),
          );
          await enqueueLocalMutation(uuid: item.uuid, isDeleted: false);
          reparentedRecords++;
        } catch (e) {
          debugPrint(
            '[SyncEngine] Could not reparent record ${item.uuid} to folder $targetFolder: $e',
          );
        }
      }

      // 2. Re-parent surviving child folders to their canonical parent.
      final folderByUuid = <String, rust.Folder>{
        for (final f in folders) f.uuid: f,
      };
      var reparentedFolders = 0;
      for (final entry in plan.reparentFolders.entries) {
        final folder = folderByUuid[entry.key];
        if (folder == null) continue;
        try {
          await runWithoutLocalEnqueue(
            () => VaultService.instance.updateFolder(
              uuid: folder.uuid,
              name: folder.name,
              parentUuid: entry.value,
            ),
          );
          await enqueueFolderMutation(uuid: folder.uuid, isDeleted: false);
          reparentedFolders++;
        } catch (e) {
          debugPrint(
            '[SyncEngine] Could not reparent child folder ${folder.uuid} to ${entry.value}: $e',
          );
        }
      }

      // 3. Preserve default-folder star if any merged duplicate was starred.
      for (final canonicalUuid in plan.promoteFavoriteUuids) {
        try {
          await runWithoutLocalEnqueue(
            () => VaultService.instance.setFolderFavorite(
              uuid: canonicalUuid,
              favorite: true,
            ),
          );
          await enqueueFolderMutation(uuid: canonicalUuid, isDeleted: false);
        } catch (e) {
          debugPrint(
            '[SyncEngine] Could not promote favorite on canonical folder $canonicalUuid: $e',
          );
        }
      }

      // 4. Delete now-empty duplicate folders (deepest-first).
      var deletedLocal = 0;
      var deletedSynced = 0;
      final staleLocalOutboxOps = <String>[];
      final pendingOutbox = SettingsStore.syncEnabled
          ? await _outbox.getPending()
          : const <SyncMutation>[];

      for (final dupUuid in plan.deleteUuids) {
        final isSynced = SyncVersionStore.instance.getVersion(dupUuid) > 0;
        try {
          await runWithoutLocalEnqueue(
            () => VaultService.instance.deleteFolder(dupUuid),
          );
          if (isSynced) {
            await enqueueFolderMutation(uuid: dupUuid, isDeleted: true);
            deletedSynced++;
          } else {
            for (final m in pendingOutbox) {
              if (m.itemId == dupUuid && m.op == 'put') {
                staleLocalOutboxOps.add(m.operationId);
              }
            }
            deletedLocal++;
          }
        } catch (e) {
          debugPrint(
            '[SyncEngine] Could not delete duplicate folder $dupUuid: $e',
          );
        }
      }

      if (staleLocalOutboxOps.isNotEmpty) {
        await _outbox.acknowledge(staleLocalOutboxOps);
      }

      final totalDeleted = deletedLocal + deletedSynced;
      if (totalDeleted > 0) {
        syncRevisionNotifier.value++;
        perfLog(
          'sync.folder.dedup deleted_local=$deletedLocal deleted_synced=$deletedSynced reparented_records=$reparentedRecords reparented_folders=$reparentedFolders',
        );
      }
      return totalDeleted;
    } catch (e) {
      _folderDedupDone = false;
      debugPrint('[SyncEngine] Folder deduplication failed: $e');
      return 0;
    }
  }

  /// Removes exact-duplicate conflict copies and prunes stale conflict banners.
  ///
  /// Local-only copies (`version == 0`) are deleted without sync chatter.
  /// Legacy copies that were pushed to the server by older builds (`version > 0`)
  /// are deleted WITH normal sync enqueue so signed tombstones remove them from
  /// the server and all other paired devices.
  Future<void> _cleanupLocalDuplicateConflicts() async {
    if (_localDuplicateCleanupDone) return;
    if (!RustLib.instance.initialized || !VaultService.instance.isUnlocked()) {
      return;
    }
    _localDuplicateCleanupDone = true;
    try {
      final rustFingerprints = await rust.syncRecordDuplicateFingerprints(
        titleSuffix: conflictCopySuffix,
      );
      final syncedUuids = <String>{
        for (final fp in rustFingerprints)
          if (SyncVersionStore.instance.getVersion(fp.uuid) > 0) fp.uuid,
      };
      final plan = planDuplicateCleanupFromFingerprints(
        rustFingerprints.map(
          (fp) => DuplicateFingerprintRecord(
            uuid: fp.uuid,
            title: fp.title,
            fingerprint: fp.fingerprint,
          ),
        ),
        syncedUuids: syncedUuids,
      );
      final deleted = <String>{};
      final localOnlyDeletes = <String>[];
      final syncedDeletes = <String>[];
      for (final uuid in plan.deleteUuids) {
        if (SyncVersionStore.instance.getVersion(uuid) > 0) {
          syncedDeletes.add(uuid);
        } else {
          localOnlyDeletes.add(uuid);
        }
      }

      if (localOnlyDeletes.isNotEmpty) {
        await runWithoutLocalEnqueue(() async {
          for (final uuid in localOnlyDeletes) {
            try {
              await VaultService.instance.deleteRecord(uuid);
              deleted.add(uuid);
            } catch (e) {
              debugPrint(
                '[SyncEngine] Could not delete local duplicate conflict copy $uuid: $e',
              );
            }
          }
        });
      }

      if (syncedDeletes.isNotEmpty) {
        for (final uuid in syncedDeletes) {
          try {
            // Dismiss any conflict entry referencing this copy first so
            // enqueueLocalMutation does not suppress the server tombstone.
            await SyncConflictStore.instance.dismissConflictByCopyUuid(uuid);
            // Delete locally without fire-and-forget enqueue, then await
            // enqueueLocalMutation so every tombstone is durably in the outbox
            // before the push phase starts.
            await runWithoutLocalEnqueue(
              () => VaultService.instance.deleteRecord(uuid),
            );
            await enqueueLocalMutation(uuid: uuid, isDeleted: true);
            deleted.add(uuid);
          } catch (e) {
            debugPrint(
              '[SyncEngine] Could not tombstone synced duplicate conflict copy $uuid: $e',
            );
          }
        }
      }

      var dismissed = 0;
      if (deleted.isNotEmpty) {
        for (final entry in plan.conflictCopiesByOriginalUuid.entries) {
          if (entry.value.any(deleted.contains)) {
            await SyncConflictStore.instance.dismissConflict(entry.key);
            dismissed++;
          }
        }
        syncRevisionNotifier.value++;
      }

      final survivingUuids = rustFingerprints
          .map((fp) => fp.uuid)
          .where((uuid) => !deleted.contains(uuid))
          .toSet();
      final pruned = await SyncConflictStore.instance.pruneStaleConflicts(
        survivingUuids,
      );

      if (deleted.isNotEmpty || pruned > 0) {
        perfLog(
          'sync.duplicate.cleanup scanned=${plan.scanned} deleted_local=${localOnlyDeletes.length} deleted_synced=${syncedDeletes.length} dismissed=$dismissed pruned_stale=$pruned report_only_groups=${plan.nonConflictDuplicateGroups}',
        );
      }
    } catch (e) {
      _localDuplicateCleanupDone = false;
      debugPrint('[SyncEngine] Local duplicate cleanup failed: $e');
    }
  }

  /// Self-heals local records and folders that have never been synced
  /// (`version == 0` and absent from the outbox), such as records added via
  /// `applyImport` or stranded by an older interrupted seed.
  ///
  /// Conflict copies are never pushed, and any unsynced record whose canonical
  /// payload is byte-for-byte identical to an already-synced record is skipped
  /// so reconciliation never introduces server duplicates.
  Future<void> _reconcileUnsyncedLocalItems() async {
    if (_localUnsyncedReconcileDone) return;
    if (SettingsStore.syncSeedState != SyncSeedState.done) return;
    if (!RustLib.instance.initialized || !VaultService.instance.isUnlocked()) {
      return;
    }
    _localUnsyncedReconcileDone = true;
    try {
      final folders = await VaultService.instance.listFolders();
      final records = await VaultService.instance.listRecords();
      final pending = await _outbox.getPending();
      // Drop stale baseVersion=0 puts for items that already have a known
      // server version in SQLite (self-heals outbox rows queued before
      // SyncVersionStore was loaded from SQLite).
      final staleZeroBaseOpIds = <String>[];
      for (final m in pending) {
        if (m.op == 'put' &&
            m.baseVersion == 0 &&
            SyncVersionStore.instance.getVersion(m.itemId) > 0) {
          staleZeroBaseOpIds.add(m.operationId);
        }
      }
      if (staleZeroBaseOpIds.isNotEmpty) {
        await _outbox.acknowledge(staleZeroBaseOpIds);
        perfLog(
          'sync.reconcile.dropped_stale_zero_base count=${staleZeroBaseOpIds.length}',
        );
      }
      final pendingItemIds = (await _outbox.getPending())
          .map((mutation) => mutation.itemId)
          .toSet();

      final unsyncedFolders = folders
          .where(
            (f) =>
                f.uuid.isNotEmpty &&
                SyncVersionStore.instance.getVersion(f.uuid) == 0 &&
                !pendingItemIds.contains(f.uuid),
          )
          .toList(growable: false);

      final unsyncedRecords = records
          .where(
            (r) =>
                r.uuid.isNotEmpty &&
                SyncVersionStore.instance.getVersion(r.uuid) == 0 &&
                !pendingItemIds.contains(r.uuid) &&
                !isConflictCopyTitle(r.title) &&
                !SyncConflictStore.instance.isConflictCopy(r.uuid),
          )
          .toList(growable: false);

      if (unsyncedFolders.isEmpty && unsyncedRecords.isEmpty) {
        return;
      }

      // Build canonical fingerprints in a single Rust batch call so an unsynced
      // duplicate of a synced item is never pushed to the server and no
      // plaintext crosses the FFI bridge.
      final syncedFingerprints = <String>{};
      final fingerprintByUuid = <String, String>{};
      if (unsyncedRecords.isNotEmpty) {
        try {
          final allFingerprints = await rust.syncRecordDuplicateFingerprints(
            titleSuffix: conflictCopySuffix,
          );
          for (final fp in allFingerprints) {
            fingerprintByUuid[fp.uuid] = fp.fingerprint;
            if (SyncVersionStore.instance.getVersion(fp.uuid) > 0) {
              syncedFingerprints.add(fp.fingerprint);
            }
          }
        } catch (e) {
          debugPrint(
            '[SyncEngine] Batch fingerprinting failed during reconcile: $e',
          );
        }
      }

      final mutations = <SyncMutation>[];
      var skippedDuplicates = 0;

      Future<void> flushChunk() async {
        if (mutations.isEmpty) return;
        await _outbox.enqueueBatch(List<SyncMutation>.of(mutations));
        mutations.clear();
      }

      for (final folder in unsyncedFolders) {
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
          itemId: folder.uuid,
          newItemVersion: 1,
          keyVersion: SyncCrypto.writeKeyVersion,
        );
        mutations.add(
          SyncMutation(
            op: 'put',
            operationId: const Uuid().v4(),
            itemId: folder.uuid,
            baseVersion: 0,
            keyVersion: SyncCrypto.writeKeyVersion,
            blob: blob,
          ),
        );
        if (mutations.length >= 25) {
          await flushChunk();
          await Future<void>.delayed(Duration.zero);
        }
      }

      final enqueuedRecordFingerprints = <String>{};
      for (final record in unsyncedRecords) {
        final fp = fingerprintByUuid[record.uuid];
        if (fp != null &&
            (syncedFingerprints.contains(fp) ||
                !enqueuedRecordFingerprints.add(fp))) {
          skippedDuplicates++;
          continue;
        }

        final blob = await SyncCrypto.instance.encryptRecordBlob(
          itemId: record.uuid,
          newItemVersion: 1,
          keyVersion: SyncCrypto.writeKeyVersion,
        );
        mutations.add(
          SyncMutation(
            op: 'put',
            operationId: const Uuid().v4(),
            itemId: record.uuid,
            baseVersion: 0,
            keyVersion: SyncCrypto.writeKeyVersion,
            blob: blob,
          ),
        );
        if (mutations.length >= 25) {
          await flushChunk();
          await Future<void>.delayed(Duration.zero);
        }
      }

      final enqueuedTotal =
          unsyncedFolders.length + unsyncedRecords.length - skippedDuplicates;
      await flushChunk();
      if (enqueuedTotal > 0 || skippedDuplicates > 0) {
        perfLog(
          'sync.reconcile.local_unsynced folders=${unsyncedFolders.length} records=${unsyncedRecords.length - skippedDuplicates} skipped_duplicates=$skippedDuplicates',
        );
      }
    } catch (e) {
      _localUnsyncedReconcileDone = false;
      debugPrint('[SyncEngine] Local unsynced reconciliation failed: $e');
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
      stopLiveEvents();
      _keyRotatedElsewhere = false;
      _background.setPeriodic(false);
      if (VaultService.instance.isUnlocked()) {
        await deduplicateFolders();
      }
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

    // Retrying cannot help until the device is paired again (which restarts
    // the app's sync state); keep showing why instead of failing each poll.
    if (_keyRotatedElsewhere) {
      _setSyncError(SyncKeyRotatedError.userMessage);
      return;
    }

    if (_isBusy) {
      if (!silent) stateNotifier.value = SyncState.syncing;
      // A live event during a sync must not be lost: run once more after.
      _syncRequestedWhileBusy = true;
      return;
    }
    _isBusy = true;
    lastErrorNotifier.value = null;
    if (!silent) {
      stateNotifier.value = SyncState.syncing;
    } else if (stateNotifier.value == SyncState.error ||
        stateNotifier.value == SyncState.offline) {
      // Clear stale error/offline state from a previous cycle so silent
      // background retries are not immediately aborted by stale state checks.
      stateNotifier.value = SyncState.idle;
    }
    var retriedAfterDeviceReEnrollment = false;
    var followedRotation = false;

    try {
      while (true) {
        try {
          debugPrint(
            '[SyncEngine] Sync starting (registered: ${SettingsStore.syncRegisteredOnServer}, account: ${SettingsStore.syncAccountId})',
          );
          await _maybeCheckRotation();
          final syncStartedAt = Stopwatch()..start();
          _attachmentUploadCount = 0;
          _attachmentDownloadCount = 0;
          _attachmentBytesUploaded = 0;
          _attachmentBytesDownloaded = 0;
          _client.bytesSentThisCycle = 0;
          _client.bytesReceivedThisCycle = 0;
          perfLog(
            'sync.cycle.start checkpoint=${SettingsStore.syncWatermarkSeq}',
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

          // P0-3: one metadata read per cycle. Compare the server seq:
          // equal skips pull only, greater pulls, lower is rollback.
          final metadata = await _client.getSyncServerMetadata();
          if (metadata != null) _applyServerMetadata(metadata);

          // A zero local cursor is ambiguous: it may mean a new account, a
          // newly paired device, or a forced full snapshot. Use explicit seed
          // state plus authoritative server metadata instead of `progress < total`.
          await _prepareInitialSeed(metadata: metadata, metadataLoaded: true);
          if (stateNotifier.value == SyncState.error) {
            debugPrint(
              '[SyncEngine] Seed phase signalled an error (rollback protection). Halting cycle without overwriting local data.',
            );
            return;
          }

          // Ensure local sync state and version store are loaded from SQLite
          // before checking incoming versions, eliminating the cold-start rollback hole (§13).
          await SyncVersionStore.instance.reload();
          await _outbox.init();
          // Self-heal stale in-memory outbox state (DB may still have pending rows).
          await _outbox.reload();
          await SyncConflictStore.instance.init();
          final pendingCount = (await _outbox.getPending()).length;
          perfLog('sync.outbox.pending count=$pendingCount');

          // 2. PULL PHASE: Retrieve remote changes from server
          final hasPendingSnapshot =
              SettingsStore.syncPullProgress > 0 ||
              SettingsStore.syncPullContinuationToken.isNotEmpty;
          final skipPull =
              metadata != null &&
              metadata.highWatermark == SettingsStore.syncWatermarkSeq &&
              !hasPendingSnapshot &&
              !_forceFullSnapshot;
          debugPrint(
            '[SyncEngine] Starting PULL phase (checkpoint: ${SettingsStore.syncWatermarkSeq}, server_seq: ${metadata?.highWatermark}, skip: $skipPull)...',
          );
          final pullResult = skipPull
              ? (imported: 0, tombstones: 0)
              : await _executePullPhase();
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

          // If this pull imported items (e.g. a full snapshot or another device
          // running an older build), re-enable duplicate conflict cleanup so
          // any legacy server-side conflict copies are tombstoned immediately.
          if (pulledCount > 0) {
            _localDuplicateCleanupDone = false;
            _folderDedupDone = false;
          }

          // Self-heal AFTER pull (so SyncVersionStore has authoritative server
          // versions) and BEFORE push (so tombstones for legacy server-side
          // duplicate folders/conflict copies and puts for re-parented or
          // stranded local originals flush in this same sync cycle).
          await deduplicateFolders();
          await _cleanupLocalDuplicateConflicts();
          await _reconcileUnsyncedLocalItems();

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

          _setProgress('idle');
          perfLog(
            'sync.attachments summary up_count=$_attachmentUploadCount up_bytes=$_attachmentBytesUploaded down_count=$_attachmentDownloadCount down_bytes=$_attachmentBytesDownloaded',
          );
          perfLog(
            'sync.transfer summary up_bytes=${_client.bytesSentThisCycle} down_bytes=${_client.bytesReceivedThisCycle}',
          );
          perfLog(
            'sync.cycle.complete elapsed_ms=${syncStartedAt.elapsedMilliseconds} checkpoint=${SettingsStore.syncWatermarkSeq}',
          );
          debugPrint('[SyncEngine] Sync cycle completed successfully.');
          return;
        } on SyncKeyRotatedError catch (e) {
          debugPrint('[SyncEngine] $e');
          // Most often another device rotated the key: pick up this
          // device's wrap of it and sync again, once.
          if (!followedRotation) {
            followedRotation = true;
            try {
              if (await _rotation.follow()) {
                debugPrint('[SyncEngine] Followed a key rotation; retrying.');
                continue;
              }
            } on SyncKeyRotatedError catch (followError) {
              debugPrint('[SyncEngine] Cannot follow: $followError');
            } catch (followError) {
              debugPrint('[SyncEngine] Rotation check failed: $followError');
              _setSyncError('Server error ($followError)');
              return;
            }
          }
          _keyRotatedElsewhere = true;
          stopLiveEvents();
          _setSyncError(SyncKeyRotatedError.userMessage);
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
          if (syncErrorCode(e) == SyncErrorCode.rateLimited) {
            // Not an error the person can act on: wait as asked, then retry.
            _scheduleRateLimitRetry(
              e is SyncProtocolError ? e.retryAfterSeconds : null,
            );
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
      _updateLiveEvents();
      if (_syncRequestedWhileBusy) {
        _syncRequestedWhileBusy = false;
        if (stateNotifier.value == SyncState.idle) {
          scheduleMicrotask(() => unawaited(triggerSync(silent: true)));
        }
      }
    }
  }

  Timer? _rateLimitTimer;

  /// The server said "too many requests": stay quiet (no error banner) and
  /// sync again once its window has passed. Bounded so a bad header can
  /// neither spin nor park sync for long.
  void _scheduleRateLimitRetry(int? retryAfterSeconds) {
    final seconds = (retryAfterSeconds ?? 30).clamp(5, 600);
    debugPrint('[SyncEngine] Rate limited; retrying in ${seconds}s.');
    stateNotifier.value = SyncState.idle;
    _rateLimitTimer?.cancel();
    _rateLimitTimer = Timer(Duration(seconds: seconds), () {
      unawaited(triggerSync(silent: true));
    });
  }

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

  Future<int> seedOutboxFromVault() async {
    if (SettingsStore.syncInitialSeeded) {
      debugPrint(
        '[SyncEngine] Device is already in sync or seeded, skipping seedOutboxFromVault',
      );
      return 0;
    }

    if (!VaultService.instance.isUnlocked()) {
      debugPrint('[SyncEngine] Vault locked, skipping seedOutboxFromVault');
      return 0;
    }

    SettingsStore.syncSeedState = SyncSeedState.inProgress;
    try {
      final enumerationWatch = Stopwatch()..start();
      final folders = await VaultService.instance.listFolders();
      final records = await VaultService.instance.listRecords();
      enumerationWatch.stop();
      final totalItems = folders.length + records.length;
      final existingPendingItems = (await _outbox.getPending())
          .map((mutation) => mutation.itemId)
          .toSet();

      final vaultItemIds = <String>{
        ...folders.map((folder) => folder.uuid),
        ...records.map((record) => record.uuid),
      };
      final alreadyCompleted = existingPendingItems.intersection(vaultItemIds);
      SettingsStore.syncSeedTotal = totalItems;
      SettingsStore.syncSeedProgress = alreadyCompleted.length;
      _setProgress(
        'seed',
        completed: alreadyCompleted.length,
        total: totalItems,
      );
      perfLog(
        'sync.seed.enumerate items=$totalItems folders=${folders.length} records=${records.length} elapsed_ms=${enumerationWatch.elapsedMilliseconds}',
      );

      if (totalItems == 0) {
        SettingsStore.syncSeedProgress = 0;
        SettingsStore.syncSeedTotal = 0;
        SettingsStore.syncSeedState = SyncSeedState.done;
        return 0;
      }

      final encryptionWatch = Stopwatch()..start();
      final mutations = <SyncMutation>[];
      final initialVersions = <String, int>{};
      var durableSeedProgress = SettingsStore.syncSeedProgress;

      // Seed folders BEFORE records so newly paired devices receive the real
      // folder UUIDs first instead of inventing a local fallback "Personal"
      // folder and triggering folder/record conflicts back to the source.
      Future<void> persistSeedChunk() async {
        if (mutations.isEmpty) return;
        await _outbox.enqueueBatch(List<SyncMutation>.of(mutations));
        for (final mutation in mutations) {
          initialVersions[mutation.itemId] = 1;
        }
        mutations.clear();
        durableSeedProgress = alreadyCompleted.length + initialVersions.length;
        SettingsStore.syncSeedProgress = durableSeedProgress;
        _setProgress('seed', completed: durableSeedProgress, total: totalItems);
      }

      for (final folder in folders) {
        final uuid = folder.uuid;
        if (uuid.isEmpty ||
            alreadyCompleted.contains(uuid) ||
            existingPendingItems.contains(uuid)) {
          continue;
        }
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
          keyVersion: SyncCrypto.writeKeyVersion,
        );
        mutations.add(
          SyncMutation(
            op: 'put',
            operationId: const Uuid().v4(),
            itemId: uuid,
            baseVersion: 0,
            keyVersion: SyncCrypto.writeKeyVersion,
            blob: blob,
          ),
        );
        if (mutations.length >= 25) {
          await persistSeedChunk();
          await Future<void>.delayed(Duration.zero);
        }
      }

      for (final record in records) {
        final uuid = record.uuid;
        if (uuid.isEmpty ||
            alreadyCompleted.contains(uuid) ||
            existingPendingItems.contains(uuid)) {
          continue;
        }

        final blob = await SyncCrypto.instance.encryptRecordBlob(
          itemId: uuid,
          newItemVersion: 1,
          keyVersion: SyncCrypto.writeKeyVersion,
        );
        mutations.add(
          SyncMutation(
            op: 'put',
            operationId: const Uuid().v4(),
            itemId: uuid,
            baseVersion: 0,
            keyVersion: SyncCrypto.writeKeyVersion,
            blob: blob,
          ),
        );
        if (mutations.length >= 25) {
          await persistSeedChunk();
          await Future<void>.delayed(Duration.zero);
        }
      }
      encryptionWatch.stop();
      perfLog(
        'sync.seed.encrypt items=${mutations.length} bytes=${mutations.fold<int>(0, (sum, mutation) => sum + utf8.encode(mutation.blob ?? '').length)} elapsed_ms=${encryptionWatch.elapsedMilliseconds}',
      );

      await persistSeedChunk();
      SettingsStore.syncSeedTotal = totalItems;
      SettingsStore.syncSeedProgress = totalItems;
      _setProgress('seed', completed: totalItems, total: totalItems);
      SettingsStore.syncSeedState = SyncSeedState.done;

      if (initialVersions.isNotEmpty) {
        await SyncVersionStore.instance.setVersions(initialVersions);
      }
      debugPrint(
        '[SyncEngine] Enqueued ${initialVersions.length} local records/folders for seed; pending chunks committed durably.',
      );
      return initialVersions.length;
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

  /// Decrypts, imports and durably commits one pull page in a single SQLite
  /// transaction (items, versions, digest accumulator, checkpoint and
  /// continuation token). The caller may ACK the page only after this returns.
  Future<List<rust.SyncPullRecord>> _commitPullPage({
    required List<rust.SyncPullItem> incomingItems,
    required Map<String, ({int version, bool deleted})> versionUpdates,
    required int checkpointSeq,
    required String continuationToken,
    required int pullProgress,
  }) async {
    final crypto = SyncCrypto.instance;
    final syncKeys = <Uint8List>[];
    final updates = versionUpdates.entries
        .map(
          (entry) => rust.SyncPullVersionUpdate(
            itemId: entry.key,
            version: entry.value.version,
            deleted: entry.value.deleted,
          ),
        )
        .toList();
    try {
      for (final item in incomingItems) {
        final key = crypto.getSyncKey(keyVersion: item.keyVersion);
        try {
          syncKeys.add(Uint8List.fromList(key));
        } finally {
          key.fillRange(0, key.length, 0);
        }
      }
      if (RustLib.instance.initialized) {
        final imported = await rust.syncCommitPullPage(
          items: incomingItems,
          accountId: crypto.accountId,
          syncKeys: syncKeys,
          commit: rust.SyncPullPageCommit(
            checkpointSeq: checkpointSeq,
            continuationToken: continuationToken,
            pullProgress: pullProgress,
            versionUpdates: updates,
            checkpointDigest: '',
          ),
        );
        if (versionUpdates.isNotEmpty) {
          SyncVersionStore.instance.applyInMemoryVersions({
            for (final entry in versionUpdates.entries)
              entry.key: entry.value.version,
          });
        }
        return imported;
      }
      // Fallback for unit tests where the Rust bridge is not initialized.
      if (incomingItems.isNotEmpty) {
        return await rust.syncDecryptAndImportBatch(
          items: incomingItems,
          accountId: crypto.accountId,
          syncKeys: syncKeys,
        );
      }
      if (versionUpdates.isNotEmpty) {
        await SyncVersionStore.instance.setVersions({
          for (final entry in versionUpdates.entries)
            entry.key: entry.value.version,
        });
      }
      return const <rust.SyncPullRecord>[];
    } finally {
      for (final syncKey in syncKeys) {
        syncKey.fillRange(0, syncKey.length, 0);
      }
    }
  }

  Future<({int imported, int tombstones})> _executePullPhase() async {
    int totalImported = 0;
    int appliedTombstones = 0;
    var committedPullItems = SettingsStore.syncPullProgress;
    final startingCheckpoint = SettingsStore.syncWatermarkSeq;
    var isFullSnapshot =
        startingCheckpoint == 0 || SettingsStore.syncPullProgress > 0;
    String? continuationToken;
    if (isFullSnapshot || SettingsStore.syncPullContinuationToken.isNotEmpty) {
      final persistedToken = SettingsStore.syncPullContinuationToken;
      if (persistedToken.isNotEmpty) {
        // Resume at the server-side session cursor instead of replaying pages
        // that were already imported and acknowledged before an interruption.
        continuationToken = persistedToken;
      } else if (isFullSnapshot) {
        // No resumable cursor: restart the snapshot with honest counters.
        committedPullItems = 0;
        SettingsStore.syncPullProgress = 0;
      }
    }
    var pagesPulled = 0;
    var lastPageCursor = -1;
    String? lastContinuationToken;
    var digestRepairAttempted = false;
    final seenPageSignatures = <String>{};

    while (true) {
      pagesPulled++;
      if (pagesPulled > 500) {
        _setSyncError('Pull exceeded page limit; will retry later');
        break;
      }
      final currentWatermark = continuationToken == null
          ? (isFullSnapshot ? 0 : SettingsStore.syncWatermarkSeq)
          : 0;
      final pageWatch = Stopwatch()..start();
      final transferBefore = _client.bytesReceivedThisCycle;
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
        } else if (continuationToken != null && isPullCheckpointResetError(e)) {
          debugPrint(
            '[SyncEngine] Snapshot continuation token is no longer valid. Restarting from checkpoint 0.',
          );
          perfLog(
            'sync.pull.snapshot_token_reset reason=invalid_token checkpoint=$currentWatermark error_code=${syncErrorCode(e) ?? e.message.split(':').first}',
          );
          committedPullItems = 0;
          SettingsStore.syncPullProgress = 0;
          SettingsStore.syncPullContinuationToken = '';
          SettingsStore.syncWatermarkSeq = 0;
          continuationToken = null;
          isFullSnapshot = true;
          page = await _client.pullChanges(
            checkpoint: 0,
            pageSize: _pullPageSize,
          );
        } else if (continuationToken == null &&
            SettingsStore.syncWatermarkSeq != 0 &&
            isPullCheckpointResetError(e)) {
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
              if (!isPullCheckpointResetError(retryError)) {
                rethrow;
              }
              debugPrint(
                '[SyncEngine] Server checkpoint $authoritative is also stale. Falling back to a full snapshot.',
              );
              perfLog(
                'sync.pull.full_snapshot_reset reason=authoritative_checkpoint_stale checkpoint=$authoritative error_code=${syncErrorCode(retryError) ?? retryError.message.split(':').first}',
              );
              isFullSnapshot = true;
              committedPullItems = 0;
              SettingsStore.syncPullProgress = 0;
              SettingsStore.syncPullContinuationToken = '';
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
            perfLog(
              'sync.pull.full_snapshot_reset reason=server_checkpoint_unavailable checkpoint=$currentWatermark error_code=${syncErrorCode(e) ?? e.message.split(':').first}',
            );
            isFullSnapshot = true;
            committedPullItems = 0;
            SettingsStore.syncPullProgress = 0;
            SettingsStore.syncPullContinuationToken = '';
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

      final responseBytes = _client.bytesReceivedThisCycle - transferBefore;
      final firstSeq = page.items.isEmpty ? 0 : page.items.first.seq;
      final lastSeq = page.items.isEmpty ? 0 : page.items.last.seq;
      final pageSignature =
          '${page.pageCursor}:${page.items.length}:$firstSeq:$lastSeq:${page.continuationToken ?? 'done'}';
      if (!seenPageSignatures.add(pageSignature)) {
        perfLog(
          'sync.pull.repeated_page page=$pagesPulled cursor=${page.pageCursor} items=${page.items.length} response_bytes=$responseBytes error_code=duplicate_page_signature',
        );
        _setSyncError('Pull repeated a page; checkpoint not advanced');
        break;
      }
      pageWatch.stop();
      perfLog(
        'sync.pull.response page=$pagesPulled checkpoint=$currentWatermark high_watermark=${page.highWatermark} cursor=${page.pageCursor} items=${page.items.length} response_bytes=$responseBytes elapsed_ms=${pageWatch.elapsedMilliseconds}',
      );

      // Rollback protection: reject highWatermark decreasing
      if (page.highWatermark < SettingsStore.syncWatermarkSeq) {
        debugPrint(
          '[SyncEngine] Server high_watermark rollback detected: ${page.highWatermark} < ${SettingsStore.syncWatermarkSeq}. Halting pull and preserving local data; this may be a legitimate server restore.',
        );
        perfLog(
          'sync.rollback detected server_seq=${page.highWatermark} local_seq=${SettingsStore.syncWatermarkSeq} action=preserve_local',
        );
        _setSyncError(
          'Watermark rollback (${page.highWatermark} < ${SettingsStore.syncWatermarkSeq}); local data preserved',
        );
        break;
      }

      _isExecutingPull = true;
      final importWatch = Stopwatch()..start();
      bool pageErrorOccurred = false;
      try {
        final incomingItems = <rust.SyncPullItem>[];
        final versionUpdates = <String, ({int version, bool deleted})>{};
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
            // A full snapshot includes every live item. Record its version
            // even when the local row already matches so a digest rebuild
            // after a mismatch can reconstruct the live set.
            if (isFullSnapshot && !item.deleted) {
              versionUpdates[item.itemId] = (
                version: item.version,
                deleted: false,
              );
            }
            continue;
          }

          // An unresolved conflict freezes the live item at the local value.
          // Keep the local copy while advancing the known server version and
          // digest state so a pull cannot silently overwrite the user's edit.
          if (!hasPendingPut &&
              SyncConflictStore.instance.hasConflict(item.itemId) &&
              !SyncConflictStore.instance.isConflictCopy(item.itemId)) {
            versionUpdates[item.itemId] = (
              version: item.version,
              deleted: item.deleted,
            );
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
            versionUpdates[item.itemId] = (
              version: item.version,
              deleted: true,
            );
            appliedTombstones++;
          } else if (item.blob != null && item.blob!.isNotEmpty) {
            try {
              // A pending local edit of this item is NOT resolved here. Rust
              // merges it with the remote version field by field at commit
              // (sync_commit_pull_page): both sides' edits survive, a field
              // changed differently on both sides keeps the local value and
              // the remote version becomes a conflict copy, and the outbox
              // row is rebased onto the remote version. The old whole-record,
              // wall-clock last-write-wins here dropped one side's edit.
              final itemKeyVersion = item.keyVersion;
              if (itemKeyVersion != null &&
                  itemKeyVersion != SyncCrypto.activeKeyVersion &&
                  itemKeyVersion != SyncCrypto.pendingKeyVersion) {
                throw SyncKeyRotatedError(
                  seenKeyVersion: itemKeyVersion,
                  heldKeyVersion: SyncCrypto.activeKeyVersion,
                );
              }
              incomingItems.add(
                rust.SyncPullItem(
                  itemId: item.itemId,
                  version: item.version,
                  keyVersion: item.keyVersion ?? SyncCrypto.activeKeyVersion,
                  blob: item.blob!,
                ),
              );
              versionUpdates[item.itemId] = (
                version: item.version,
                deleted: false,
              );
            } catch (e) {
              if (e is SyncKeyRotatedError) rethrow;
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

        if (incomingItems.isNotEmpty || versionUpdates.isNotEmpty) {
          try {
            final nextCheckpointSeq = page.done
                ? page.highWatermark
                : (isFullSnapshot ? 0 : page.pageCursor);
            final nextToken = !page.done ? (page.continuationToken ?? '') : '';
            final nextProgress = (isFullSnapshot && !page.done)
                ? committedPullItems + page.items.length
                : 0;
            final importedRecords = await _commitPullPage(
              incomingItems: incomingItems,
              versionUpdates: versionUpdates,
              checkpointSeq: nextCheckpointSeq,
              continuationToken: nextToken,
              pullProgress: nextProgress,
            );
            // The commit may have rebased or retired pending outbox rows
            // (pull-side merge); refresh the in-memory queue from SQLite.
            await _outbox.reload();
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
            if (e is SyncKeyRotatedError) rethrow;
            debugPrint(
              '[SyncEngine] Failed to import synced records or attachments: $e',
            );
            lastErrorNotifier.value = syncImportFailureMessage(e);
            perfLog('sync.error: pull import failed (${e.runtimeType})');
            pageErrorOccurred = true;
          }
          // Cooperative yield after SQLite transaction commits
          await Future<void>.delayed(Duration.zero);
        }

        if (pageErrorOccurred) {
          stateNotifier.value = SyncState.error;
          break;
        }
      } finally {
        importWatch.stop();
        _isExecutingPull = false;
      }
      perfLog(
        'sync.pull.import page=$pagesPulled items=${page.items.length} imported=$totalImported tombstones=$appliedTombstones elapsed_ms=${importWatch.elapsedMilliseconds} error_code=${pageErrorOccurred ? (lastErrorNotifier.value ?? 'page_import_failed').replaceAll(RegExp(r'[^A-Za-z0-9_:-]'), '_') : 'none'}',
      );

      // Fast-path: an incremental cursor check with zero new items and an
      // unchanged watermark needs no second round-trip ACK.
      final isNoOpCursorCheck =
          page.done &&
          page.items.isEmpty &&
          continuationToken == null &&
          SettingsStore.syncWatermarkSeq > 0 &&
          page.highWatermark == SettingsStore.syncWatermarkSeq;

      // P0-5: verify the server checkpoint digest (and optional client MAC)
      // against the locally accumulated digest after the page commit.
      String? verifiedMac;
      if (page.done && RustLib.instance.initialized) {
        final serverDigest = page.checkpointDigest;
        if (serverDigest != null && serverDigest.isNotEmpty) {
          final localState = await rust.syncStateGet();
          final localDigest = localState.checkpointDigest;
          var verified = localDigest == serverDigest;
          String? expectedMac;
          try {
            final key = SyncCrypto.instance.getSyncKey(
              keyVersion: SyncCrypto.activeKeyVersion,
            );
            try {
              expectedMac = SyncCrypto.checkpointMac(
                seq: page.highWatermark,
                digestHex: serverDigest,
                syncKey: key,
              );
            } finally {
              key.fillRange(0, key.length, 0);
            }
          } catch (macError) {
            debugPrint(
              '[SyncEngine] Could not compute checkpoint MAC: $macError',
            );
            verified = false;
          }
          if (verified &&
              page.checkpointMac != null &&
              page.checkpointMac!.isNotEmpty &&
              expectedMac != page.checkpointMac) {
            verified = false;
            perfLog('sync.digest.mac_mismatch seq=${page.highWatermark}');
          }
          if (!verified) {
            perfLog(
              'sync.digest.mismatch server_seq=${page.highWatermark} server_digest=$serverDigest local_digest=$localDigest',
            );
            if (!digestRepairAttempted) {
              digestRepairAttempted = true;
              await rust.syncDigestReset();
              isFullSnapshot = true;
              continuationToken = null;
              committedPullItems = 0;
              lastPageCursor = -1;
              lastContinuationToken = null;
              seenPageSignatures.clear();
              SettingsStore.syncPullProgress = 0;
              SettingsStore.syncPullTotal = 0;
              SettingsStore.syncPullContinuationToken = '';
              perfLog('sync.digest.repair action=full_snapshot');
              continue;
            }
            _setSyncError('Checkpoint digest mismatch; resync required');
            break;
          }
          verifiedMac = expectedMac;
        }
      }

      if (!isNoOpCursorCheck) {
        // Commit-then-ACK: the page was already committed above; only now may
        // the server treat it as delivered. Never swallow an ACK failure.
        if (page.pageReceipt.isEmpty || page.syncSessionId.isEmpty) {
          _setSyncError('Pull response missing ACK receipt');
          break;
        }
        await _acknowledgePullPage(
          page,
          checkpointMac: page.done ? verifiedMac : null,
        );
      }

      // Final verified watermark transaction. It only advances through a
      // contiguous pulled range whose digest matches the server's.
      if (page.done) {
        if (RustLib.instance.initialized) {
          final expectedDigest = _serverSupportsDigest
              ? (page.checkpointDigest ?? '')
              : '';
          final finalized = await rust.syncPullFinalize(
            targetSeq: page.highWatermark,
            expectedDigest: expectedDigest,
          );
          if (!finalized) {
            if (!digestRepairAttempted) {
              digestRepairAttempted = true;
              await rust.syncDigestReset();
              isFullSnapshot = true;
              continuationToken = null;
              committedPullItems = 0;
              lastPageCursor = -1;
              lastContinuationToken = null;
              seenPageSignatures.clear();
              SettingsStore.syncPullProgress = 0;
              SettingsStore.syncPullTotal = 0;
              SettingsStore.syncPullContinuationToken = '';
              perfLog('sync.finalize.rejected action=full_snapshot');
              continue;
            }
            _setSyncError(
              'Pull checkpoint did not verify; watermark not advanced',
            );
            break;
          }
        }
        SettingsStore.syncWatermarkSeq = page.highWatermark;
        SettingsStore.syncPullProgress = 0;
        SettingsStore.syncPullTotal = 0;
        SettingsStore.syncPullContinuationToken = '';
        _forceFullSnapshot = false;
        isFullSnapshot = false;
        _setProgress('push');
      } else {
        committedPullItems += page.items.length;
        if (isFullSnapshot) {
          SettingsStore.syncPullProgress = committedPullItems;
        } else {
          SettingsStore.syncPullProgress = 0;
        }
        SettingsStore.syncPullContinuationToken = page.continuationToken ?? '';
        SettingsStore.syncPullTotal = 0;
        _setProgress(
          'pull',
          completed: committedPullItems,
          total: SettingsStore.syncPullTotal,
        );
        if (isFullSnapshot) {
          perfLog(
            'sync.pull.full_snapshot_progress completed=$committedPullItems high_watermark=${page.highWatermark} cursor=${page.pageCursor}',
          );
        }
      }

      if (page.done ||
          page.continuationToken == null ||
          page.continuationToken!.isEmpty) {
        break;
      }

      if (page.pageCursor == lastPageCursor &&
          page.continuationToken == lastContinuationToken) {
        perfLog(
          'sync.pull.repeated_page page=$pagesPulled cursor=${page.pageCursor} items=${page.items.length} error_code=cursor_token_unchanged',
        );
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
    if (stateNotifier.value != SyncState.error &&
        SettingsStore.syncProgressStage == 'pull') {
      SettingsStore.syncPullProgress = 0;
      SettingsStore.syncPullTotal = 0;
    }

    return (imported: totalImported, tombstones: appliedTombstones);
  }

  Future<bool> _executePushPhase() async {
    Map<String, int>? localAttachmentCounts;
    while (true) {
      final pending = await _outbox.getPending();
      if (pending.isEmpty) {
        if (localAttachmentCounts == null) {
          debugPrint('[SyncEngine] PUSH phase: no pending outbox mutations.');
        }
        break;
      }
      debugPrint(
        '[SyncEngine] PUSH phase: ${pending.length} pending mutation(s) loaded.',
      );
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
      final attachmentChangedRecordIds = <String>{};
      final localAttachmentManifests = <String, List<Map<String, dynamic>>>{};
      for (final mutation in batch) {
        if (mutation.op == 'put' &&
            (localAttachmentCounts?.containsKey(mutation.itemId) ?? false)) {
          final attCount = localAttachmentCounts?[mutation.itemId] ?? 0;
          final priorManifest = await SyncVersionStore.instance
              .getAttachmentManifest(mutation.itemId);
          // Fast-path: a new record (baseVersion == 0) or unchanged record with
          // zero attachments needs no Rust manifest lookup, no HTTPS reconcile
          // round-trip, and no SharedPreferences write.
          if (attCount == 0 &&
              mutation.baseVersion == 0 &&
              (priorManifest == null || priorManifest.isEmpty)) {
            continue;
          }
          mutationBaseVersionByRecord[mutation.itemId] = mutation.baseVersion;
          final manifestWatch = Stopwatch()..start();
          final localManifest = await _readAttachmentManifest(mutation.itemId);
          manifestWatch.stop();
          perfLog(
            'sync.attachment.manifest elapsed_ms=${manifestWatch.elapsedMilliseconds} items=${localManifest.length}',
          );
          localAttachmentManifests[mutation.itemId] = localManifest;
          List<String> attachmentSignature(
            List<Map<String, dynamic>> manifest,
          ) =>
              manifest
                  .map((item) => '${item['attachment_id']}:${item['size']}')
                  .toList()
                ..sort();
          if (attCount > 0 ||
              (priorManifest != null && priorManifest.isNotEmpty) ||
              (mutation.baseVersion > 0 && priorManifest == null) ||
              (priorManifest != null &&
                  !listEquals(
                    attachmentSignature(priorManifest),
                    attachmentSignature(localManifest),
                  ))) {
            attachmentChangedRecordIds.add(mutation.itemId);
          }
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
        } else if (matchesSyncErrorCode(e, SyncErrorCode.deleteProofRequired)) {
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
      final pushVersionUpdates = <rust.SyncPullVersionUpdate>[];
      final successfulRecordPuts = <String>{};
      final versionConflicts = <(SyncMutation, int?)>[];
      final goneConflicts = <(SyncMutation, int?)>[];

      var keyRotated = false;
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
              (status == 'applied' ||
                  status == 'duplicate' ||
                  status == 'idempotent')) {
            batchVersionUpdates[mut.itemId] = version;
            pushVersionUpdates.add(
              rust.SyncPullVersionUpdate(
                itemId: mut.itemId,
                version: version,
                deleted: mut.op == 'delete',
              ),
            );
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
              status == 'stale') {
            appliedIds.add(opId);
          } else if (status == 'conflict' && mut?.op == 'delete') {
            // Server reports `conflict` for a delete of an item that does not
            // exist remotely with base_version=0. There is nothing to remove;
            // acknowledging avoids an infinite push-stall loop.
            appliedIds.add(opId);
          } else if (status == 'base_version_conflict' && mut != null) {
            versionConflicts.add((mut, version));
          } else if ((status == 'item_deleted' || status == 'item_gone') &&
              mut != null) {
            goneConflicts.add((mut, version));
          } else if (status == 'unsupported_key_version') {
            keyRotated = true;
          }
        }
      }
      // The server refused our key version: the account key was rotated
      // elsewhere. The refused edits stay in the outbox for after re-pairing.
      if (keyRotated) {
        throw SyncKeyRotatedError(heldKeyVersion: SyncCrypto.activeKeyVersion);
      }

      // A push assigns new server seqs but must never advance the pull
      // watermark: another device may have written between our pull and push,
      // and jumping to the returned seq would skip that write. Use the response
      // only as a contiguity signal; the next pull discovers every write in
      // seq order, including our own (which are skipped by exact-version match).
      final pushWatermark = (response['new_watermark'] as num?)?.toInt();
      final localWatermark = SettingsStore.syncWatermarkSeq;
      if (pushWatermark != null) {
        final appliedSeqCount = results
            .where((result) => result['status'] == 'applied')
            .length;
        perfLog(
          'sync.push.contiguity new_watermark=$pushWatermark local_watermark=$localWatermark applied=$appliedSeqCount contiguous=${pushWatermark == localWatermark + appliedSeqCount}',
        );
        if (pushWatermark < localWatermark) {
          _setSyncError(
            'Server watermark rolled back after push ($pushWatermark < $localWatermark)',
          );
          return false;
        }
      }

      // P1-1: preserve the losing edit. A stale base_version / gone item
      // materializes the authoritative remote value as a local-only conflict
      // copy, freezes the live item at the local value, acknowledges the
      // outbox entry (no retry loop), and surfaces the unresolved banner.
      var needsFullPullReconcile = false;
      var rebaseDeferred = false;
      final conflictWork = <(SyncMutation, int?, bool)>[
        for (final entry in versionConflicts) (entry.$1, entry.$2, false),
        for (final entry in goneConflicts) (entry.$1, entry.$2, true),
      ];
      for (final (mut, serverVersion, remoteGone) in conflictWork) {
        try {
          final outcome = await _handlePushConflict(
            mut,
            serverVersion,
            remoteGone: remoteGone,
          );
          switch (outcome) {
            case _ConflictOutcome.handled:
              appliedIds.add(mut.operationId);
              break;
            case _ConflictOutcome.reconcileFromServer:
              needsFullPullReconcile = true;
              rebaseDeferred = true;
              break;
            case _ConflictOutcome.deferred:
              rebaseDeferred = true;
              break;
          }
        } catch (e) {
          rebaseDeferred = true;
          debugPrint(
            '[SyncEngine] Deferred conflict handling for ${mut.itemId}: $e',
          );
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
      final recordsToReconcile = successfulRecordPuts
          .where(attachmentChangedRecordIds.contains)
          .toList();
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

      if (pushVersionUpdates.isNotEmpty && RustLib.instance.initialized) {
        try {
          await rust.syncDigestApplyUpdates(updates: pushVersionUpdates);
        } catch (e) {
          debugPrint('[SyncEngine] Failed to update digest after push: $e');
        }
      }
      if (batchVersionUpdates.isNotEmpty) {
        await SyncVersionStore.instance.setVersions(batchVersionUpdates);
      }
      for (final recordId in successfulRecordPuts) {
        if (attachmentIdsByRecord.containsKey(recordId)) {
          await SyncVersionStore.instance.setAttachmentManifest(
            recordId,
            localAttachmentManifests[recordId] ?? const [],
          );
        }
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

  Future<_ConflictOutcome> _handlePushConflict(
    SyncMutation mut,
    int? serverVersion, {
    required bool remoteGone,
  }) async {
    // Folders keep the deterministic local-wins rebase (no record copy).
    final folders = await VaultService.instance.listFolders();
    if (folders.any((folder) => folder.uuid == mut.itemId)) {
      return _rebaseFolderConflict(mut, serverVersion);
    }

    final knownServerVer =
        serverVersion ?? SyncVersionStore.instance.getVersion(mut.itemId);
    if (serverVersion == null && !remoteGone) {
      // Older server did not include the losing version; reconcile from the
      // authoritative checkpoint instead of guessing.
      return _ConflictOutcome.reconcileFromServer;
    }

    var remoteDeleted = remoteGone;
    String? remoteBlob;
    int remoteKeyVersion = SyncCrypto.activeKeyVersion;
    int remoteVersion = knownServerVer;
    if (!remoteDeleted) {
      try {
        final remote = await _client.getSyncItem(mut.itemId);
        remoteDeleted = remote['deleted'] as bool? ?? false;
        remoteVersion = (remote['version'] as num?)?.toInt() ?? knownServerVer;
        remoteKeyVersion =
            (remote['key_version'] as num?)?.toInt() ??
            SyncCrypto.activeKeyVersion;
        remoteBlob = remote['blob'] as String?;
      } on HttpException catch (e) {
        if (syncErrorCode(e) == SyncErrorCode.httpError &&
            e.message.contains('404')) {
          remoteDeleted = true;
        } else if (matchesSyncErrorCode(e, SyncErrorCode.itemGone)) {
          remoteDeleted = true;
        } else {
          return _ConflictOutcome.deferred;
        }
      }
    }

    String? copyUuid;
    if (!remoteDeleted && remoteBlob != null && remoteBlob.isNotEmpty) {
      if (RustLib.instance.initialized) {
        final syncKey = SyncCrypto.instance.getSyncKey(
          keyVersion: remoteKeyVersion,
        );
        try {
          // A stale base_version=0 re-import of a record that is already on
          // the server is a duplicate, not a real concurrent edit. Compare the
          // decrypted plaintext in Rust (no plaintext crosses the bridge) and
          // heal silently: adopt the server version, acknowledge the stale
          // mutation, and remove any conflict copy created by an earlier run.
          bool plaintextDiffers;
          try {
            plaintextDiffers = await rust.syncRecordConflicts(
              itemId: mut.itemId,
              version: remoteVersion,
              keyVersion: remoteKeyVersion,
              blob: remoteBlob,
              accountId: SyncCrypto.instance.accountId,
              syncKey: syncKey,
            );
          } catch (e) {
            // If comparison fails, preserve the safe behavior: materialize a
            // conflict copy rather than risk losing a real concurrent edit.
            debugPrint(
              '[SyncEngine] Conflict comparison failed for ${mut.itemId}: $e',
            );
            plaintextDiffers = true;
          }
          if (!plaintextDiffers) {
            final existingConflict = SyncConflictStore.instance.getConflict(
              mut.itemId,
            );
            if (existingConflict != null) {
              if (existingConflict.conflictedCopyUuid.isNotEmpty) {
                try {
                  await VaultService.instance.deleteRecord(
                    existingConflict.conflictedCopyUuid,
                  );
                } catch (e) {
                  debugPrint(
                    '[SyncEngine] Could not remove stale conflict copy ${existingConflict.conflictedCopyUuid}: $e',
                  );
                }
              }
              await SyncConflictStore.instance.dismissConflict(mut.itemId);
            }
            await SyncVersionStore.instance.setVersion(
              mut.itemId,
              remoteVersion,
            );
            perfLog(
              'sync.conflict.deduplicated item=${mut.itemId} remote_version=$remoteVersion action=acknowledge_and_adopt_version',
            );
            return _ConflictOutcome.handled;
          }

          copyUuid = await rust.syncMaterializeConflictCopy(
            itemId: mut.itemId,
            version: remoteVersion,
            keyVersion: remoteKeyVersion,
            blob: remoteBlob,
            accountId: SyncCrypto.instance.accountId,
            syncKey: syncKey,
            titleSuffix: '(Conflicted Copy)',
          );
        } finally {
          syncKey.fillRange(0, syncKey.length, 0);
        }
      }
    }

    String originalTitle = 'Untitled';
    if (mut.op == 'put') {
      try {
        originalTitle = (await VaultService.instance.getRecord(mut.itemId))
            .title;
      } catch (_) {}
    }
    await SyncConflictStore.instance.recordConflict(
      originalUuid: mut.itemId,
      originalTitle: originalTitle,
      conflictedCopyUuid: copyUuid ?? '',
      remoteVersion: remoteVersion,
    );
    perfLog(
      'sync.conflict.preserved item=${mut.itemId} op=${mut.op} remote_version=$remoteVersion gone=$remoteDeleted copy_created=${copyUuid != null}',
    );
    // The live item stays at the local value until the user resolves it.
    // Acknowledge the outbox entry so it does not retry forever.
    return _ConflictOutcome.handled;
  }

  Future<_ConflictOutcome> _rebaseFolderConflict(
    SyncMutation mut,
    int? serverVersion,
  ) async {
    final knownServerVer =
        serverVersion ?? SyncVersionStore.instance.getVersion(mut.itemId);
    if (knownServerVer <= mut.baseVersion) {
      return _ConflictOutcome.reconcileFromServer;
    }
    try {
      if (mut.op == 'put') {
        final folders = await VaultService.instance.listFolders();
        final folder = folders.cast<rust.Folder?>().firstWhere(
          (f) => f?.uuid == mut.itemId,
          orElse: () => null,
        );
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
          final rebasedBlob = await SyncCrypto.instance.encryptItemBlob(
            jsonBytes: utf8.encode(jsonEncode(folderPayload)),
            itemId: mut.itemId,
            newItemVersion: knownServerVer + 1,
            keyVersion: SyncCrypto.writeKeyVersion,
          );
          await _outbox.enqueue(
            op: 'put',
            itemId: mut.itemId,
            baseVersion: knownServerVer,
            keyVersion: SyncCrypto.writeKeyVersion,
            blob: rebasedBlob,
          );
        }
      } else if (mut.op == 'delete') {
        await _outbox.enqueue(
          op: 'delete',
          itemId: mut.itemId,
          baseVersion: knownServerVer,
        );
      }
      await SyncVersionStore.instance.setVersion(mut.itemId, knownServerVer);
      return _ConflictOutcome.handled;
    } catch (e) {
      debugPrint('[SyncEngine] Failed to rebase folder ${mut.itemId}: $e');
      return _ConflictOutcome.deferred;
    }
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
    final syncKey = crypto.getSyncKey(keyVersion: SyncCrypto.writeKeyVersion);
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
          keyVersion: SyncCrypto.writeKeyVersion,
          syncKey: syncKey,
        );
        if (envelope.isEmpty ||
            envelope.length > _maxSyncedAttachmentEnvelopeBytes) {
          throw const FormatException('Attachment envelope size is invalid.');
        }
        preparedChunk.add((attachmentId: attachmentId, envelope: envelope));
      }

      await Future.wait(
        preparedChunk.map((item) async {
          final watch = Stopwatch()..start();
          final bytes = item.envelope.length;
          try {
            await _client.putAttachment(
              recordId: recordId,
              attachmentId: item.attachmentId,
              keyVersion: SyncCrypto.writeKeyVersion,
              envelope: item.envelope,
            );
            _attachmentUploadCount++;
            _attachmentBytesUploaded += bytes;
            perfLog(
              'sync.attachment.upload bytes=$bytes elapsed_ms=${watch.elapsedMilliseconds} error_code=none',
            );
          } catch (error) {
            perfLog(
              'sync.attachment.upload bytes=$bytes elapsed_ms=${watch.elapsedMilliseconds} error_code=${error.runtimeType}',
            );
            rethrow;
          }
        }),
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
        chunk.map((value) async {
          final watch = Stopwatch()..start();
          try {
            final response = await _client.getAttachment(
              recordId: recordId,
              attachmentId: value.attachmentId,
            );
            final bytes = utf8.encode(response['blob'] as String? ?? '').length;
            _attachmentDownloadCount++;
            _attachmentBytesDownloaded += bytes;
            perfLog(
              'sync.attachment.download bytes=$bytes elapsed_ms=${watch.elapsedMilliseconds} error_code=none',
            );
            return response;
          } catch (error) {
            perfLog(
              'sync.attachment.download elapsed_ms=${watch.elapsedMilliseconds} error_code=${error.runtimeType}',
            );
            rethrow;
          }
        }),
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
        final baseVersion = SyncVersionStore.instance.getVersion(uuid);
        final nextVersion = baseVersion + 1;
        final blob = await SyncCrypto.instance.encryptRecordBlob(
          itemId: uuid,
          newItemVersion: nextVersion,
          keyVersion: SyncCrypto.writeKeyVersion,
        );
        await recordMutation(
          op: 'put',
          itemId: uuid,
          baseVersion: baseVersion,
          keyVersion: SyncCrypto.writeKeyVersion,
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
          keyVersion: SyncCrypto.writeKeyVersion,
        );
        await recordMutation(
          op: 'put',
          itemId: uuid,
          baseVersion: baseVersion,
          keyVersion: SyncCrypto.writeKeyVersion,
          blob: blob,
        );
      }
    } catch (e) {
      debugPrint('[SyncEngine] Error enqueuing folder mutation for $uuid: $e');
    }
  }
}
