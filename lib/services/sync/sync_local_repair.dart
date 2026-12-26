part of 'sync_engine.dart';

rust.Record _copyRecordWithFolder(rust.Record record, String folderUuid) {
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
    environment: record.environment,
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

/// One-off local repairs: folder de-duplication, duplicate conflict
/// cleanup and reconciling items that never reached the outbox.
extension _SyncLocalRepair on SyncEngine {
  /// Implementation of [SyncEngine.deduplicateFolders].
  Future<int> _deduplicateFolders({bool force = false}) async {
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
}
