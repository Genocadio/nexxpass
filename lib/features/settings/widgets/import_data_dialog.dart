import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/rust_api.dart' as rust;
import '../../../../app/tokens.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../services/platform_service.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../../../widgets/new_folder_dialog.dart';
import '../../vault/providers/vault_provider.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../widgets/rounded_spinner.dart';

part 'import/import_file_source.dart';
part 'import/import_scan_apply.dart';
part 'import/import_dialog_body.dart';
part 'import/import_folder_choice.dart';
part 'import/import_conflict_review.dart';
part 'import/import_summary_views.dart';

const _monthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Formats a unix timestamp as `Jan 4, 2030`, or `Unknown` when absent.
///
/// Deliberately hand-rolled: the app does not depend on `intl`.
String formatImportDate(int? unixSeconds) {
  if (unixSeconds == null || unixSeconds <= 0) return 'Unknown';
  final d = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000).toLocal();
  return '${_monthNames[d.month - 1]} ${d.day}, ${d.year}';
}

/// A comprehensive modal dialog for importing vault records.
class ImportDataDialog extends ConsumerStatefulWidget {
  const ImportDataDialog({
    super.key,
    this.initialPayloadBytes,
    this.initialExportPassword,
  });

  /// Export bytes already in memory, so widget tests can drive the whole
  /// scan → review → apply flow without the platform file picker.
  @visibleForTesting
  final List<int>? initialPayloadBytes;

  /// Optional password to auto-decrypt encrypted .nxp payloads during testing.
  @visibleForTesting
  final String? initialExportPassword;

  @override
  ConsumerState<ImportDataDialog> createState() => _ImportDataDialogState();
}

class _ImportDataDialogState extends ConsumerState<ImportDataDialog> {
  @override
  void initState() {
    super.initState();
    final preset = widget.initialPayloadBytes;
    if (preset != null && preset.isNotEmpty) {
      final isNxp =
          preset.length >= 4 &&
          preset[0] == 0x4E &&
          preset[1] == 0x45 &&
          preset[2] == 0x58 &&
          preset[3] == 0x50;
      _selectedFileName = isNxp ? 'test-export.nxp' : 'test-export.1pux';
      _selectedFileBytes = Uint8List.fromList(preset);
    }
    // Without a preset the dialog always opens on the pick prompt: the user
    // chooses between a file and a direct transfer from another app — the
    // platform picker is only ever opened explicitly by tapping the file
    // option.
    // Load the folder tree first: an import needs somewhere to land, and a
    // vault without a folder is told so instead of being filed at the root.
    _loadFolders();
  }

  String? _selectedFileName;
  String? _selectedFilePath;
  Uint8List? _selectedFileBytes;
  bool _loading = false;
  bool _pickerOpening = false;
  bool _transferOpening = false;
  String? _errorMessage;
  rust.ImportResult? _importResult;

  // ── Destination folder ─────────────────────────────────────────────────
  /// Every folder in the vault, flat; the path labels are rebuilt from
  /// `parentUuid` where they are shown.
  List<rust.Folder> _folders = const [];

  /// False until the first folder read settles, so the "add a folder first"
  /// panel never flashes over a vault that already has folders.
  bool _foldersLoaded = false;

  /// Where the records this run inserts are written. One folder means the
  /// choice is made for the user; zero folders never reach a write — the
  /// dialog asks for a folder first.
  String? _destinationFolderUuid;

  /// True while the dialog is asking where the import should land — shown
  /// before anything is written.
  bool _awaitingFolderChoice = false;

  /// True when the export's own folder names are to be honoured (false folds
  /// everything into the one folder picked below).
  bool _groupByExport = true;

  // ── Duplicate review state ─────────────────────────────────────────────
  rust.ImportScan? _scan;
  Uint8List? _scannedBytes;
  final Map<int, rust.ImportAction> _resolved = {};
  bool _skipAll = false;
  bool _mergeAll = false;

