import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/rust/api/core.dart' as rust;
import '../../../../app/tokens.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../services/platform_service.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../../../widgets/new_folder_dialog.dart';
import '../../vault/providers/vault_provider.dart';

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
        _scan = null;
        _resolved.clear();
        _skipAll = false;
        _mergeAll = false;
        _awaitingFolderChoice = false;
        _groupByExport = true;
      });

      // Automatically scan and import without requiring a redundant button click
      await _onImportFromFile();
    } catch (e) {
      if (mounted) {
        setState(() {
          _pickerOpening = false;
          _errorMessage = 'Could not open the file picker: $e';
        });
      }
    }
  }

  /// Pulls a FIDO Credential Exchange (CXF) document straight out of another
  /// installed credential manager via Android's system-mediated transfer,
  /// then feeds it through the exact same scan/review/apply pipeline as a
  /// picked file — only the transport differs (a platform URI grant instead
  /// of the file picker).
  ///
  /// Null from the channel means the user dismissed the system selector or
  /// no provider offers an export: not an error, so nothing is surfaced.
  Future<void> _importFromApp() async {
    if (_loading || _pickerOpening || _transferOpening) return;
    setState(() {
      _errorMessage = null;
      _importResult = null;
      _transferOpening = true;
    });

    String? cxf;
    try {
      cxf = await PlatformService.importFromProvider();
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() {
          _transferOpening = false;
          _errorMessage = e.message ?? 'Credential transfer failed.';
        });
      }
      return;
    }
    if (mounted) setState(() => _transferOpening = false);

    final cxfDoc = cxf;
    if (cxfDoc == null || cxfDoc.isEmpty) return;
    _logCxfPasskeys(cxfDoc);
    if (!mounted) return;
    setState(() {
      _selectedFileName = 'Credential transfer';
      _selectedFilePath = null;
      _selectedFileBytes = Uint8List.fromList(utf8.encode(cxfDoc));
    });
    await _onImportFromFile();
  }

  /// [PasskeyTrace] dumps the passkey credentials of a received CXF document
  /// exactly as the exporter wrote them, before any parsing — the "what the
  /// source app transfers" half of the credential-id comparison against the
  /// allowCredentials of a later sign-in request.
  ///
  /// One passkey per debugPrint: logcat truncates a single line around 1000
  /// bytes, which previously cut the dump off mid-entry and hid exactly the
  /// google.com credentials the comparison was about.
  void _logCxfPasskeys(String cxfDoc) {
    try {
      final root = jsonDecode(cxfDoc);
      final passkeys = <Map<String, Object?>>[];
      if (root is Map<String, dynamic>) {
        final accounts = root['accounts'];
        if (accounts is List) {
          for (final account in accounts) {
            if (account is! Map) continue;
            final items = account['items'];
            if (items is! List) continue;
            for (final item in items) {
              if (item is! Map) continue;
              final creds = item['credentials'];
              if (creds is! List) continue;
              for (final c in creds) {
                if (c is! Map || c['type'] != 'passkey') continue;
                passkeys.add({
                  'title': item['title'],
                  'username': c['username'] ?? item['username'],
                  'credentialId': c['credentialId'],
                  'rpId': c['rpId'],
                });
              }
            }
          }
        }
      }
      debugPrint(
        '[PasskeyTrace] CXF received: ${passkeys.length} passkey(s)',
      );
      for (var i = 0; i < passkeys.length; i++) {
        debugPrint('[PasskeyTrace] CXF passkey[$i] ${passkeys[i]}');
      }
    } catch (e) {
      debugPrint('[PasskeyTrace] CXF passkey dump failed: $e');
    }
  }

  Future<void> _onImportFromFile() async {
    if (_loading) return;
    // No folder, no import — the body is asking for one already.
    if (_folders.isEmpty) return;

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
        return;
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

    if (_isNxpExport(bytes, _selectedFileName)) {
      final exportPass =
          widget.initialExportPassword ?? await _promptNxpPassword();
      if (exportPass == null) {
        return;
      }
      setState(() => _loading = true);
      try {
        final decryptedJson = await VaultService.instance.decryptNxpExport(
          payload: bytes,
          exportPassword: exportPass,
        );
        bytes = Uint8List.fromList(utf8.encode(decryptedJson));
      } catch (e) {
        if (mounted) {
          setState(() {
            _loading = false;
            _errorMessage = e is VaultError
                ? (e is CryptoError
                      ? 'Incorrect export password or corrupted .nxp file.'
                      : e.userMessage)
                : 'Failed to decrypt .nxp export: $e';
          });
        }
        return;
      }
    }

    await _scanAndReviewOrApply(payloadBytes: bytes);
  }

  bool _isNxpExport(Uint8List bytes, String? filename) {
    if (filename != null && filename.toLowerCase().endsWith('.nxp')) {
      return true;
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x4E &&
        bytes[1] == 0x45 &&
        bytes[2] == 0x58 &&
        bytes[3] == 0x50) {
      return true;
    }
    return false;
  }

  Future<String?> _promptNxpPassword() async {
    final controller = TextEditingController();
    bool obscure = true;
    String? localError;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : AppColors.mainBlack;

    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          return AlertDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 20,
            ),
            title: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: primaryBlack.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: primaryBlack.withValues(alpha: 0.12),
                    ),
                  ),
                  child: Icon(
                    Icons.lock_outline,
                    color: primaryBlack,
                    size: 22,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Encrypted Backup (.nxp)',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                    letterSpacing: -0.3,
                    color: primaryBlack,
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'This backup is encrypted. Enter the password set when exporting this file.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: primaryBlack.withValues(alpha: 0.7),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      key: const Key('nxp_decrypt_password_field'),
                      controller: controller,
                      obscureText: obscure,
                      autofocus: true,
                      decoration: InputDecoration(
                        labelText: 'Export Password',
                        errorText: localError,
                        suffixIcon: IconButton(
                          icon: Icon(
                            obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () =>
                              setDlgState(() => obscure = !obscure),
                        ),
                      ),
                      onSubmitted: (val) {
                        if (val.isEmpty) {
                          setDlgState(
                            () => localError = 'Password cannot be empty',
                          );
                        } else {
                          Navigator.of(ctx).pop(val);
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(null),
                child: const Text('Cancel'),
              ),
              FilledButton(
                key: const Key('nxp_decrypt_submit_button'),
                style: FilledButton.styleFrom(
                  backgroundColor: isDark ? Colors.white : AppColors.mainBlack,
                  foregroundColor: isDark ? AppColors.mainBlack : Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: isDark ? Colors.white24 : Colors.transparent,
                    ),
                  ),
                ),
                onPressed: () {
                  if (controller.text.isEmpty) {
                    setDlgState(() => localError = 'Password cannot be empty');
                  } else {
                    Navigator.of(ctx).pop(controller.text);
                  }
                },
                child: const Text('Unlock & Scan'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Reads the export without writing, then either asks about duplicates or —
  /// when there are none — imports everything straight away.
  Future<void> _scanAndReviewOrApply({required Uint8List payloadBytes}) async {
    if (_folders.isEmpty) return;
    _scannedBytes = payloadBytes;
    setState(() {
      _loading = true;
      _errorMessage = null;
      _importResult = null;
      _scan = null;
      _resolved.clear();
      _skipAll = false;
      _mergeAll = false;
      _groupByExport = true;
    });

    try {
      final scan = await VaultService.instance.scanImport(
        payload: payloadBytes,
        format: rust.ImportFormat.autoDetect,
      );
      if (!mounted) return;

      // Re-read the folders: the scan is the last moment a choice can be
      // made without having written anything.
      await _loadFolders();
      if (!mounted) return;

      final grouping = scan.folderNames.isNotEmpty && _folders.isNotEmpty;

      if (grouping || _folders.length > 1) {
        // Either the export carries folder names worth asking about, or the
        // vault holds more than one folder — and nothing has been written
        // yet, so ask before the data lands.
        setState(() {
          _scan = scan;
          _destinationFolderUuid = _defaultDestination();
          _groupByExport = grouping;
          _awaitingFolderChoice = true;
          _loading = false;
        });
        return;
      }
      _destinationFolderUuid = _defaultDestination();

      if (scan.duplicateCount == 0) {
        // Nothing to ask about — every record is new, so write them all.
        await _applyPlan(payloadBytes, [
          for (final c in scan.candidates)
            rust.ImportPlanEntry(
              index: c.index,
              action: rust.ImportAction.insert,
            ),
        ]);
        return;
      }

      setState(() {
        _scan = scan;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = _describeError(e);
          _loading = false;
        });
      }
    }
  }

  /// Turn the scan plus the decisions made so far into a per-record plan.
  List<rust.ImportPlanEntry> _buildPlan() {
    final scan = _scan;
    if (scan == null) return const [];
    final plan = <rust.ImportPlanEntry>[];
    for (final c in scan.candidates) {
      if (c.existing == null) {
        plan.add(
          rust.ImportPlanEntry(
            index: c.index,
            action: rust.ImportAction.insert,
          ),
        );
        continue;
      }
      final action = _actionFor(c);
      plan.add(
        rust.ImportPlanEntry(
          index: c.index,
          action: action,
          mergeUuid: action == rust.ImportAction.merge
              ? c.existing!.uuid
              : null,
        ),
      );
    }
    return plan;
  }

  Future<void> _applyPlan(
    Uint8List payloadBytes,
    List<rust.ImportPlanEntry> forcedPlan,
  ) async {
    final plan = forcedPlan.isNotEmpty ? forcedPlan : _buildPlan();

    setState(() {
      _loading = true;
      _errorMessage = null;
      _importResult = null;
    });

    try {
      final result = await VaultService.instance.applyImport(
        payload: payloadBytes,
        format: rust.ImportFormat.autoDetect,
        plan: plan,
        folderUuid: _destinationFolderUuid,
        groupByExportFolder: _groupByExport,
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
          _scan = null;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = _describeError(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadFolders() async {
    try {
      final folders = await VaultService.instance.listFolders();
      if (!mounted) return;
      setState(() {
        _folders = folders;
        _foldersLoaded = true;
      });
    } catch (_) {
      // A v1 vault has no folder table; report it as "no folder yet" so the
      // gate explains what is missing instead of failing at write time.
      if (mounted) setState(() => _foldersLoaded = true);
    }
  }

  /// The folder the import lands in when nobody was asked: the same default
  /// the rest of the app uses — the starred folder, else the oldest.
  String? _defaultDestination() => defaultFolderUuid(_folders);

  List<rust.Folder> _sortedFolders() => _folders.toList()
    ..sort(
      (a, b) =>
          _folderPath(a).toLowerCase().compareTo(_folderPath(b).toLowerCase()),
    );

  /// `Work / AWS` for a folder, walking the encrypted parent links.
  String _folderPath(rust.Folder folder) {
    final parts = <String>[folder.name];
    var parent = folder.parentUuid;
    var hops = 0;
    while (parent != null && hops++ < 32) {
      final target = _folders.where((f) => f.uuid == parent);
      if (target.isEmpty) break;
      final found = target.first;
      parts.insert(0, found.name);
      parent = found.parentUuid;
    }
    return parts.join(' / ');
  }

  /// The user picked a destination: carry on with the duplicate review, or
  /// — when there is nothing to review — write the batch straight away.
  Future<void> _chooseDestination(String? folderUuid) async {
    if (_loading) return;
    final scan = _scan;
    final bytes = _scannedBytes;
    if (scan == null || bytes == null) return;
    final applyNow = scan.duplicateCount == 0;
    setState(() {
      _destinationFolderUuid = folderUuid;
      _awaitingFolderChoice = false;
      if (applyNow) _loading = true;
    });
    if (!applyNow) return;
    await _applyPlan(bytes, [
      for (final c in scan.candidates)
        rust.ImportPlanEntry(index: c.index, action: rust.ImportAction.insert),
    ]);
  }

  String _describeError(Object e) {
    if (e is StorageError) return e.detail;
    if (e is InvalidRecordError) return e.detail;
    if (e is CryptoError) return e.detail;
    return e.toString().replaceFirst('Exception: ', '');
  }

  void _resolveCurrent(rust.ImportAction action) {
    final current = _currentConflict;
    if (current == null || _loading) return;
    setState(() => _resolved[current.index] = action);
    if (_currentConflict == null) {
      // Last conflict decided — write it out without another click.
      final bytes = _scannedBytes;
      if (bytes != null) _applyPlan(bytes, const []);
    }
  }

  void _setSkipAll(bool? value) {
    if (_loading) return;
    setState(() {
      _skipAll = value ?? false;
      // Bulk choices answer the same question, so only one can be on.
      if (_skipAll) _mergeAll = false;
    });
  }

  void _setMergeAll(bool? value) {
    if (_loading) return;
    setState(() {
      _mergeAll = value ?? false;
      if (_mergeAll) _skipAll = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : AppColors.mainBlack;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Material(
            color: isDark
                ? const Color(0xFF16161B).withValues(alpha: 0.94)
                : Colors.white.withValues(alpha: 0.96),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.16)
                    : Colors.white.withValues(alpha: 0.8),
                width: 1.2,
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
                          color: primaryBlack.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: primaryBlack.withValues(alpha: 0.12),
                          ),
                        ),
                        child: Icon(
                          Icons.file_download_outlined,
                          color: primaryBlack,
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
                          color: primaryBlack,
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
        borderRadius: BorderRadius.circular(12),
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
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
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
          const CircularProgressIndicator(),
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
      return const Center(child: CircularProgressIndicator());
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

  /// Creates the folder an import is waiting for, then lets the dialog carry
  /// on with whatever the user had already picked.
  Future<void> _createFolderForImport() async {
    final name = await promptNewFolderName(context);
    if (name == null || !mounted) return;
    try {
      await VaultService.instance.addFolder(name: name, parentUuid: null);
    } on VaultError catch (e) {
      if (mounted) setState(() => _errorMessage = e.userMessage);
      return;
    }
    await _loadFolders();
  }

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
            onTap: () => setState(() => _groupByExport = true),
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
            onTap: () => setState(() => _groupByExport = false),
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
                      : () => setState(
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
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                  color: theme.brightness == Brightness.dark
                      ? Colors.white24
                      : Colors.transparent,
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
            ),
          ),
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
                borderRadius: BorderRadius.circular(14),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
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
