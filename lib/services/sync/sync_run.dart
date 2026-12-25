part of 'sync_engine.dart';

/// One sync run: pull, push, attachments and error handling.
extension _SyncRun on SyncEngine {
  /// Implementation of [SyncEngine.triggerSync].
  Future<void> _triggerSync({bool silent = true}) async {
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
    var retriedAfterBusyDatabase = false;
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
          if (SyncEngine.isDeviceRevokedOrUnauthorized(e)) {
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
          // Another part of the app held the database for longer than the
          // busy timeout: nothing for the person to do, so try once more.
          if (!retriedAfterBusyDatabase && isBusyDatabaseError(e)) {
            retriedAfterBusyDatabase = true;
            await Future<void>.delayed(const Duration(seconds: 2));
            continue;
          }
          _setSyncError(syncUnexpectedErrorMessage(e));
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
}
