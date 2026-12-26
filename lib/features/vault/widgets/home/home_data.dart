part of '../../screens/vault_home_screen.dart';

// Vault home: loading records, recents, trash count and folders.

extension _VaultHomeData on _VaultHomeScreenState {
  (Map<String, int>, List<rust.RecordListItem>) _dashboardStatsFor(
    List<rust.RecordListItem> all,
    String? folder,
  ) {
    if (identical(all, _cachedDashboardAll) &&
        folder == _cachedDashboardFolder) {
      return (_cachedDashboardCounts, _cachedDashboardRecent);
    }
    final counts = <String, int>{};
    final top5 = <rust.RecordListItem>[];
    for (final r in all) {
      if (folder != null && r.folderUuid != folder) continue;
      counts['all'] = (counts['all'] ?? 0) + 1;
      if (hasFavorite(r)) counts['favorite'] = (counts['favorite'] ?? 0) + 1;
      if (r.recordType == 'login' || r.recordType == 'authenticator') {
        counts['login'] = (counts['login'] ?? 0) + 1;
      }
      if (hasPasskey(r)) counts['passkey'] = (counts['passkey'] ?? 0) + 1;
      if (hasTwoFactor(r)) {
        counts['authenticator'] = (counts['authenticator'] ?? 0) + 1;
      }
      if (r.recordType != 'login' &&
          r.recordType != 'authenticator' &&
          r.recordType != 'passkey') {
        counts[r.recordType] = (counts[r.recordType] ?? 0) + 1;
      }
      // Maintain top 5 most recently updated records in O(1) per item.
      if (top5.length < 5 || r.updatedAt.compareTo(top5.last.updatedAt) > 0) {
        var idx = top5.length;
        while (idx > 0 && r.updatedAt.compareTo(top5[idx - 1].updatedAt) > 0) {
          idx--;
        }
        top5.insert(idx, r);
        if (top5.length > 5) top5.removeLast();
      }
    }
    _cachedDashboardAll = all;
    _cachedDashboardFolder = folder;
    _cachedDashboardCounts = counts;
    _cachedDashboardRecent = top5;
    return (counts, top5);
  }

  Future<void> _loadRecentUsed() async {
    List<String> ids;
    try {
      ids = await UsageService.instance.recentlyUsed(limit: 12);
    } catch (_) {
      return; // usage only orders the strip; never break the dashboard
    }
    if (!mounted || listEquals(ids, _recentUsedIds)) return;
    _setState(() => _recentUsedIds = ids);
  }

  /// Up to [limit] recently used items in [folder] (null: all folders).
  /// Before anything has been used, the recently edited ones stand in.
  List<rust.RecordListItem> _recentlyUsed(
    List<rust.RecordListItem> all,
    String? folder, {
    List<rust.RecordListItem> fallback = const [],
    int limit = 5,
  }) {
    if (_recentUsedIds.isEmpty) return fallback;
    final byId = {for (final r in all) r.uuid: r};
    final out = <rust.RecordListItem>[];
    for (final id in _recentUsedIds) {
      final r = byId[id];
      if (r == null || (folder != null && r.folderUuid != folder)) continue;
      out.add(r);
      if (out.length == limit) break;
    }
    return out.isEmpty ? fallback : out;
  }

