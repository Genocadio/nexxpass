part of '../../screens/vault_home_screen.dart';

// Vault home: active folder pill, folder actions and folder menu items.

extension _VaultHomeFolders on _VaultHomeScreenState {
  Widget _buildActiveFolderPill(ColorScheme scheme, {bool compact = false}) {
    // Still reading: no chip at all beats one that claims the wrong scope.
    if (!_foldersLoaded) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;

    // No folder left: the pill is no longer a scope, it is the way to make
    // the first one.
    if (_folders.isEmpty) {
      final chip = ActionChip(
        avatar: const Icon(Icons.create_new_folder_outlined, size: 18),
        label: const Text('Add folder'),
        backgroundColor: isDark
            ? AppPalette.surfaceDark.withValues(alpha: 0.82)
            : Colors.white.withValues(alpha: 0.90),
        side: BorderSide(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.2,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        onPressed: _createFolderFromHome,
      );

      if (compact) {
        return Center(
          child: FittedBox(fit: BoxFit.scaleDown, child: chip),
        );
      }
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: chip,
          ),
        ),
      );
    }

    final folder = _folderById(_currentFolder);
    final isFavorite =
        folder != null && _favoriteFolderUuids.contains(folder.uuid);
    final showFavorite = _folders.length > 1 && isFavorite;
    final label = folder == null ? 'All folders' : _folderPath(folder);
    // The pill says how many records the folder *holds*, so it never jumps
    // around with the list's search box or card scope.
    final count = ref
        .watch(recordsProvider)
        .where(
          (record) =>
              _currentFolder == null || record.folderUuid == _currentFolder,
        )
        .length;

    final chip = ActionChip(
      avatar: Icon(
        showFavorite ? Icons.folder_special_rounded : Icons.folder_rounded,
        size: 18,
        color: showFavorite
            ? AppColors.favorite
            : (isDark ? Colors.white70 : Colors.black87),
      ),
      label: Text(
        '$label  ·  $count',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 13,
          color: isDark ? Colors.white : AppColors.mainBlack,
        ),
      ),
      backgroundColor: isDark
          ? AppPalette.surfaceDark.withValues(alpha: 0.82)
          : Colors.white.withValues(alpha: 0.90),
      side: BorderSide(
        color: isDark
            ? Colors.white.withValues(alpha: 0.16)
            : Colors.black.withValues(alpha: 0.10),
        width: 1.2,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      elevation: 0,
      pressElevation: 1,
      onPressed: _showFolderMenu,
    );

    if (compact) {
      return Center(
        child: FittedBox(fit: BoxFit.scaleDown, child: chip),
      );
    }

    // Aligned with the search field above it, and never wider than it: a
    // deep path (`Work / AWS / Production`) clips rather than splitting the
    // chip across two lines.
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: chip,
        ),
      ),
    );
  }

  /// The star marks the *default* folder — where autofill saves and new
  /// records land when nothing else says otherwise — so at most one folder
  /// carries it. The vault enforces that in one transaction; this keeps
  /// the local caches in step optimistically and confirms with storage.
  Future<void> _toggleFolderFavorite(rust.Folder folder) async {
    final favorite = !_favoriteFolderUuids.contains(folder.uuid);
    _setState(() {
      if (favorite) {
        _favoriteFolderUuids
          ..clear()
          ..add(folder.uuid);
      } else {
        _favoriteFolderUuids.remove(folder.uuid);
      }
      _folders = [
        for (final f in _folders)
          f.favorite == _favoriteFolderUuids.contains(f.uuid)
              ? f
              : rust.Folder(
                  uuid: f.uuid,
                  name: f.name,
                  favorite: _favoriteFolderUuids.contains(f.uuid),
                  parentUuid: f.parentUuid,
                  createdAt: f.createdAt,
                  updatedAt: f.updatedAt,
                ),
      ];
    });

    try {
      await VaultService.instance.setFolderFavorite(
        uuid: folder.uuid,
        favorite: favorite,
      );
      await _loadFolders();
    } on VaultError catch (e) {
      await _loadFolders();
      if (mounted) {
        AppToast.snack(context, SnackBar(content: Text(e.userMessage)));
      }
    } catch (e) {
      await _loadFolders();
      if (mounted) {
        AppToast.snack(
          context,
          SnackBar(content: Text('Could not update folder: $e')),
        );
      }
    }
  }

  /// Creates a folder at the same level as the one currently being browsed
  /// (a sibling, sharing its parent; top-level when browsing the root), and
  /// reports whether one was actually created.
  Future<bool> _createFolderFromHome() async {
    final name = await promptNewFolderName(context);
    if (name == null || !mounted) return false;
    try {
      final uuid = await VaultService.instance.addFolder(
        name: name,
        parentUuid: _folderById(_currentFolder)?.parentUuid,
      );
      await _loadFolders();
      if (mounted) _setState(() => _currentFolder = uuid);
      return true;
    } on VaultError catch (e) {
      if (mounted) {
        AppToast.snack(context, SnackBar(content: Text(e.userMessage)));
      }
      return false;
    }
  }

  /// Deletes a folder after spelling out what happens to what was inside it:
  /// every record in the folder or any of its subfolders goes to Recently
  /// deleted (recoverable), and the subfolders go with the parent. The last
  /// folder goes too — the vault simply falls back to its "Add folder" state.
  Future<void> _deleteFolder(rust.Folder folder) async {
    final path = _folderPath(folder);
    // Count what stands to be trashed: records anywhere in the subtree.
    final subtree = <String>{folder.uuid};
    var grew = true;
    while (grew) {
      grew = false;
      for (final f in _folders) {
        if (f.parentUuid != null &&
            subtree.contains(f.parentUuid) &&
            !subtree.contains(f.uuid)) {
          subtree.add(f.uuid);
          grew = true;
        }
      }
    }
    final itemCount = ref
        .read(recordsProvider)
        .where((r) => subtree.contains(r.folderUuid))
        .length;
    final subfolderCount = subtree.length - 1;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        return _maybeBlur(
          sigma: 16,
          child: AlertDialog(
            backgroundColor: dark
                ? AppPalette.surfaceDark.withValues(alpha: 0.88)
                : Colors.white.withValues(alpha: 0.92),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              side: BorderSide(
                color: dark
                    ? Colors.white.withValues(alpha: 0.20)
                    : Colors.white.withValues(alpha: 0.88),
                width: 1.4,
              ),
            ),
            title: Text(
              'Delete "$path"?',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
                color: dark ? Colors.white : AppColors.mainBlack,
              ),
            ),
            content: Text(
              itemCount == 0 && subfolderCount == 0
                  ? 'This folder is empty and will be deleted.'
                  : [
                      if (itemCount > 0)
                        '$itemCount ${itemCount == 1 ? "item" : "items"} '
                            'will be moved to Recently deleted.',
                      if (subfolderCount > 0)
                        '$subfolderCount '
                            '${subfolderCount == 1 ? "subfolder" : "subfolders"} '
                            'will be deleted too.',
                    ].join(' '),
              style: TextStyle(
                color: dark
                    ? Colors.white70
                    : AppColors.mainBlack.withValues(alpha: 0.75),
                fontSize: 14,
                height: 1.4,
              ),
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              TextButton.icon(
                onPressed: () => Navigator.of(ctx).pop(false),
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: dark
                      ? Colors.white70
                      : AppColors.mainBlack.withValues(alpha: 0.7),
                ),
                label: Text(
                  'Cancel',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: dark
                        ? Colors.white70
                        : AppColors.mainBlack.withValues(alpha: 0.7),
                  ),
                ),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(ctx).colorScheme.error,
                  foregroundColor: Theme.of(ctx).colorScheme.onError,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                ),
                onPressed: () => Navigator.of(ctx).pop(true),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Delete', maxLines: 1, softWrap: false),
              ),
            ],
          ),
        );
      },
    );
    if (confirmed != true || !mounted) return;
    try {
      await VaultService.instance.deleteFolder(folder.uuid);
      // Records were trashed by the deletion, so both lists have to follow.
      await _refreshList();
      await _loadFolders();
      unawaited(_loadTrashCount());
    } on VaultError catch (e) {
      if (mounted) {
        AppToast.snack(context, SnackBar(content: Text(e.userMessage)));
      }
    } catch (e) {
      if (mounted) {
        AppToast.snack(
          context,
          SnackBar(content: Text('Could not delete folder: $e')),
        );
      }
    }
  }

  Widget _buildFolderMenuItem(
    BuildContext sheetContext,
    StateSetter setSheetState,
    rust.Folder folder,
    ColorScheme scheme,
    bool dark,
  ) {
    final isCurrent = _currentFolder == folder.uuid;
    final isFavorite = _favoriteFolderUuids.contains(folder.uuid);
    final showFavorite = _folders.length > 1 && isFavorite;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: isCurrent
          ? (dark
                ? Colors.white.withValues(alpha: 0.12)
                : AppColors.mainBlack.withValues(alpha: 0.08))
          : (dark
                ? Colors.white.withValues(alpha: 0.05)
                : Colors.white.withValues(alpha: 0.45)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(
          color: isCurrent
              ? (dark
                    ? Colors.white.withValues(alpha: 0.35)
                    : AppColors.mainBlack.withValues(alpha: 0.40))
              : (dark
                    ? Colors.white.withValues(alpha: 0.12)
                    : Colors.black.withValues(alpha: 0.06)),
          width: isCurrent ? 1.4 : 1.0,
        ),
      ),
      child: ListTile(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: isCurrent
                ? (dark
                      ? Colors.white.withValues(alpha: 0.16)
                      : AppColors.mainBlack.withValues(alpha: 0.12))
                : (showFavorite
                      ? AppColors.favorite.withValues(alpha: 0.15)
                      : (dark
                            ? Colors.white.withValues(alpha: 0.08)
                            : Colors.black.withValues(alpha: 0.05))),
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Icon(
            showFavorite ? Icons.folder_special_rounded : Icons.folder_rounded,
            size: 20,
            color: isCurrent
                ? (dark ? Colors.white : AppColors.mainBlack)
                : (showFavorite
                      ? AppColors.favorite
                      : (dark ? Colors.white70 : AppColors.mainBlack)),
          ),
        ),
        title: Text(
          _folderPath(folder),
          style: TextStyle(
            fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
            fontSize: 15,
            color: dark ? Colors.white : AppColors.mainBlack,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_folders.length > 1)
              IconButton(
                tooltip: isFavorite
                    ? 'Unset default folder'
                    : 'Set as default folder',
                icon: Icon(
                  isFavorite ? Icons.star : Icons.star_outline,
                  color: isFavorite
                      ? AppColors.favorite
                      : (dark ? Colors.white38 : Colors.black38),
                  size: 22,
                ),
                onPressed: () async {
                  final toggleFuture = _toggleFolderFavorite(folder);
                  // Immediately repaint the sheet so the star flips instantly.
                  if (sheetContext.mounted) {
                    setSheetState(() {});
                  }
                  await toggleFuture;
                  // Repaint again after disk commit settles.
                  if (sheetContext.mounted) {
                    setSheetState(() {});
                  }
                },
              ),
            IconButton(
              tooltip: 'Delete folder',
              icon: Icon(
                Icons.delete_outline_rounded,
                color: dark ? Colors.white38 : Colors.black38,
                size: 20,
              ),
              onPressed: () {
                Navigator.pop(sheetContext);
                unawaited(_deleteFolder(folder));
              },
            ),
          ],
        ),
        onTap: () {
          _setState(() => _currentFolder = folder.uuid);
          Navigator.pop(sheetContext);
        },
      ),
    );
  }

  // ── 2. MONITOR TAB ───────────────────────────────────────────────────────
}
