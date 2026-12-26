part of 'sync_engine.dart';

/// Pull phase: fetch server pages, commit them atomically in Rust, apply
/// tombstones and acknowledge checkpoints.
extension _SyncPull on SyncEngine {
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
        if (SyncEngine.isDeviceRevokedOrUnauthorized(e)) rethrow;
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
        if (SyncEngine.isDeviceRevokedOrUnauthorized(e)) {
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
              if (SyncEngine.isDeviceRevokedOrUnauthorized(retryError)) rethrow;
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
              // A verified remote tombstone, not a local deletion: Rust must
              // not record it back for upload.
              await runWithoutLocalEnqueue(() async {
                final folderUuids = cachedFolderUuids ??=
                    (await VaultService.instance.listFolders())
                        .map((f) => f.uuid)
                        .toSet();
                if (folderUuids.remove(item.itemId)) {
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
                      folderUuids.remove(item.itemId);
                    } on FolderNotFoundError catch (_) {
                      debugPrint(
                        '[SyncEngine] Tombstone ${item.itemId} already applied; absent from both record and folder stores.',
                      );
                    }
                  }
                }
              });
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
}