  Future<void> _loadRecords() async {
    final started = Stopwatch()..start();
    _setLoading(true);
    try {
      // UnlockScreen already loads the live projection before routing here.
      // Reusing it avoids a second full-vault decrypt/bridge round trip for
      // large vaults. An empty projec12tion still needs one query because an
      // empty vault is a valid loaded state.
      final cachedRecords = ref.read(recordsProvider);
      if (cachedRecords.isNotEmpty) {
        _publishRecords(cachedRecords);
        debugPrint(
          '[VaultHome] reused ${cachedRecords.length} cached records in '
          '${started.elapsedMilliseconds}ms',
        );
      } else {
        await _refreshList();
      }
      if (cachedRecords.isNotEmpty) {
        unawaited(_loadTrashCount());
      }
      _setLoading(false);
      // Keep the dashboard's expiry warning current without making the first
      // record list wait for the full security audit.
      if (mounted) {
        unawaited(_loadMonitorData(ref.read(recordsProvider)));
      }
      debugPrint(
        '[VaultHome] dashboard records ready in '
        '${started.elapsedMilliseconds}ms',
      );
      perfLog('vaultHome.dashboardReady in ${started.elapsedMilliseconds}ms');
    } catch (_) {
      if (mounted) {
        AppToast.snack(
          context,
          const SnackBar(
            content: Text(
              "Couldn't load your vault. It retries when you "
              "come back to the vault.",
            ),
          ),
        );
      }
      _setLoading(false);
    }

    var savedCount = 0;
    var conflicts = <AutofillSaveConflict>[];
    var folderChoices = <AutofillFolderChoice>[];
    try {
      final pending = await processPendingAutofillSaves();
      savedCount = pending.savedCount;
      conflicts = pending.conflicts;
      folderChoices = pending.folderChoices;
    } catch (_) {
      // The vault is already usable; pending autofill work can retry later.
    }

    for (final conflict in conflicts) {
      try {
        if (!mounted) {
          await _requeueConflict(conflict);
          continue;
        }
        await _confirmConflict(conflict);
      } catch (_) {
        // Already dequeued on the Android side; an escaping write (vault
        // re-locked, record vanished) must not silently drop the capture.
        await _requeueConflict(conflict);
      }
    }
    for (final choice in folderChoices) {
      try {
        if (!mounted) {
          await _requeueFolderChoice(choice);
          continue;
        }
        await _fileFolderChoice(choice);
      } catch (_) {
        await _requeueFolderChoice(choice);
      }
    }
    if (!mounted) return;
    if (conflicts.isNotEmpty || folderChoices.isNotEmpty) {
      try {
        await _refreshList();
      } catch (_) {}
    }
    if (!mounted || savedCount == 0) return;
    AppToast.snack(
      context,
      SnackBar(
        content: Text(
          'Saved $savedCount credential${savedCount > 1 ? "s" : ""} captured from autofill.',
        ),
      ),
    );
  }

  Future<void> _refreshList() async {
    final started = Stopwatch()..start();
    final records = await VaultService.instance.listRecords();
    if (!mounted) return;
    _publishRecords(records);
    // These are independent full-vault reads. Keep them off the critical
    // path so counts and cards appear as soon as the primary list is ready.
    debugPrint(
      '[VaultHome] listRecords returned ${records.length} records in '
      '${started.elapsedMilliseconds}ms',
    );
    unawaited(_loadTrashCount());
  }

  void _publishRecords(List<rust.RecordListItem> records) {
    ref.read(recordsProvider.notifier).state = records;
    if (_foldersLoaded) {
      unawaited(_migrateRootRecords());
    }
    if (ref.read(websiteIconsEnabledProvider)) {
      FaviconCache.instance.warm(
        records
            .map((r) => extractDomain(r.primaryUri, title: r.title))
            .whereType<String>()
            .toSet(),
      );
    }
  }

  /// A restore or purge in the embedded trash: recount, and once the trash
  /// is empty leave the section (its sidebar item disappears with it).
  Future<void> _afterTrashChange() async {
    await _loadTrashCount();
    if (mounted && _trashCount == 0 && _currentTab == _HomeTab.trash) {
      _setState(() => _currentTab = _HomeTab.vault);
    }
  }

  /// Reads the Recently deleted count for the dashboard's trash card. A
  /// locked or failing trash lookup simply leaves the card hidden.
  Future<void> _loadTrashCount() async {
    final started = Stopwatch()..start();
    try {
      final items = await VaultService.instance.listTrashedRecords();
      debugPrint(
        '[VaultHome] trash count ${items.length} ready in '
        '${started.elapsedMilliseconds}ms',
      );
      if (!mounted || _trashCount == items.length) return;
      _setState(() => _trashCount = items.length);
    } catch (_) {
      // No trash (or trash unavailable) — the card stays off the dashboard.
    }
  }

