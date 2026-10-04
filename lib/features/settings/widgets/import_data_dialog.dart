import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/vault_service.dart';
import '../../vault/providers/vault_provider.dart';

/// Supported import format display metadata.
class _FormatOption {
  final rust.ImportFormat format;
  final String label;
  final String subtitle;
  final IconData icon;

  const _FormatOption({
    required this.format,
    required this.label,
    required this.subtitle,
    required this.icon,
  });
}

const _kFormats = [
  _FormatOption(
    format: rust.ImportFormat.autoDetect,
    label: 'Auto-Detect',
    subtitle: 'Automatically identifies Bitwarden, Chrome CSV, or 1PUX',
    icon: Icons.auto_awesome_outlined,
  ),
  _FormatOption(
    format: rust.ImportFormat.bitwardenJson,
    label: 'Bitwarden (.json)',
    subtitle: 'Logins, cards, secure notes, identities, and TOTP',
    icon: Icons.shield_outlined,
  ),
  _FormatOption(
    format: rust.ImportFormat.chromeCsv,
    label: 'Chrome / Universal CSV (.csv)',
    subtitle: 'Passwords and URLs exported from Chrome or browsers',
    icon: Icons.table_chart_outlined,
  ),
  _FormatOption(
    format: rust.ImportFormat.onePassword1Pux,
    label: '1Password (.1pux)',
    subtitle: '1Password 8/7 export archive with custom fields and TOTP',
    icon: Icons.lock_outlined,
  ),
  _FormatOption(
    format: rust.ImportFormat.onePasswordJson,
    label: '1Password JSON (.json)',
    subtitle: 'Extracted export.json from 1Password',
    icon: Icons.data_object_outlined,
  ),
];

/// A comprehensive modal dialog for importing vault records.
class ImportDataDialog extends ConsumerStatefulWidget {
  const ImportDataDialog({super.key});

  @override
  ConsumerState<ImportDataDialog> createState() => _ImportDataDialogState();
}

