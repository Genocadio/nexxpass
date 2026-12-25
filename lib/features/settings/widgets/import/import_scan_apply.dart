part of '../import_data_dialog.dart';

// Import dialog: scan, conflict decisions, plan and apply, and the
// destination folder.

extension _ImportScanApply on _ImportDataDialogState {
  /// Reads the export without writing, then either asks about duplicates or —
  /// when there are none — imports everything straight away.
  Future<void> _scanAndReviewOrApply({required Uint8List payloadBytes}) async {
    if (_folders.isEmpty) return;
    _scannedBytes = payloadBytes;
    _setState(() {
      _loading = true;
      _errorMessage = null;
      _importResult = null;
      _scan = null;
      _resolved.clear();
      _skipAll = false;
      _mergeAll = false;
      _groupByExport = true;
    });

    try {
      final scan = await VaultService.instance.scanImport(
        payload: payloadBytes,
        format: rust.ImportFormat.autoDetect,
      );
      if (!mounted) return;

      // Re-read the folders: the scan is the last moment a choice can be
      // made without having written anything.
      await _loadFolders();
      if (!mounted) return;

      final grouping = scan.folderNames.isNotEmpty && _folders.isNotEmpty;

      if (grouping || _folders.length > 1) {
        // Either the export carries folder names worth asking about, or the
        // vault holds more than one folder — and nothing has been written
        // yet, so ask before the data lands.
        _setState(() {
          _scan = scan;
          _destinationFolderUuid = _defaultDestination();
          _groupByExport = grouping;
          _awaitingFolderChoice = true;
          _loading = false;
        });
        return;
      }
      _destinationFolderUuid = _defaultDestination();

      if (scan.duplicateCount == 0) {
        // Nothing to ask about — every record is new, so write them all.
        await _applyPlan(payloadBytes, [
          for (final c in scan.candidates)
            rust.ImportPlanEntry(
              index: c.index,
              action: rust.ImportAction.insert,
            ),
        ]);
        return;
      }

      _setState(() {
        _scan = scan;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        _setState(() {
          _errorMessage = _describeError(e);
          _loading = false;
        });
      }
    }
  }

  /// Turn the scan plus the decisions made so far into a per-record plan.
  List<rust.ImportPlanEntry> _buildPlan() {
    final scan = _scan;
    if (scan == null) return const [];
    final plan = <rust.ImportPlanEntry>[];
    for (final c in scan.candidates) {
      if (c.existing == null) {
        plan.add(
          rust.ImportPlanEntry(
            index: c.index,
            action: rust.ImportAction.insert,
          ),
        );
        continue;
      }
      final action = _actionFor(c);
      plan.add(
        rust.ImportPlanEntry(
          index: c.index,
          action: action,
          mergeUuid: action == rust.ImportAction.merge
              ? c.existing!.uuid
              : null,
        ),
      );
    }
    return plan;
  }

  Future<void> _applyPlan(
    Uint8List payloadBytes,
    List<rust.ImportPlanEntry> forcedPlan,
  ) async {
    final plan = forcedPlan.isNotEmpty ? forcedPlan : _buildPlan();

    _setState(() {
      _loading = true;
      _errorMessage = null;
      _importResult = null;
    });

    try {
      final result = await VaultService.instance.applyImport(
        payload: payloadBytes,
        format: rust.ImportFormat.autoDetect,
        plan: plan,
        folderUuid: _destinationFolderUuid,
        groupByExportFolder: _groupByExport,
      );

      // Refresh records list in memory
      try {
        final records = await VaultService.instance.listRecords();
        if (mounted) {
          ref.read(recordsProvider.notifier).state = records;
          ref.read(foldersRevisionProvider.notifier).state++;
        }
      } catch (_) {}

      if (mounted) {
        _setState(() {
          _importResult = result;
          _scan = null;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        _setState(() {
          _errorMessage = _describeError(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadFolders() async {
    try {
      final folders = await VaultService.instance.listFolders();
      if (!mounted) return;
      _setState(() {
        _folders = folders;
        _foldersLoaded = true;
      });
    } catch (_) {
      // A v1 vault has no folder table; report it as "no folder yet" so the
      // gate explains what is missing instead of failing at write time.
      if (mounted) _setState(() => _foldersLoaded = true);
    }
  }

  /// The folder the import lands in when nobody was asked: the same default
  /// the rest of the app uses — the starred folder, else the oldest.
  String? _defaultDestination() => defaultFolderUuid(_folders);

  List<rust.Folder> _sortedFolders() => _folders.toList()
    ..sort(
      (a, b) =>
          _folderPath(a).toLowerCase().compareTo(_folderPath(b).toLowerCase()),
    );

  /// `Work / AWS` for a folder, walking the encrypted parent links.
  String _folderPath(rust.Folder folder) {
    final parts = <String>[folder.name];
    var parent = folder.parentUuid;
    var hops = 0;
    while (parent != null && hops++ < 32) {
      final target = _folders.where((f) => f.uuid == parent);
      if (target.isEmpty) break;
      final found = target.first;
      parts.insert(0, found.name);
      parent = found.parentUuid;
    }
    return parts.join(' / ');
  }

  /// The user picked a destination: carry on with the duplicate review, or
  /// — when there is nothing to review — write the batch straight away.
  Future<void> _chooseDestination(String? folderUuid) async {
    if (_loading) return;
    final scan = _scan;
    final bytes = _scannedBytes;
    if (scan == null || bytes == null) return;
    final applyNow = scan.duplicateCount == 0;
    _setState(() {
      _destinationFolderUuid = folderUuid;
      _awaitingFolderChoice = false;
      if (applyNow) _loading = true;
    });
    if (!applyNow) return;
    await _applyPlan(bytes, [
      for (final c in scan.candidates)
        rust.ImportPlanEntry(index: c.index, action: rust.ImportAction.insert),
    ]);
  }

  String _describeError(Object e) {
    if (e is StorageError) return e.detail;
    if (e is InvalidRecordError) return e.detail;
    if (e is CryptoError) return e.detail;
    return e.toString().replaceFirst('Exception: ', '');
  }

  void _resolveCurrent(rust.ImportAction action) {
    final current = _currentConflict;
    if (current == null || _loading) return;
    _setState(() => _resolved[current.index] = action);
    if (_currentConflict == null) {
      // Last conflict decided — write it out without another click.
      final bytes = _scannedBytes;
      if (bytes != null) _applyPlan(bytes, const []);
    }
  }

  void _setSkipAll(bool? value) {
    if (_loading) return;
    _setState(() {
      _skipAll = value ?? false;
      // Bulk choices answer the same question, so only one can be on.
      if (_skipAll) _mergeAll = false;
    });
  }

  void _setMergeAll(bool? value) {
    if (_loading) return;
    _setState(() {
      _mergeAll = value ?? false;
      if (_mergeAll) _skipAll = false;
    });
  }

  /// Creates the folder an import is waiting for, then lets the dialog carry
  /// on with whatever the user had already picked.
  Future<void> _createFolderForImport() async {
    final name = await promptNewFolderName(context);
    if (name == null || !mounted) return;
    try {
      await VaultService.instance.addFolder(name: name, parentUuid: null);
    } on VaultError catch (e) {
      if (mounted) _setState(() => _errorMessage = e.userMessage);
      return;
    }
    await _loadFolders();
  }
}
