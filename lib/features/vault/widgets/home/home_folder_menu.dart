part of '../../screens/vault_home_screen.dart';

// Vault home: the folder menu sheet.

extension _VaultHomeFolderMenu on _VaultHomeScreenState {
  Future<void> _showFolderMenu() async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.6 : 0.3),
      isScrollControlled: true,
      showDragHandle: false,
      // The sheet is its own route: starring updates the home screen's state,
      // but only this builder can repaint the stars the user just tapped.
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final theme = Theme.of(sheetContext);
          final dark = theme.brightness == Brightness.dark;
          final scheme = theme.colorScheme;
          final skipBlur = !kIsWeb && Platform.isAndroid;
          return SafeArea(
            bottom: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                child: _maybeBlur(
                  sigma: 28,
                  child: Container(
                    decoration: BoxDecoration(
                      color: dark
                          ? AppPalette.surfaceDark.withValues(
                              alpha: skipBlur ? 0.95 : 0.58,
                            )
                          : Colors.white.withValues(
                              alpha: skipBlur ? 0.97 : 0.55,
                            ),
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      border: Border.all(
                        color: dark
                            ? Colors.white.withValues(alpha: 0.20)
                            : Colors.white.withValues(alpha: 0.88),
                        width: 1.4,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: dark ? 0.55 : 0.16,
                          ),
                          blurRadius: 36,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Centered frosted drag handle
                          Center(
                            child: Container(
                              width: 42,
                              height: 4.5,
                              margin: const EdgeInsets.only(bottom: 16),
                              decoration: BoxDecoration(
                                color: dark
                                    ? Colors.white.withValues(alpha: 0.25)
                                    : Colors.black.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(
                                  AppRadius.md,
                                ),
                              ),
                            ),
                          ),
                          Text(
                            'Vault Folders',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              color: dark ? Colors.white : AppColors.mainBlack,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Organize and switch your vault context',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: dark
                                  ? Colors.white54
                                  : AppColors.mainBlack.withValues(alpha: 0.6),
                            ),
                          ),
                          const SizedBox(height: 16),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight:
                                  MediaQuery.sizeOf(context).height * 0.55,
                            ),
                            // A vault may hold more folders than fit on a short screen: the
                            // menu scrolls rather than overflowing its own layout.
                            child: ListView(
                              shrinkWrap: true,
                              padding: EdgeInsets.zero,
                              children: [
                                if (_folders.length > 1) ...[
                                  Card(
                                    elevation: 0,
                                    margin: EdgeInsets.zero,
                                    color: _currentFolder == null
                                        ? (dark
                                              ? Colors.white.withValues(
                                                  alpha: 0.12,
                                                )
                                              : AppColors.mainBlack.withValues(
                                                  alpha: 0.08,
                                                ))
                                        : (dark
                                              ? Colors.white.withValues(
                                                  alpha: 0.05,
                                                )
                                              : Colors.white.withValues(
                                                  alpha: 0.45,
                                                )),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.md,
                                      ),
                                      side: BorderSide(
                                        color: _currentFolder == null
                                            ? (dark
                                                  ? Colors.white.withValues(
                                                      alpha: 0.35,
                                                    )
                                                  : AppColors.mainBlack
                                                        .withValues(
                                                          alpha: 0.40,
                                                        ))
                                            : (dark
                                                  ? Colors.white.withValues(
                                                      alpha: 0.12,
                                                    )
                                                  : Colors.black.withValues(
                                                      alpha: 0.06,
                                                    )),
                                        width: _currentFolder == null
                                            ? 1.4
                                            : 1.0,
                                      ),
                                    ),
                                    child: ListTile(
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppRadius.md,
                                        ),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 2,
                                          ),
                                      leading: Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: _currentFolder == null
                                              ? (dark
                                                    ? Colors.white.withValues(
                                                        alpha: 0.16,
                                                      )
                                                    : AppColors.mainBlack
                                                          .withValues(
                                                            alpha: 0.12,
                                                          ))
                                              : (dark
                                                    ? Colors.white.withValues(
                                                        alpha: 0.08,
                                                      )
                                                    : Colors.black.withValues(
                                                        alpha: 0.05,
                                                      )),
                                          borderRadius: AppRadius.radiusSm,
                                        ),
                                        child: Icon(
                                          Icons.folder_copy_rounded,
                                          size: 20,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      title: Text(
                                        'All folders',
                                        style: TextStyle(
                                          fontWeight: _currentFolder == null
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                          fontSize: 15,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      subtitle: Text(
                                        '${ref.read(recordsProvider).length} records',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: dark
                                              ? Colors.white54
                                              : AppColors.mainBlack.withValues(
                                                  alpha: 0.6,
                                                ),
                                        ),
                                      ),
                                      trailing: _currentFolder == null
                                          ? Container(
                                              padding: const EdgeInsets.all(4),
                                              decoration: BoxDecoration(
                                                color: dark
                                                    ? Colors.white.withValues(
                                                        alpha: 0.16,
                                                      )
                                                    : AppColors.mainBlack
                                                          .withValues(
                                                            alpha: 0.10,
                                                          ),
                                                borderRadius:
                                                    AppRadius.radiusXs,
                                              ),
                                              child: Icon(
                                                Icons.check_rounded,
                                                size: 16,
                                                color: dark
                                                    ? Colors.white
                                                    : AppColors.mainBlack,
                                              ),
                                            )
                                          : null,
                                      onTap: () {
                                        _setState(() => _currentFolder = null);
                                        Navigator.pop(sheetContext);
                                      },
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                ],
                                if (_folders.isEmpty)
                                  Card(
                                    elevation: 0,
                                    margin: EdgeInsets.zero,
                                    color: dark
                                        ? Colors.white.withValues(alpha: 0.05)
                                        : Colors.white.withValues(alpha: 0.45),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.md,
                                      ),
                                      side: BorderSide(
                                        color: dark
                                            ? Colors.white.withValues(
                                                alpha: 0.12,
                                              )
                                            : Colors.black.withValues(
                                                alpha: 0.06,
                                              ),
                                        width: 1.0,
                                      ),
                                    ),
                                    child: ListTile(
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppRadius.md,
                                        ),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 4,
                                          ),
                                      leading: Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: dark
                                              ? Colors.white.withValues(
                                                  alpha: 0.08,
                                                )
                                              : Colors.black.withValues(
                                                  alpha: 0.05,
                                                ),
                                          borderRadius: AppRadius.radiusSm,
                                        ),
                                        child: Icon(
                                          Icons.create_new_folder_rounded,
                                          size: 20,
                                          color: dark
                                              ? Colors.white70
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      title: Text(
                                        'Add folder',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 15,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      subtitle: Text(
                                        'Your vault needs at least one',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: dark
                                              ? Colors.white54
                                              : AppColors.mainBlack.withValues(
                                                  alpha: 0.6,
                                                ),
                                        ),
                                      ),
                                      onTap: () async {
                                        Navigator.pop(sheetContext);
                                        await _createFolderFromHome();
                                      },
                                    ),
                                  ),
                                for (final folder
                                    in (_folders.toList()..sort((a, b) {
                                      final aFavorite = _favoriteFolderUuids
                                          .contains(a.uuid);
                                      final bFavorite = _favoriteFolderUuids
                                          .contains(b.uuid);
                                      if (aFavorite != bFavorite) {
                                        return aFavorite ? -1 : 1;
                                      }
                                      return _folderPath(a)
                                          .toLowerCase()
                                          .compareTo(
                                            _folderPath(b).toLowerCase(),
                                          );
                                    }))) ...[
                                  _buildFolderMenuItem(
                                    sheetContext,
                                    setSheetState,
                                    folder,
                                    scheme,
                                    dark,
                                  ),
                                  const SizedBox(height: 8),
                                ],
                                if (_folders.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Card(
                                    elevation: 0,
                                    margin: EdgeInsets.zero,
                                    color: dark
                                        ? Colors.white.withValues(alpha: 0.04)
                                        : Colors.white.withValues(alpha: 0.35),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.md,
                                      ),
                                      side: BorderSide(
                                        color: dark
                                            ? Colors.white.withValues(
                                                alpha: 0.10,
                                              )
                                            : Colors.black.withValues(
                                                alpha: 0.06,
                                              ),
                                        width: 1.0,
                                      ),
                                    ),
                                    child: ListTile(
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppRadius.md,
                                        ),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 2,
                                          ),
                                      leading: Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: dark
                                              ? Colors.white.withValues(
                                                  alpha: 0.10,
                                                )
                                              : AppColors.mainBlack.withValues(
                                                  alpha: 0.08,
                                                ),
                                          borderRadius: AppRadius.radiusSm,
                                        ),
                                        child: Icon(
                                          Icons.add_rounded,
                                          size: 22,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      title: Text(
                                        'Create new folder',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 15,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      trailing: Icon(
                                        Icons.chevron_right_rounded,
                                        color: dark
                                            ? Colors.white38
                                            : Colors.black38,
                                        size: 20,
                                      ),
                                      onTap: () async {
                                        Navigator.pop(sheetContext);
                                        await _createFolderFromHome();
                                      },
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
