import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/vault_errors.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../../widgets/rounded_spinner.dart';

/// Asks for the master password again before a sensitive step and checks
/// it with the slow key derivation, a spinner showing meanwhile; a wrong
/// password shows in place. Closes with what [verify] returns, or null when
/// cancelled.
class MasterPasswordReentryDialog extends ConsumerStatefulWidget {
  const MasterPasswordReentryDialog({
    super.key,
    required this.subtitle,
    required this.verify,
    this.confirmLabel = 'Confirm',
  });

  /// Why the password is asked for, shown under the title.
  final String subtitle;

  /// Label of the confirm button.
  final String confirmLabel;

  /// Checks the password and returns the result the dialog closes with.
  final Future<List<int>> Function(String password) verify;

  @override
  ConsumerState<MasterPasswordReentryDialog> createState() =>
      _MasterPasswordReentryDialogState();
}

class _MasterPasswordReentryDialogState
    extends ConsumerState<MasterPasswordReentryDialog> {
  final _passwordCtrl = TextEditingController();
  bool _obscure = true;
  bool _checking = false;
  String? _error;

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final password = _passwordCtrl.text;
    if (password.isEmpty || _checking) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final result = await widget.verify(password);
      if (mounted) {
        Navigator.of(context).pop(result);
      } else {
        result.fillRange(0, result.length, 0);
      }
    } on VaultError catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = e.userMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = 'Could not check the password.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MacosGlassDialog(
      title: 'Confirm Master Password',
      subtitle: widget.subtitle,
      icon: CupertinoIcons.lock_fill,
      maxWidth: 400,
      actions: [
        MacosGlassPillButton(
          label: 'Cancel',
          onPressed: _checking ? null : () => Navigator.of(context).pop(),
        ),
        MacosGlassPillButton(
          label: _checking ? 'Checking…' : widget.confirmLabel,
          primary: true,
          onPressed: _checking ? null : _submit,
        ),
      ],
      child: TextField(
        controller: _passwordCtrl,
        obscureText: _obscure,
        autofocus: true,
        enabled: !_checking,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: 'Master password',
          errorText: _error,
          prefixIcon: const Icon(CupertinoIcons.lock, size: 18),
          suffixIcon: _checking
              ? const Padding(
                  padding: EdgeInsets.all(14),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: RoundedSpinner(strokeWidth: 2),
                  ),
                )
              : IconButton(
                  icon: Icon(
                    _obscure ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
                    size: 18,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
        ),
      ),
    );
  }
}

/// Asks for the master password and checks it, for steps that only need
/// proof (leaving sync with erase, erasing, uninstalling). True once it is
/// right; false when cancelled.
Future<bool> confirmMasterPassword(
  BuildContext context, {
  required String subtitle,
  String confirmLabel = 'Confirm',
}) async {
  final ok = await showDialog<List<int>>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => MasterPasswordReentryDialog(
      subtitle: subtitle,
      confirmLabel: confirmLabel,
      verify: (password) async {
        final bytes = encodeMasterPassword(password);
        try {
          await VaultService.instance.verifyMasterPassword(bytes);
          return <int>[]; // growable: the dialog may zero it
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
      },
    ),
  );
  return ok != null;
}
