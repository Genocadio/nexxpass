part of '../import_data_dialog.dart';

// Import dialog: pick prompt, selected-file details and the result summary.

extension _ImportSummaryViews on _ImportDataDialogState {
  /// Compact two-option chooser: it sizes to its content (the header, the
  /// two buttons, and the Cancel action in the footer) instead of filling
  /// the dialog's height budget — there is nothing here worth a full-height
  /// window. Every other state scrolls its content inside the budget.
  Widget _buildPickPrompt(ThemeData theme, ColorScheme colorScheme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilledButton.icon(
            onPressed: _loading || _pickerOpening || _transferOpening
                ? null
                : _pickFile,
            icon: _pickerOpening
                ? const FilledButtonSpinner(size: 18)
                : const Icon(Icons.file_open_outlined, size: 20),
            label: Text(
              _pickerOpening ? 'Opening picker…' : 'Choose Export File',
            ),
            style: FilledButton.styleFrom(
              backgroundColor: theme.brightness == Brightness.dark
                  ? Colors.white
                  : AppColors.mainBlack,
              foregroundColor: theme.brightness == Brightness.dark
                  ? AppColors.mainBlack
                  : Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.md),
                side: BorderSide(
                  color: theme.brightness == Brightness.dark
                      ? Colors.white24
                      : Colors.transparent,
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
            ),
          ),
          if (!isMacOSUi) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _loading || _pickerOpening || _transferOpening
                  ? null
                  : _importFromApp,
              icon: _transferOpening
                  ? const FilledButtonSpinner(size: 18)
                  : const Icon(Icons.swap_horiz, size: 20),
              label: Text(
                _transferOpening ? 'Waiting for app…' : 'From Another App',
              ),
              style: OutlinedButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 16,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFileDetails(ThemeData theme, ColorScheme colorScheme) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: _loading || _pickerOpening ? null : _pickFile,
            borderRadius: AppRadius.radiusMd,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
              decoration: BoxDecoration(
                border: Border.all(
                  color: colorScheme.primary,
                  style: BorderStyle.solid,
                  width: 1.5,
                ),
                borderRadius: AppRadius.radiusMd,
                color: colorScheme.primaryContainer.withValues(alpha: 0.3),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.insert_drive_file_outlined,
                    size: 40,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _selectedFileName ?? '',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Tap to choose a different file',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '• NexxPass: Encrypted backup (.nxp) or JSON export (.json).\n'
            '• Bitwarden: Export JSON from Bitwarden Vault settings.\n'
            '• Google Chrome / Edge: Export passwords as CSV from Password Manager.\n'
            '• 1Password: Export a vault as .1pux archive or supported JSON.\n'
            'Unsupported or unrelated files are rejected before anything is written.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResultSummary(ThemeData theme, ColorScheme colorScheme) {
    final result = _importResult!;
    final isSuccess = result.errors.isEmpty;
    final parts = <String>[
      'imported ${result.importedCount}',
      'merged ${result.mergedCount}',
      'skipped ${result.skippedCount}',
    ];

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: isSuccess
                  ? AppColors.success.withValues(alpha: 0.1)
                  : colorScheme.errorContainer.withValues(alpha: 0.4),
              borderRadius: AppRadius.radiusMd,
              border: Border.all(
                color: isSuccess ? AppColors.success : colorScheme.error,
              ),
            ),
            child: Column(
              children: [
                Icon(
                  isSuccess ? Icons.check_circle : Icons.warning_amber_rounded,
                  color: isSuccess ? AppColors.success : colorScheme.error,
                  size: 40,
                ),
                const SizedBox(height: 8),
                Text(
                  isSuccess
                      ? 'Import Complete'
                      : 'Import Finished with Warnings',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Found ${result.totalFound} record(s): '
                  '${parts.join(', ')}.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ),
          ),
          if (result.errors.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              'Warnings & Errors (${result.errors.length}):',
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: colorScheme.error,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              constraints: const BoxConstraints(maxHeight: 120),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                borderRadius: AppRadius.radiusSm,
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: result.errors.length,
                itemBuilder: (context, index) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      '• ${result.errors[index]}',
                      style: TextStyle(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
