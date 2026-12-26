part of '../import_data_dialog.dart';

// Import dialog: side-by-side review of records that already exist.

extension _ImportConflictReview on _ImportDataDialogState {
  Widget _buildConflictReview(ThemeData theme, ColorScheme colorScheme) {
    final scan = _scan!;
    final conflicts = _conflicts;
    final current = _currentConflict;
    final ordinal = current == null ? 0 : conflicts.indexOf(current) + 1;

    return SingleChildScrollView(
      child: Column(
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
              _skipAll
                  ? 'This export holds ${scan.totalFound} records. '
                        '${scan.duplicateCount} already exist in your vault '
                        'and will be skipped.'
                  : _mergeAll
                  ? 'This export holds ${scan.totalFound} records. '
                        '${scan.duplicateCount} already exist in your vault '
                        'and will be updated from the export.'
                  : 'This export holds ${scan.totalFound} records. '
                        '${scan.duplicateCount} already exist in your vault — '
                        'deciding which of each pair to keep.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
          ),
          const SizedBox(height: 16),

          if (!_skipAll && !_mergeAll && current != null) ...[
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer,
                    borderRadius: AppRadius.radiusXs,
                  ),
                  child: Text(
                    'Duplicate $ordinal of ${conflicts.length}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            _conflictSide(
              theme: theme,
              colorScheme: colorScheme,
              label: 'Already in your vault',
              icon: Icons.shield_outlined,
              accent: colorScheme.primary,
              filled: true,
              existing: current.existing!,
              incoming: null,
            ),
            const SizedBox(height: 12),
            _conflictSide(
              theme: theme,
              colorScheme: colorScheme,
              label: 'From this export',
              icon: Icons.file_download_outlined,
              accent: colorScheme.tertiary,
              filled: false,
              existing: null,
              incoming: current,
            ),
            const SizedBox(height: 12),
            Text(
              'NexxPass matches records on title, username and URL — and still '
              'pairs a renamed title or a different URL spelling of the same '
              'account. Merging keeps the newest value of every field and '
              'never overwrites a blank one.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
          ] else if (_mergeAll) ...[
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                borderRadius: AppRadius.radiusMd,
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              child: Column(
                children: [
                  Icon(
                    Icons.update,
                    size: 36,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'The remaining ${scan.duplicateCount} duplicate(s) will '
                    'be updated from the export. Fields the export does not '
                    'bring stay as they are.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ] else ...[
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                borderRadius: AppRadius.radiusMd,
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              child: Column(
                children: [
                  Icon(
                    Icons.playlist_remove,
                    size: 36,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'The remaining ${scan.duplicateCount} duplicate(s) will '
                    'be skipped. Nothing already in your vault is changed.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 4),
          CheckboxListTile(
            value: _mergeAll,
            onChanged: _loading ? null : _setMergeAll,
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              'Update all remaining duplicates',
              style: theme.textTheme.bodyMedium,
            ),
            subtitle: Text(
              'Fold the export’s newer fields into what you already have',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          CheckboxListTile(
            value: _skipAll,
            onChanged: _loading ? null : _setSkipAll,
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              'Skip all remaining duplicates',
              style: theme.textTheme.bodyMedium,
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  /// One side of a duplicate pair: what the vault holds vs what the file has.
  Widget _conflictSide({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required String label,
    required IconData icon,
    required Color accent,
    required bool filled,
    required rust.ExistingImportMatch? existing,
    required rust.ImportCandidate? incoming,
  }) {
    final title = existing?.title ?? incoming?.title ?? 'Untitled';
    final username = existing?.username ?? incoming?.username ?? '';
    final url = existing?.url ?? incoming?.url;
    final updated = formatImportDate(
      existing?.updatedAt ?? incoming?.updatedAt,
    );
    final recordType = incoming?.recordType;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: filled ? accent.withValues(alpha: 0.08) : null,
        borderRadius: AppRadius.radiusMd,
        border: Border.all(color: filled ? accent : colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: accent,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              if (recordType != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: AppRadius.radiusXs,
                  ),
                  child: Text(
                    recordType.replaceAll('_', ' '),
                    style: theme.textTheme.labelSmall?.copyWith(fontSize: 10),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          if (username.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              username,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (url != null && url.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              url,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            'Updated $updated',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  // ── File pick / details / summary ──────────────────────────────────────
}