class _ImportDataDialogState extends ConsumerState<ImportDataDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final _rawTextController = TextEditingController();

  rust.ImportFormat _selectedFormat = rust.ImportFormat.autoDetect;
  String? _selectedFileName;
  Uint8List? _selectedFileBytes;
  bool _loading = false;
  String? _errorMessage;
  rust.ImportResult? _importResult;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _rawTextController.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    setState(() {
      _errorMessage = null;
      _importResult = null;
    });

    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json', 'csv', '1pux', 'zip', 'txt'],
        withData: true,
      );

      if (result == null || result.files.isEmpty) return;

      final file = result.files.first;
      Uint8List? bytes = file.bytes;

      // On desktop platforms where bytes may not be loaded directly by file_picker
      if (bytes == null && file.path != null) {
        final f = File(file.path!);
        if (await f.exists()) {
          bytes = await f.readAsBytes();
        }
      }

      if (bytes == null || bytes.isEmpty) {
        setState(() => _errorMessage = 'The selected file is empty.');
        return;
      }

      setState(() {
        _selectedFileName = file.name;
        _selectedFileBytes = bytes;
      });
    } catch (e) {
      setState(() => _errorMessage = 'Failed to pick file: $e');
    }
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
        format: _selectedFormat,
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
          _errorMessage = e.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  void _onImportFromFile() {
    if (_selectedFileBytes == null) {
      setState(() => _errorMessage = 'Please select a file first.');
      return;
    }
    _executeImport(payloadBytes: _selectedFileBytes!);
  }

  void _onImportFromText() {
    final text = _rawTextController.text.trim();
    if (text.isEmpty) {
      setState(() => _errorMessage = 'Please paste CSV or JSON content.');
      return;
    }
    final bytes = Uint8List.fromList(utf8.encode(text));
    _executeImport(payloadBytes: bytes);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
                      borderRadius: BorderRadius.circular(8),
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
                          'Bitwarden, Chrome/CSV, 1Password (1PUX)',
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

              // Format selector
              DropdownButtonFormField<rust.ImportFormat>(
                initialValue: _selectedFormat,
                decoration: InputDecoration(
                  labelText: 'Source Format',
                  prefixIcon: const Icon(Icons.merge_type_outlined),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
                isExpanded: true,
                items: _kFormats.map((f) {
                  return DropdownMenuItem<rust.ImportFormat>(
                    value: f.format,
                    child: Row(
                      children: [
                        Icon(f.icon, size: 18, color: colorScheme.primary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            f.label,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
                onChanged: (format) {
                  if (format != null) {
                    setState(() => _selectedFormat = format);
                  }
                },
              ),
              const SizedBox(height: 16),

              // Import mode tab selector
              Container(
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: TabBar(
                  controller: _tabController,
                  indicatorSize: TabBarIndicatorSize.tab,
                  dividerColor: Colors.transparent,
                  indicator: BoxDecoration(
                    color: colorScheme.primary,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  labelColor: colorScheme.onPrimary,
                  unselectedLabelColor: colorScheme.onSurfaceVariant,
                  tabs: const [
                    Tab(icon: Icon(Icons.upload_file, size: 18), text: 'File Upload'),
                    Tab(icon: Icon(Icons.paste, size: 18), text: 'Paste Content'),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Tab contents
              Expanded(
                child: _importResult != null
                    ? _buildResultSummary(theme, colorScheme)
                    : TabBarView(
                        controller: _tabController,
                        children: [
                          _buildFileTab(theme, colorScheme),
                          _buildTextTab(theme, colorScheme),
                        ],
                      ),
              ),

              if (_errorMessage != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colorScheme.errorContainer.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline, color: colorScheme.error, size: 20),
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
                    onPressed: _loading ? null : () => Navigator.of(context).pop(),
                    child: Text(_importResult != null ? 'Done' : 'Cancel'),
                  ),
                  const SizedBox(width: 8),
                  if (_importResult == null)
                    FilledButton.icon(
                      onPressed: _loading
                          ? null
                          : () {
                              if (_tabController.index == 0) {
                                _onImportFromFile();
                              } else {
                                _onImportFromText();
                              }
                            },
                      icon: _loading
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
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

  Widget _buildFileTab(ThemeData theme, ColorScheme colorScheme) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: _loading ? null : _pickFile,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
              decoration: BoxDecoration(
                border: Border.all(
                  color: colorScheme.outlineVariant,
                  style: BorderStyle.solid,
                  width: 1.5,
                ),
                borderRadius: BorderRadius.circular(12),
                color: colorScheme.surfaceContainerLow,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    _selectedFileName != null
                        ? Icons.insert_drive_file_outlined
                        : Icons.cloud_upload_outlined,
                    size: 40,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _selectedFileName ?? 'Click to select export file',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _selectedFileBytes != null
                        ? '${(_selectedFileBytes!.length / 1024).toStringAsFixed(1)} KB'
                        : 'Supports .json, .csv, .1pux, .zip',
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

  Widget _buildTextTab(ThemeData theme, ColorScheme colorScheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: TextField(
            controller: _rawTextController,
            maxLines: null,
            expands: true,
            textAlignVertical: TextAlignVertical.top,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            decoration: InputDecoration(
              hintText: 'Paste CSV rows (e.g. name,url,username,password) or JSON payload here…',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              filled: true,
              fillColor: colorScheme.surfaceContainerLow,
              contentPadding: const EdgeInsets.all(12),
            ),
          ),
        ),
      ],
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
                  ? Colors.green.withValues(alpha: 0.1)
                  : colorScheme.errorContainer.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isSuccess ? Colors.green : colorScheme.error,
              ),
            ),
            child: Column(
              children: [
                Icon(
                  isSuccess ? Icons.check_circle : Icons.warning_amber_rounded,
                  color: isSuccess ? Colors.green : colorScheme.error,
                  size: 40,
                ),
                const SizedBox(height: 8),
                Text(
                  isSuccess ? 'Import Complete' : 'Import Finished with Warnings',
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
                borderRadius: BorderRadius.circular(8),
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
