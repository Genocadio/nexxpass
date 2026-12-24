import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/errors/vault_errors.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../../../app/tokens.dart';
import '../../../widgets/app_toast.dart';

enum ExportVaultType { encryptedNxp, unencryptedJson }

/// A secure modal dialog for exporting vault data.
///
/// Supports strongly encrypted backups (`.nxp`) using Argon2id + XChaCha20-Poly1305,
/// as well as unencrypted JSON exports (`.json`) with mandatory warning acknowledgment.
/// Both formats require re-entering the Master Password for authorization.
class ExportVaultDialog extends StatefulWidget {
  const ExportVaultDialog({super.key, this.onSaveFile});

  /// Optional test hook to intercept file saving without calling FilePicker.
  @visibleForTesting
  final Future<String?> Function(String fileName, Uint8List bytes)? onSaveFile;

  @override
  State<ExportVaultDialog> createState() => _ExportVaultDialogState();
}

class _ExportVaultDialogState extends State<ExportVaultDialog> {
  ExportVaultType _exportType = ExportVaultType.encryptedNxp;

  final TextEditingController _masterPassCtrl = TextEditingController();
  final TextEditingController _exportPassCtrl = TextEditingController();
  final TextEditingController _confirmPassCtrl = TextEditingController();

  bool _obscureMasterPass = true;
  bool _obscureExportPass = true;
  bool _obscureConfirmPass = true;

  bool _acknowledgedPlaintextRisk = false;
  bool _loading = false;
  String? _errorMessage;

  @override
  void dispose() {
    _masterPassCtrl.dispose();
    _exportPassCtrl.dispose();
    _confirmPassCtrl.dispose();
    super.dispose();
  }

  bool get _canSubmit {
    if (_loading) return false;
    if (_masterPassCtrl.text.isEmpty) return false;

    if (_exportType == ExportVaultType.encryptedNxp) {
      if (_exportPassCtrl.text.isEmpty) return false;
      if (_confirmPassCtrl.text.isEmpty) return false;
      if (_exportPassCtrl.text != _confirmPassCtrl.text) return false;
    } else {
      if (!_acknowledgedPlaintextRisk) return false;
    }

    return true;
  }

