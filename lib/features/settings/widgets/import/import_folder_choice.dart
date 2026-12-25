part of '../import_data_dialog.dart';

// Import dialog: choosing how imported records are filed into folders.

extension _ImportFolderChoice on _ImportDataDialogState {
  /// Asked when the vault offers a real choice: several folders to pick
  /// between, or an export whose own folder names are worth honouring.
  Widget _buildFolderChoice(ThemeData theme, ColorScheme colorScheme) {
    final chosen = _destinationFolderUuid;
    final grouping = _showsGroupingChoice;
    final names = _exportFolderNames;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerLow,
            borderRadius: AppRadius.radiusMd,
            border: Border.all(color: colorScheme.outlineVariant),
          ),
          child: Text(
            grouping ? _groupingCopy() : _mergingCopy(),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ),
        if (grouping) ...[
          const SizedBox(height: 8),
          _filingModeTile(
            theme,
            colorScheme,
            selected: _groupByExport,
            icon: Icons.create_new_folder_outlined,
            title: 'Create folders to match the export',
            subtitle: _folderNamePreview(names),
            onTap: () => _setState(() => _groupByExport = true),
          ),
          _filingModeTile(
            theme,
            colorScheme,
            selected: !_groupByExport,
            icon: Icons.folder_shared_outlined,
            title: 'Merge everything into one folder',
            subtitle:
                'No new folders are created — every record this import '
                'adds goes to the folder chosen below.',
            onTap: () => _setState(() => _groupByExport = false),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 6),
            child: Text(
              _groupByExport
                  ? 'Records the export did not file go to'
                  : 'Everything goes to',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ] else
          const SizedBox(height: 8),
        Expanded(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final folder in _sortedFolders())
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.folder_outlined,
                    color: chosen == folder.uuid
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                  title: Text(_folderPath(folder)),
                  selected: chosen == folder.uuid,
                  trailing: chosen == folder.uuid
                      ? Icon(Icons.check, color: colorScheme.primary)
                      : null,
                  onTap: _loading
                      ? null
                      : () => _setState(
                          () => _destinationFolderUuid = folder.uuid,
                        ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// One of the two filing modes offered when the export groups its records.
  Widget _filingModeTile(
    ThemeData theme,
    ColorScheme colorScheme, {
    required bool selected,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: AppRadius.radiusSm,
      onTap: _loading ? null : onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? colorScheme.primaryContainer.withValues(alpha: 0.55)
              : colorScheme.surfaceContainerLow,
          borderRadius: AppRadius.radiusSm,
          border: Border.all(
            color: selected ? colorScheme.primary : colorScheme.outlineVariant,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: 18,
              color: selected
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            if (selected)
              Icon(Icons.check_circle, size: 18, color: colorScheme.primary),
          ],
        ),
      ),
    );
  }

  String _groupingCopy() {
    final total = _scan?.totalFound ?? 0;
    final folderCount = _exportFolderNames.length;
    return 'This export files $total record${total == 1 ? '' : 's'} into '
        '$folderCount folder${folderCount == 1 ? '' : 's'}: '
        '${_folderNamePreview(_exportFolderNames)}. Choose below whether to '
        'keep that structure or fold it into one folder. Records that already '
        'exist keep the folder they are in.';
  }

  String _mergingCopy() {
    final count = _folders.length;
    return 'Your vault has $count folder${count == 1 ? '' : 's'}. Every '
        'record this import adds is filed in the folder you pick below; '
        'records that already exist keep the folder they are in.';
  }

  /// Names to fit on one line: as many as read well, then a remainder.
  String _folderNamePreview(List<String> names) {
    const shown = 6;
    final head = names.take(shown).join(', ');
    final rest = names.length - shown;
    return rest > 0 ? '$head and $rest more' : head;
  }

  // ── Duplicate review ───────────────────────────────────────────────────
}
