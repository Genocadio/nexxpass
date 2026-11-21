import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/errors/vault_errors.dart';
import '../../../services/sync/account_recovery_service.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/filled_button_spinner.dart';

/// Modal dialog for exporting an encrypted Account Recovery backup file (.nxprec).
///
/// Strictly requires the user's Master Password to authenticate and encrypt
/// the recovery backup. Biometrics are disallowed by design for recovery file export.
class ExportAccountRecoveryDialog extends StatefulWidget {
  const ExportAccountRecoveryDialog({super.key, this.onSaveFile});

  /// Optional test hook to intercept file saving without calling native FilePicker.
  @visibleForTesting
  final Future<String?> Function(String fileName, Uint8List bytes)? onSaveFile;

  @override
  State<ExportAccountRecoveryDialog> createState() => _ExportAccountRecoveryDialogState();
}

class _ExportAccountRecoveryDialogState extends State<ExportAccountRecoveryDialog> {
  final TextEditingController _masterPassCtrl = TextEditingController();
  bool _obscurePass = true;
  bool _loading = false;
  String? _errorMessage;

  @override
  void dispose() {
    _masterPassCtrl.dispose();
    super.dispose();
  }

  bool get _canSubmit => !_loading && _masterPassCtrl.text.isNotEmpty;

  Future<void> _performExport() async {
    final masterPass = _masterPassCtrl.text;
    if (masterPass.isEmpty) {
      setState(() => _errorMessage = 'Please enter your master password.');
      return;
    }

    setState(() {
      _loading = true;
      _errorMessage = null;
    });

    try {
      final masterBytes = encodeMasterPassword(masterPass);
      await VaultService.instance.verifyMasterPassword(masterBytes);

      final payloadBytes = await AccountRecoveryService.instance.exportEncryptedRecovery(
        masterPassword: masterPass,
      );

      final now = DateTime.now();
      String pad(int n) => n.toString().padLeft(2, '0');
      final timestamp =
          '${now.year}${pad(now.month)}${pad(now.day)}_${pad(now.hour)}${pad(now.minute)}${pad(now.second)}';
      final defaultFileName = 'nexxpass_account_recovery_$timestamp.nxprec';

      String? savedLocation;
      if (widget.onSaveFile != null) {
        savedLocation = await widget.onSaveFile!(defaultFileName, payloadBytes);
      } else {
        savedLocation = await FilePicker.platform.saveFile(
          dialogTitle: 'Save Encrypted Recovery Backup',
          fileName: defaultFileName,
          type: FileType.any,
          bytes: payloadBytes,
        );

        if (savedLocation != null && !Platform.isAndroid && !Platform.isIOS) {
          final file = File(savedLocation);
          if (!await file.exists() || (await file.length()) == 0) {
            await file.writeAsBytes(payloadBytes, flush: true);
          }
        }
      }

      if (!mounted) return;

      if (savedLocation == null) {
        setState(() => _loading = false);
        return;
      }

      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop(true);
      messenger.showSnackBar(
        const SnackBar(
          content: Row(
            children: [
              Icon(Icons.check_circle_outline, color: Colors.greenAccent),
              SizedBox(width: 10),
              Expanded(
                child: Text('Account recovery backup (.nxprec) exported successfully.'),
              ),
            ],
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

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Row(
        children: [
          Icon(Icons.shield_outlined, size: 24),
          SizedBox(width: 10),
          Text('Export Account Recovery', style: TextStyle(fontSize: 18)),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Creates an encrypted, tamper-evident backup of your sync credentials (.nxprec). You can use this file to restore your account without typing recovery phrases.',
              style: TextStyle(
                fontSize: 13,
                color: scheme.onSurface.withValues(alpha: 0.7),
                height: 1.35,
              ),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: scheme.primary.withValues(alpha: 0.2),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.lock_outline, size: 20, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Protected by your Master Password. Biometric unlock cannot be used for recovery exports.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onPrimaryContainer,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _errorMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              key: const Key('recovery_master_password_field'),
              controller: _masterPassCtrl,
              obscureText: _obscurePass,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Master Password',
                prefixIcon: const Icon(Icons.password_outlined),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePass ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                  ),
                  onPressed: () => setState(() => _obscurePass = !_obscurePass),
                ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (_canSubmit) _performExport();
              },
            ),
          ],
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
          key: const Key('recovery_export_submit_button'),
          onPressed: _canSubmit ? _performExport : null,
          icon: _loading
              ? const FilledButtonSpinner(size: 18)
              : const Icon(Icons.download_rounded, size: 18),
          label: const Text('Export', maxLines: 1, softWrap: false),
        ),
      ],
    );
  }
}