  Future<void> _performExport() async {
    final masterPass = _masterPassCtrl.text;
    if (masterPass.isEmpty) {
      setState(() => _errorMessage = 'Please enter your master password.');
      return;
    }

    if (_exportType == ExportVaultType.encryptedNxp) {
      final exportPass = _exportPassCtrl.text;
      final confirmPass = _confirmPassCtrl.text;
      if (exportPass.isEmpty) {
        setState(() => _errorMessage = 'Please enter an export password.');
        return;
      }
      if (exportPass != confirmPass) {
        setState(() => _errorMessage = 'Export passwords do not match.');
        return;
      }
    } else {
      if (!_acknowledgedPlaintextRisk) {
        setState(
          () => _errorMessage = 'Please acknowledge the security warning.',
        );
        return;
      }
    }

    setState(() {
      _loading = true;
      _errorMessage = null;
    });

    try {
      // 1. Verify master password before proceeding.
      final masterBytes = encodeMasterPassword(masterPass);
      await VaultService.instance.verifyMasterPassword(masterBytes);

      // 2. Generate export payload.
      final now = DateTime.now();
      String pad(int n) => n.toString().padLeft(2, '0');
      final timestamp =
          '${now.year}${pad(now.month)}${pad(now.day)}_${pad(now.hour)}${pad(now.minute)}${pad(now.second)}';

      final Uint8List payloadBytes;
      final String defaultFileName;

      if (_exportType == ExportVaultType.encryptedNxp) {
        defaultFileName = 'nexxpass_backup_$timestamp.nxp';
        payloadBytes = await VaultService.instance.exportVaultEncrypted(
          exportPassword: _exportPassCtrl.text,
        );
      } else {
        defaultFileName = 'nexxpass_export_$timestamp.json';
        final jsonStr = await VaultService.instance.exportVaultJson();
        payloadBytes = Uint8List.fromList(utf8.encode(jsonStr));
      }

      // 3. Save via FilePicker or test hook.
      String? savedLocation;
      if (widget.onSaveFile != null) {
        savedLocation = await widget.onSaveFile!(defaultFileName, payloadBytes);
      } else {
        savedLocation = await FilePicker.platform.saveFile(
          dialogTitle: 'Save Vault Export',
          fileName: defaultFileName,
          type: FileType.any,
          // file_picker's macOS implementation rejects `bytes`; on desktop we
          // write the payload to the returned path below. Android/iOS require
          // bytes because they save through SAF / the system file picker.
          bytes: (Platform.isAndroid || Platform.isIOS) ? payloadBytes : null,
        );

        // On desktop platforms, ensure bytes are written if FilePicker only returned a path.
        // On mobile (Android/iOS), FilePicker handles writing bytes safely through SAF,
        // so we never attempt a raw file-write fallback that could leak plaintext into public storage.
        if (savedLocation != null && !Platform.isAndroid && !Platform.isIOS) {
          final file = File(savedLocation);
          if (!await file.exists() || (await file.length()) == 0) {
            await file.writeAsBytes(payloadBytes, flush: true);
          }
        }
      }

      if (!mounted) return;

      if (savedLocation == null) {
        // User cancelled save dialog
        setState(() => _loading = false);
        return;
      }

      Navigator.of(context).pop(true);
      AppToast.snack(
        context,
        SnackBar(
          content: Text(
            _exportType == ExportVaultType.encryptedNxp
                ? 'Backup exported'
                : 'Vault exported',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } on VaultError catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = e.userMessage;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = 'Export failed: $e';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final primaryAccent = scheme.primary;
    final titleColor = scheme.onSurface;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      backgroundColor: isDark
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
      title: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: primaryAccent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: primaryAccent.withValues(alpha: 0.20)),
            ),
            child: Icon(
              Icons.file_upload_outlined,
              color: primaryAccent,
              size: 22,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Export Vault',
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
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Choose an export format and authorize with your master password.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),

              // Format Selector. Segments have no icons and ellipsize their
              // label: two labelled+iconed segments are wider than a phone
              // dialog (and far wider at large text scales).
              SegmentedButton<ExportVaultType>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: ExportVaultType.encryptedNxp,
                    label: Text(
                      'Encrypted (.nxp)',
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment(
                    value: ExportVaultType.unencryptedJson,
                    label: Text(
                      'JSON (.json)',
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                selected: {_exportType},
                onSelectionChanged: (selection) {
                  setState(() {
                    _exportType = selection.first;
                    _errorMessage = null;
                  });
                },
              ),
              const SizedBox(height: 16),

              if (_exportType == ExportVaultType.encryptedNxp) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.2),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.security, size: 20, color: scheme.primary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Encrypted with Argon2id and XChaCha20-Poly1305. Store anywhere safely.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  key: const Key('export_password_field'),
                  controller: _exportPassCtrl,
                  obscureText: _obscureExportPass,
                  decoration: InputDecoration(
                    labelText: 'Export Password',
                    hintText: 'Password to protect this backup',
                    prefixIcon: const Icon(Icons.key_outlined),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureExportPass
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed: () => setState(
                        () => _obscureExportPass = !_obscureExportPass,
                      ),
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('export_confirm_password_field'),
                  controller: _confirmPassCtrl,
                  obscureText: _obscureConfirmPass,
                  decoration: InputDecoration(
                    labelText: 'Confirm Export Password',
                    prefixIcon: const Icon(Icons.check_circle_outline),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureConfirmPass
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed: () => setState(
                        () => _obscureConfirmPass = !_obscureConfirmPass,
                      ),
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ] else ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: scheme.error.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 20,
                            color: scheme.error,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Security Warning',
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: scheme.error,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Unencrypted JSON files contain your plaintext passwords, passkeys, TOTP secrets, notes, and personal data outside the encrypted vault. Anyone with access to the file can view your credentials. The app cannot erase or protect copies once saved to downloads, shared, or cloud-synced storage.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                CheckboxListTile(
                  key: const Key('export_acknowledge_checkbox'),
                  value: _acknowledgedPlaintextRisk,
                  onChanged: (val) {
                    setState(() => _acknowledgedPlaintextRisk = val ?? false);
                  },
                  title: Text(
                    'I understand the risks of an unencrypted plaintext export',
                    style: theme.textTheme.bodySmall,
                  ),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                ),
              ],

              const Divider(height: 28),

              // Master Password Authorization
              Text(
                'Master Password Verification',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Enter your current master password to authorize this export operation.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('export_master_password_field'),
                controller: _masterPassCtrl,
                obscureText: _obscureMasterPass,
                decoration: InputDecoration(
                  labelText: 'Master Password',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureMasterPass
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () => setState(
                      () => _obscureMasterPass = !_obscureMasterPass,
                    ),
                  ),
                ),
                onChanged: (_) => setState(() {}),
              ),

              if (_errorMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorMessage!,
                  style: TextStyle(color: scheme.error, fontSize: 13),
                ),
              ],
            ],
          ),
        ),
      ),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        TextButton.icon(
          onPressed: _loading ? null : () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close_rounded, size: 18),
          label: const Text('Cancel', maxLines: 1, softWrap: false),
        ),
        FilledButton.icon(
          key: const Key('export_submit_button'),
          onPressed: _canSubmit ? _performExport : null,
          icon: _loading
              ? const FilledButtonSpinner(size: 18)
              : const Icon(Icons.file_upload, size: 18),
          label: Text(
            _loading ? 'Exporting…' : 'Export',
            maxLines: 1,
            softWrap: false,
          ),
        ),
      ],
    );
  }
}