  /// Refreshes the folder tree. Called on load and after the editor may have
  /// created, renamed or deleted a folder.
  Future<void> _loadFolders() async {
    try {
      final folders = await VaultService.instance.listFolders();
      if (!mounted) return;
      debugPrint('[VaultHome] folders: ${folders.map((f) => f.name).toList()}');
      _setState(() {
        _folders = folders;
        _foldersLoaded = true;
        _favoriteFolderUuids
          ..clear()
          ..addAll(folders.where((f) => f.favorite).map((f) => f.uuid));
        // A folder deleted elsewhere must not leave the tab pointing at it.
        if (_currentFolder != null &&
            !folders.any((f) => f.uuid == _currentFolder)) {
          _currentFolder = null;
        }
        final records = ref.read(recordsProvider);
        // A lone folder is the vault's identity: the tab opens straight into
        // it — including an empty one, so a fresh vault starts on its default
        // folder rather than on a scope its own menu does not offer.
        final only = folders.length == 1 ? folders.first : null;
        if (only != null &&
            (records.isEmpty ||
                records.every((record) => record.folderUuid == only.uuid))) {
          _currentFolder = only.uuid;
        }
      });
      unawaited(_migrateRootRecords());
    } catch (e) {
      // Nothing could be read (a vault still on the v1 format, unlocked
      // without its migration): report the read as settled so the header
      // renders instead of waiting forever.
      debugPrint('[VaultHome] listFolders failed: $e');
      if (mounted) _setState(() => _foldersLoaded = true);
    }
  }

  /// Files any record still sitting at the vault root into the default
  /// folder. Nothing in the UI creates a root record anymore; this clears
  /// out vaults from before folders became mandatory, and records that
  /// somehow arrive root-less. Runs after every folder load — a no-op once
  /// nothing is left at the root.
  Future<void> _migrateRootRecords() async {
    if (_rootMigrationRunning) return;
    if (!VaultService.instance.isUnlocked()) return;
    _rootMigrationRunning = true;
    try {
      final target = defaultFolderUuid(_folders);
      if (target == null) return;
      final roots = ref
          .read(recordsProvider)
          .where((r) => r.folderUuid == null)
          .toList();
      if (roots.isEmpty) return;
      var moved = 0;
      // Local folder-filing is a display normalization, not a user edit.
      // Never enqueue synced pushes for it, otherwise devices with different
      // default folder UUIDs ping-pong every root record and trigger conflict
      // storms.
      await SyncEngine.instance.runWithoutLocalEnqueue(() async {
        for (final root in roots) {
          if (!VaultService.instance.isUnlocked()) return;
          try {
            final record = await VaultService.instance.getRecord(root.uuid);
            await VaultService.instance.updateRecord(
              withFolder(record, target),
            );
            moved++;
          } catch (e) {
            debugPrint(
              '[VaultHome] migrate root record ${root.uuid} failed: $e',
            );
          }
        }
      });
      if (moved == 0) return;
      debugPrint('[VaultHome] filed $moved root record(s) into $target');
      if (VaultService.instance.isUnlocked()) {
        final records = await VaultService.instance.listRecords();
        if (mounted) _publishRecords(records);
        // An open record (the detail pane) re-reads itself, so a record a
        // sync just brought in folder-less shows the folder it was filed
        // into. The list is already up to date, so the next pass here finds
        // nothing at the root and stops.
        SyncEngine.instance.syncRevisionNotifier.value++;
      }
    } catch (e) {
      debugPrint('[VaultHome] migrateRootRecords error: $e');
    } finally {
      _rootMigrationRunning = false;
    }
  }

  rust.Folder? _folderById(String? uuid) {
    if (uuid == null) return null;
    for (final folder in _folders) {
      if (folder.uuid == uuid) return folder;
    }
    return null;
  }

  /// `Work / AWS` for a folder, walking the encrypted parent links.
  String _folderPath(rust.Folder folder) {
    final parts = <String>[folder.name];
    var parent = folder.parentUuid;
    var hops = 0;
    while (parent != null && hops++ < 32) {
      final found = _folderById(parent);
      if (found == null) break;
      parts.insert(0, found.name);
      parent = found.parentUuid;
    }
    return parts.join(' / ');
  }
}
