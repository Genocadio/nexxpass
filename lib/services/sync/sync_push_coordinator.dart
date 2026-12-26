part of 'sync_engine.dart';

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
/// SQLite's "database is locked" / "busy": another connection held the
/// vault past the busy timeout. Worth one quiet retry.
bool isBusyDatabaseError(Object error) {
  if (error is! rust_errors.NexxError_StorageError) return false;
  final m = error.field0.toLowerCase();
  return m.contains('database is locked') || m.contains('database is busy');
}

/// A sentence for the sync notice when a cycle fails in an unexpected way.
/// Never the raw exception text: that names internal types.
String syncUnexpectedErrorMessage(Object error) {
  if (error is rust_errors.NexxError_StorageError) {
    return 'Couldn\'t save synced changes on this device. '
        'NexxPass will try again.';
  }
  if (error is rust_errors.NexxError_CryptoError) {
    return 'A synced item couldn\'t be decrypted. NexxPass will try again.';
  }
  if (error is rust_errors.NexxError_VaultLocked) {
    return 'Sync paused because the vault locked.';
  }
  return 'Sync stopped unexpectedly. NexxPass will try again.';
}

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

/// Push phase: upload outbox mutations and resolve version conflicts.
extension _SyncPush on SyncEngine {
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
        if (SyncEngine.isDeviceRevokedOrUnauthorized(e)) {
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
}
