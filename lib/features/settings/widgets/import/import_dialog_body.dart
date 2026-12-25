part of '../import_data_dialog.dart';

// Import dialog: body switch, action buttons, applying and folder-required
// states.

extension _ImportDialogBody on _ImportDataDialogState {
  Widget _buildBody(ThemeData theme, ColorScheme colorScheme) {
    if (_importResult != null) return _buildResultSummary(theme, colorScheme);
    // A vault with nowhere to put records cannot take an import: say so and
    // offer the one action that fixes it.
    if (_folders.isEmpty) return _buildFolderRequired(theme, colorScheme);
    if (_loading && _scan != null) return _buildApplying(theme);
    if (_mustChooseFolder) return _buildFolderChoice(theme, colorScheme);
    if (_scan != null) return _buildConflictReview(theme, colorScheme);
    if (_selectedFileName == null) return _buildPickPrompt(theme, colorScheme);
    return _buildFileDetails(theme, colorScheme);
  }

  Widget _buildActions(ThemeData theme, ColorScheme colorScheme) {
    final isDark = theme.brightness == Brightness.dark;
    final primaryBtnStyle = FilledButton.styleFrom(
      backgroundColor: isDark ? Colors.white : AppColors.mainBlack,
      foregroundColor: isDark ? AppColors.mainBlack : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: isDark ? Colors.white24 : Colors.transparent),
      ),
    );

    final cancelling = TextButton(
      onPressed: _loading || _pickerOpening
          ? null
          : () => Navigator.of(context).pop(),
      child: Text(_importResult != null ? 'Done' : 'Cancel'),
    );

    if (_importResult != null) {
      return Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [cancelling],
      );
    }

    if (_mustChooseFolder) {
      return Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          cancelling,
          FilledButton(
            style: primaryBtnStyle,
            onPressed: _loading
                ? null
                : () => _chooseDestination(_destinationFolderUuid),
            child: const Text('Continue'),
          ),
        ],
      );
    }

    if (_scan != null) {
      final current = _currentConflict;
      if (!_skipAll && !_mergeAll && current != null) {
        // The decision row stays pinned so it can never scroll out of reach.
        return Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            cancelling,
            OutlinedButton(
              onPressed: _loading
                  ? null
                  : () => _resolveCurrent(rust.ImportAction.skip),
              child: const Text('Skip'),
            ),
            FilledButton(
              style: primaryBtnStyle,
              onPressed: _loading
                  ? null
                  : () => _resolveCurrent(rust.ImportAction.merge),
              child: const Text('Merge'),
            ),
          ],
        );
      }
      return Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          cancelling,
          FilledButton.icon(
            style: primaryBtnStyle,
            onPressed: _loading
                ? null
                : () {
                    final bytes = _scannedBytes;
                    if (bytes != null) _applyPlan(bytes, const []);
                  },
            icon: _loading
                ? const FilledButtonSpinner(size: 16)
                : const Icon(Icons.file_download, size: 18),
            label: Text(
              _loading
                  ? 'Importing…'
                  : 'Import ${_insertCount + _mergeCount} records',
            ),
          ),
        ],
      );
    }

    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        cancelling,
        // The Import button belongs to a vault that can accept one; with no
        // folder the body is offering "Add folder" instead.
        if (_selectedFileName != null && _folders.isNotEmpty) ...[
          FilledButton.icon(
            style: primaryBtnStyle,
            onPressed: _loading || _pickerOpening ? null : _onImportFromFile,
            icon: _loading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: RoundedSpinner(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.file_download, size: 18),
            label: Text(_loading ? 'Importing…' : 'Import Vault'),
          ),
        ],
      ],
    );
  }

  Widget _buildApplying(ThemeData theme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const RoundedSpinner(),
          const SizedBox(height: 16),
          Text('Writing to your vault…', style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }

  // ── Destination folder ─────────────────────────────────────────────────

  /// Shown instead of everything else while the vault holds no folder: an
  /// import needs somewhere to land, so the only offer worth making is the
  /// one that creates it.
  Widget _buildFolderRequired(ThemeData theme, ColorScheme colorScheme) {
    if (!_foldersLoaded) {
      return const Center(child: RoundedSpinner());
    }
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(
            Icons.create_new_folder_outlined,
            size: 56,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            'Add a folder first',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Your vault has no folder yet, so there is nowhere to file an '
            'import. Nothing is written until one exists.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _loading ? null : _createFolderForImport,
            icon: const Icon(Icons.add),
            label: const Text('Add folder'),
          ),
        ],
      ),
    );
  }
}
