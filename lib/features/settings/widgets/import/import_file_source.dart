part of '../import_data_dialog.dart';

// Import dialog: picking a file or importing from another app, and the
// .nxp export password prompt.

extension _ImportFileSource on _ImportDataDialogState {
  Future<void> _pickFile() async {
    if (_loading || _pickerOpening) return;
    _setState(() {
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
        if (mounted) _setState(() => _pickerOpening = false);
        return;
      }

      final file = result.files.first;
      if (file.path == null || file.path!.isEmpty) {
        _setState(() {
          _pickerOpening = false;
          _errorMessage = 'The selected file could not be accessed.';
        });
        return;
      }

      _setState(() {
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
        _setState(() {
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
    _setState(() {
      _errorMessage = null;
      _importResult = null;
      _transferOpening = true;
    });

    String? cxf;
    try {
      cxf = await PlatformService.importFromProvider();
    } on PlatformException catch (e) {
      if (mounted) {
        _setState(() {
          _transferOpening = false;
          _errorMessage = e.message ?? 'Credential transfer failed.';
        });
      }
      return;
    }
    if (mounted) _setState(() => _transferOpening = false);

    final cxfDoc = cxf;
    if (cxfDoc == null || cxfDoc.isEmpty) return;
    if (cxfDoc.length > 50 * 1024 * 1024) {
      if (mounted) {
        _setState(() {
          _errorMessage = 'Transferred credential file exceeds 50 MB limit.';
        });
      }
      return;
    }
    if (!mounted) return;
    _setState(() {
      _selectedFileName = 'Credential transfer';
      _selectedFilePath = null;
      _selectedFileBytes = Uint8List.fromList(utf8.encode(cxfDoc));
    });
    await _onImportFromFile();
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
        final fileLength = await file.length();
        if (fileLength > 50 * 1024 * 1024) {
          throw StateError(
            'Selected file is too large (${(fileLength / (1024 * 1024)).toStringAsFixed(1)} MB). '
            'Maximum allowed import size is 50 MB.',
          );
        }
        bytes = await file.readAsBytes();
      } on VaultError catch (e) {
        if (mounted) {
          _setState(() {
            _errorMessage = e is StorageError
                ? 'Import could not be completed: ${e.detail}'
                : e.userMessage;
            _loading = false;
          });
        }
        return;
      } catch (e) {
        if (mounted) {
          _setState(
            () => _errorMessage = 'Could not read the selected file: $e',
          );
        }
        return;
      }
    }

    if (bytes == null || bytes.isEmpty) {
      if (mounted) {
        _setState(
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
      _setState(() => _loading = true);
      try {
        final decryptedJson = await VaultService.instance.decryptNxpExport(
          payload: bytes,
          exportPassword: exportPass,
        );
        bytes = Uint8List.fromList(utf8.encode(decryptedJson));
      } catch (e) {
        if (mounted) {
          _setState(() {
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

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final primaryAccent = scheme.primary;
    final titleColor = scheme.onSurface;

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
                    color: primaryAccent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: primaryAccent.withValues(alpha: 0.20),
                    ),
                  ),
                  child: Icon(
                    Icons.lock_outline,
                    color: primaryAccent,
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
                    color: titleColor,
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
                        color: titleColor.withValues(alpha: 0.7),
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
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              TextButton.icon(
                onPressed: () => Navigator.of(ctx).pop(null),
                icon: const Icon(Icons.close_rounded, size: 18),
                label: const Text('Cancel', maxLines: 1, softWrap: false),
              ),
              FilledButton.icon(
                key: const Key('nxp_decrypt_submit_button'),
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                ),
                onPressed: () {
                  if (controller.text.isEmpty) {
                    setDlgState(() => localError = 'Password cannot be empty');
                  } else {
                    Navigator.of(ctx).pop(controller.text);
                  }
                },
                icon: const Icon(Icons.lock_open_rounded, size: 18),
                label: const Text('Unlock', maxLines: 1, softWrap: false),
              ),
            ],
          );
        },
      ),
    );
  }
}
