part of '../../screens/vault_home_screen.dart';

// Vault home: the add sheets, and filing autofill saves (conflicts and
// folder choices).

extension _VaultHomeAddAndSaves on _VaultHomeScreenState {
  Future<void> _confirmConflict(AutofillSaveConflict conflict) async {
    final existingTitle = conflict.existing['title'] ?? '';
    final existingUsername = conflict.existing['username'] ?? '';
    final isCard = conflict.existing['recordType'] == 'card';
    final identified = isCard
        ? 'for "$existingTitle"'
        : 'for "$existingTitle" ($existingUsername)';
    final decision = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(isCard ? 'Update saved card?' : 'Update saved login?'),
        content: Text(
          'A ${isCard ? "card" : "login"} $identified is already saved. '
          'Update it with the newly captured details?',
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Discard', maxLines: 1, softWrap: false),
          ),
          OutlinedButton.icon(
            onPressed: () => Navigator.pop(ctx, 'new'),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('New', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, 'update'),
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('Update', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    if (decision == null || decision == 'discard') return;
    var result = await resolveAutofillSave(conflict.capture, action: decision);
    if (result['needsFolder'] == true) {
      // "Save as new" into a vault with no default folder: asking here keeps
      // the user out of an endless conflict→requeue→conflict loop — the
      // requeued capture has no action, so the next drain would only detect
      // the same collision again.
      if (!mounted) {
        await _requeueConflict(conflict);
        return;
      }
      final picked = await _askFolder();
      if (picked == null || !mounted) {
        await _requeueConflict(conflict);
        return;
      }
      result = await resolveAutofillSave(
        conflict.capture,
        action: decision,
        folderUuid: picked,
      );
    }
    if (result['success'] != true) {
      await _requeueConflict(conflict);
    }
  }

  Future<void> _requeueConflict(AutofillSaveConflict conflict) async {
    try {
      await AutofillPlatformService.instance.addPendingSave(
        jsonEncode(conflict.capture),
      );
    } catch (_) {}
  }

  Future<void> _requeueFolderChoice(AutofillFolderChoice choice) async {
    try {
      await AutofillPlatformService.instance.addPendingSave(
        jsonEncode(choice.capture),
      );
    } catch (_) {}
  }

  /// Asks which folder to file a capture in, or null when the user defers.
  Future<String?> _askFolder() async {
    if (!mounted) return null;
    if (!_foldersLoaded || _folders.isEmpty) return null;
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose a folder'),
        content: SizedBox(
          width: double.maxFinite,
          child: RadioGroup<String>(
            onChanged: (v) {
              if (v != null) Navigator.pop(ctx, v);
            },
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final f in _folders)
                  RadioListTile<String>(value: f.uuid, title: Text(f.name)),
              ],
            ),
          ),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(ctx),
            icon: const Icon(Icons.schedule_rounded, size: 18),
            label: const Text('Later', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
  }

  /// A capture with no default folder: ask which folder to file it in, then
  /// retry the save. Cancelling leaves the capture requeued, not lost.
  Future<void> _fileFolderChoice(AutofillFolderChoice choice) async {
    if (!_foldersLoaded || _folders.isEmpty) {
      // The vault lost its folders since the capture was taken; the folder
      // sheet creates one and the capture retries on the next drain.
      await _requeueFolderChoice(choice);
      return;
    }
    // Capture maps arrive via jsonDecode; tolerate a foreign or hand-edited
    // entry rather than throwing inside the drain's requeue loop.
    final rawTitle = choice.capture['title'];
    final title = rawTitle is String ? rawTitle : '';
    final picked = await _askFolder();
    if (picked == null) {
      await _requeueFolderChoice(choice);
      return;
    }
    // No action: the bridge re-detects collisions on this retry. If a record
    // for the same site appeared while the picker was open, the answer is
    // `needsConfirmation` and the capture is requeued for the next drain to
    // ask about — never a silent duplicate.
    final result = await resolveAutofillSave(
      choice.capture,
      action: '',
      folderUuid: picked,
    );
    if (result['success'] != true) {
      await _requeueFolderChoice(choice);
    } else if (mounted) {
      try {
        await _refreshList();
      } catch (_) {}
      if (!mounted) return;
      AppToast.snack(
        context,
        SnackBar(content: Text('"${title.isEmpty ? "Capture" : title}" saved')),
      );
    }
  }

  void _showAddSheet() {
    // Nothing can be added without somewhere to put it: a vault with no
    // folder at all asks for one first, then carries straight on.
    if (_foldersLoaded && _folders.isEmpty) {
      _showFolderRequiredSheet();
      return;
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.6 : 0.3),
      isScrollControlled: true,
      showDragHandle: false,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final dark = theme.brightness == Brightness.dark;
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
                    // True fluid translucent frosted glass like our dock
                    color: dark
                        ? AppPalette.surfaceDark.withValues(
                            alpha: skipBlur ? 0.96 : 0.88,
                          )
                        : Colors.white.withValues(
                            alpha: skipBlur ? 0.98 : 0.94,
                          ),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(
                      color: dark
                          ? Colors.white.withValues(alpha: 0.16)
                          : Colors.black.withValues(alpha: 0.10),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: dark ? 0.45 : 0.10,
                        ),
                        blurRadius: 32,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Centered frosted drag handle
                        Container(
                          width: 42,
                          height: 4.5,
                          margin: const EdgeInsets.only(bottom: 16),
                          decoration: BoxDecoration(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.25)
                                : Colors.black.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                        ),
                        Text(
                          'Add to Vault',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Select an item type to store securely',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.65)
                                : Colors.black.withValues(alpha: 0.55),
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                        const SizedBox(height: 18),
                        GridView.count(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          crossAxisCount: 3,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.88,
                          children: [
                            for (final option in _addTypeOptions)
                              _AddOptionCard(
                                icon: option.icon,
                                title: option.label,
                                tone: option.tone(dark),
                                onTap: () => _openNewRecord(ctx, option.type),
                              ),
                          ],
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
    );
  }

  void _openNewRecord(BuildContext sheetContext, String type) {
    Navigator.of(sheetContext).pop();
    _navigateToNewRecord(type);
  }

  void _navigateToNewRecord(String type) {
    // New records always land in a folder: the one being browsed, or the
    // default (starred, else oldest) when browsing "All folders".
    final folder = _currentFolder ?? defaultFolderUuid(_folders);
    final folderParam = '?type=$type${folder == null ? '' : '&folder=$folder'}';
    context.push('/vault/new$folderParam');
  }

  /// What the add sheet shows while the vault holds no folder: one question,
  /// one answer — and the add sheet comes straight back once it is answered.
  void _showFolderRequiredSheet({VoidCallback? onFolderCreated}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.6 : 0.3),
      showDragHandle: false,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final dark = theme.brightness == Brightness.dark;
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
                            alpha: skipBlur ? 0.96 : 0.88,
                          )
                        : Colors.white.withValues(
                            alpha: skipBlur ? 0.98 : 0.94,
                          ),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(
                      color: dark
                          ? Colors.white.withValues(alpha: 0.16)
                          : Colors.black.withValues(alpha: 0.10),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: dark ? 0.45 : 0.10,
                        ),
                        blurRadius: 32,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(22, 12, 22, 26),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 42,
                          height: 4.5,
                          margin: const EdgeInsets.only(bottom: 22),
                          decoration: BoxDecoration(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.25)
                                : Colors.black.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                        ),
                        Container(
                          width: 60,
                          height: 60,
                          decoration: BoxDecoration(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.08)
                                : Colors.black.withValues(alpha: 0.05),
                            borderRadius: AppRadius.radiusSm,
                            border: Border.all(
                              color: dark
                                  ? Colors.white.withValues(alpha: 0.14)
                                  : Colors.black.withValues(alpha: 0.08),
                              width: 1,
                            ),
                          ),
                          child: Center(
                            child: Icon(
                              Icons.create_new_folder_rounded,
                              size: 30,
                              color: dark ? Colors.white : Colors.black,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Your vault needs a folder first',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Nothing can be added or imported until at least one '
                          'folder exists.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.65)
                                : Colors.black.withValues(alpha: 0.55),
                          ),
                        ),
                        const SizedBox(height: 22),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: theme.colorScheme.primary,
                              foregroundColor: theme.colorScheme.onPrimary,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  AppRadius.md,
                                ),
                              ),
                            ),
                            onPressed: () async {
                              Navigator.pop(sheetContext);
                              final created = await _createFolderFromHome();
                              if (created && mounted) {
                                (onFolderCreated ?? _showAddSheet)();
                              }
                            },
                            icon: const Icon(Icons.add_rounded),
                            label: const Text(
                              'Add folder',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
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
    );
  }
}
