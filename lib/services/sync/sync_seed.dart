part of 'sync_engine.dart';

/// The first sync of a vault: seed the outbox from local records.
extension _SyncSeed on SyncEngine {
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

  /// Implementation of [SyncEngine.seedOutboxFromVault].
  Future<int> _seedOutboxFromVault() async {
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
}
