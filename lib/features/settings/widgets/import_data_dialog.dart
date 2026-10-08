import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/rust/api/core.dart' as rust;
import '../../../../app/tokens.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../services/vault_service.dart';
import '../../vault/providers/vault_provider.dart';

/// A comprehensive modal dialog for importing vault records.
class ImportDataDialog extends ConsumerStatefulWidget {
  const ImportDataDialog({super.key});

  @override
  ConsumerState<ImportDataDialog> createState() => _ImportDataDialogState();
}

class _ImportDataDialogState extends ConsumerState<ImportDataDialog> {
  String? _selectedFileName;
  String? _selectedFilePath;
  Uint8List? _selectedFileBytes;
  bool _loading = false;
  bool _pickerOpening = false;
  String? _errorMessage;
  rust.ImportResult? _importResult;

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _pickFile() async {
    if (_loading || _pickerOpening) return;
    setState(() {
      _errorMessage = null;
      _importResult = null;
      _pickerOpening = true;
    });

    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        // Keep the export at its original location. `withData: true` asks
        // some platform plugins to copy large files into temporary storage.
        withData: false,
      );

      if (result == null || result.files.isEmpty) {
        if (mounted) setState(() => _pickerOpening = false);
        return;
      }

      final file = result.files.first;
      if (file.path == null || file.path!.isEmpty) {
        setState(() {
          _pickerOpening = false;
          _errorMessage = 'The selected file could not be accessed.';
        });
        return;
      }

      setState(() {
        _selectedFileName = file.name;
        _selectedFilePath = file.path;
        _selectedFileBytes = null;
        _pickerOpening = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _pickerOpening = false;
          _errorMessage = 'Could not open the file picker: $e';
        });
      }
    }
  }

  Future<void> _onImportFromFile() async {
    if (_loading) return;

    Uint8List? bytes = _selectedFileBytes;
    if (bytes == null && _selectedFilePath != null) {
      try {
        final file = File(_selectedFilePath!);
        if (!await file.exists()) {
          throw StateError('The selected file no longer exists.');
        }
        bytes = await file.readAsBytes();
      } on VaultError catch (e) {
        if (mounted) {
          setState(() {
            _errorMessage = e is StorageError
                ? 'Import could not be completed: ${e.detail}'
                : e.userMessage;
            _loading = false;
          });
        }
      } catch (e) {
        if (mounted) {
          setState(
            () => _errorMessage = 'Could not read the selected file: $e',
          );
        }
        return;
      }
    }

    if (bytes == null || bytes.isEmpty) {
      if (mounted) {
        setState(
          () => _errorMessage = 'Please choose a non-empty export file.',
        );
      }
      return;
    }
    await _executeImport(payloadBytes: bytes);
  }

  Future<void> _executeImport({required Uint8List payloadBytes}) async {
    if (payloadBytes.isEmpty) {
      setState(() => _errorMessage = 'Import data is empty.');
      return;
    }

    setState(() {
      _loading = true;
      _errorMessage = null;
      _importResult = null;
    });

    try {
      final result = await VaultService.instance.importVaultRecords(
        payload: payloadBytes,
        format: rust.ImportFormat.autoDetect,
      );

      // Refresh records list in memory
      try {
        final records = await VaultService.instance.listRecords();
        if (mounted) {
          ref.read(recordsProvider.notifier).state = records;
        }
      } catch (_) {}

      if (mounted) {
        setState(() {
          _importResult = result;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          if (e is StorageError) {
            _errorMessage = e.detail;
          } else if (e is InvalidRecordError) {
            _errorMessage = e.detail;
          } else if (e is CryptoError) {
            _errorMessage = e.detail;
          } else {
            _errorMessage = e.toString().replaceFirst('Exception: ', '');
          }
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Dialog Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer,
                      borderRadius: AppRadius.radiusSm,
                    ),
                    child: Icon(
                      Icons.file_download_outlined,
                      color: colorScheme.onPrimaryContainer,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Import Vault Data',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'Choose an export file and NexxPass detects the format',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              Expanded(
                child: _importResult != null
                    ? _buildResultSummary(theme, colorScheme)
                    : _selectedFileName == null
                    ? _buildPickPrompt(theme, colorScheme)
                    : _buildFileDetails(theme, colorScheme),
              ),

              if (_errorMessage != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colorScheme.errorContainer.withValues(alpha: 0.7),
                    borderRadius: AppRadius.radiusSm,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline,
                        color: colorScheme.error,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: TextStyle(
                            color: colorScheme.onErrorContainer,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 12),

              // Bottom action buttons
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _loading || _pickerOpening
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: Text(_importResult != null ? 'Done' : 'Cancel'),
                  ),
                  const SizedBox(width: 8),
                  if (_importResult == null && _selectedFileName != null)
                    FilledButton.icon(
                      onPressed: _loading || _pickerOpening
                          ? null
                          : _onImportFromFile,
                      icon: _loading
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: colorScheme.onPrimary,
                              ),
                            )
                          : const Icon(Icons.file_download, size: 18),
                      label: Text(_loading ? 'Importing…' : 'Import Vault'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPickPrompt(ThemeData theme, ColorScheme colorScheme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: _loading || _pickerOpening ? null : _pickFile,
            icon: _pickerOpening
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.file_open_outlined, size: 20),
            label: Text(
              _pickerOpening ? 'Opening picker…' : 'Choose Export File',
            ),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Bitwarden, 1Password, Chrome, CSV, JSON, or 1PUX',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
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
            '• Bitwarden: Export JSON from Bitwarden Vault settings.\n'
            '• Chrome / Edge: Export passwords as CSV from Password Manager.\n'
            '• 1Password: Export vault as .1pux archive or JSON.',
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
    final isSuccess = result.importedCount > 0;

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
                  'Successfully imported ${result.importedCount} record(s) into your vault.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
                if (result.skippedCount > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Skipped ${result.skippedCount} entry/entries.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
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