  /// Part-file extensions cannot call the protected [setState]; they call
  /// this instead.
  void _setState(VoidCallback fn) => setState(fn);

  bool get _mustChooseFolder => _awaitingFolderChoice && _scan != null;

  /// Folder names the export brought with it.
  List<String> get _exportFolderNames => _scan?.folderNames ?? const [];

  /// The filing question only exists when there is something to file *into*:
  /// an export with its own grouping, or a vault with a real choice.
  bool get _showsGroupingChoice =>
      _exportFolderNames.isNotEmpty && _folders.isNotEmpty;

  /// Every candidate the scan found that already exists in the vault.
  List<rust.ImportCandidate> get _conflicts {
    final scan = _scan;
    if (scan == null) return const [];
    return scan.candidates.where((c) => c.existing != null).toList();
  }

  rust.ImportCandidate? get _currentConflict {
    for (final c in _conflicts) {
      if (!_resolved.containsKey(c.index)) return c;
    }
    return null;
  }

  /// The action a candidate gets when imported: an explicit per-record
  /// decision first, then the bulk choice, else insert. Every count, every
  /// footer and the final plan read the same answer through this.
  rust.ImportAction _actionFor(rust.ImportCandidate c) {
    final resolved = _resolved[c.index];
    if (resolved != null) return resolved;
    if (c.existing == null) return rust.ImportAction.insert;
    if (_skipAll) return rust.ImportAction.skip;
    if (_mergeAll) return rust.ImportAction.merge;
    return rust.ImportAction.insert;
  }

  int get _insertCount => _scan!.candidates
      .where((c) => _actionFor(c) == rust.ImportAction.insert)
      .length;

  int get _mergeCount => _scan!.candidates
      .where((c) => _actionFor(c) == rust.ImportAction.merge)
      .length;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final primaryAccent = colorScheme.primary;
    final titleColor = colorScheme.onSurface;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
          child: Material(
            color: isDark
                ? AppPalette.surfaceDark.withValues(alpha: 0.96)
                : Colors.white.withValues(alpha: 0.96),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              side: BorderSide(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.black.withValues(alpha: 0.08),
                width: 1.0,
              ),
            ),
            child: Container(
              key: const Key('import-dialog-card'),
              constraints: const BoxConstraints(maxWidth: 500, maxHeight: 720),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
              decoration: BoxDecoration(
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.12),
                    blurRadius: 28,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Dialog Header (Justify Centered)
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: primaryAccent.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(AppRadius.md),
                          border: Border.all(
                            color: primaryAccent.withValues(alpha: 0.20),
                          ),
                        ),
                        child: Icon(
                          Icons.file_download_outlined,
                          color: primaryAccent,
                          size: 20,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Import Vault Data',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 17,
                          letterSpacing: -0.3,
                          color: titleColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _importResult != null
                            ? 'Here is what changed'
                            : _mustChooseFolder
                            ? (_exportFolderNames.isNotEmpty
                                  ? 'Choose how these records are filed'
                                  : 'Choose where these records land')
                            : _scan != null
                            ? 'Review duplicates before writing'
                            : 'Import from a file or from another app',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // The pick prompt sizes to its content (two buttons + the
                  // footer Cancel) so the dialog stays compact; every other
                  // state claims the full height budget for its lists/reviews
                  // and scrolls inside it. This mirrors the pick-prompt branch
                  // of _buildBody exactly.
                  if (_importResult == null &&
                      _folders.isNotEmpty &&
                      !_mustChooseFolder &&
                      _scan == null &&
                      _selectedFileName == null)
                    _buildBody(theme, colorScheme)
                  else
                    Expanded(child: _buildBody(theme, colorScheme)),

                  if (_errorMessage != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: colorScheme.errorContainer.withValues(
                          alpha: 0.7,
                        ),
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
                  _buildActions(theme, colorScheme),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
