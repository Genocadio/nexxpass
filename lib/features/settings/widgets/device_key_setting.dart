import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/errors/vault_errors.dart';
import '../../../services/device_key_service.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/app_switch.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../../widgets/rounded_spinner.dart';

/// Title and subtitle of the device Secret Key row, shared by the macOS and
/// Android layouts.
const deviceKeyTitle = 'Device Secret Key';
const deviceKeySubtitle =
    'A copy of the vault file cannot be opened with the master password '
    'alone';

/// The switch for the device Secret Key (`DeviceKeyService`). Reads the
/// vault's state itself; turning it on warns first, and both directions ask
/// for the master password.
class DeviceKeySwitch extends StatefulWidget {
  const DeviceKeySwitch({super.key, this.activeTrackColor});

  final Color? activeTrackColor;

  @override
  State<DeviceKeySwitch> createState() => _DeviceKeySwitchState();
}

class _DeviceKeySwitchState extends State<DeviceKeySwitch> {
  bool _on = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final on = await VaultService.instance.deviceKeyRequired();
    if (mounted) setState(() => _on = on);
  }

  Future<void> _set(bool enable) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (enable && await _confirmEnable() != true) return;
      if (!mounted) return;
      final done = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _DeviceKeyPasswordDialog(enable: enable),
      );
      if (done == true && mounted) {
        AppToast.show(
          context,
          enable ? 'Device Secret Key is on' : 'Device Secret Key is off',
        );
      }
    } finally {
      await _load();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _confirmEnable() => showDialog<bool>(
    context: context,
    builder: (ctx) => MacosGlassDialog(
      title: 'Turn on the device Secret Key?',
      icon: CupertinoIcons.lock_shield_fill,
      maxWidth: 440,
      actions: [
        MacosGlassPillButton(
          label: 'Cancel',
          onPressed: () => Navigator.of(ctx).pop(false),
        ),
        MacosGlassPillButton(
          label: 'Continue',
          primary: true,
          onPressed: () => Navigator.of(ctx).pop(true),
        ),
      ],
      child: const Text(
        'Your master password will then work only together with a secret '
        'key kept on this device, never in the vault file or a backup. '
        'Someone who copies the vault file cannot open it by guessing the '
        'password.\n\n'
        'If this device loses that key (for example after reinstalling the '
        'system), the master password alone will not open this vault. '
        'Touch ID or fingerprint unlock still will, if set up, and sync or '
        'your recovery export brings your data back. Other devices are not '
        'affected.',
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: deviceKeyTitle,
      child: AppSwitch(
        value: _on,
        activeTrackColor: widget.activeTrackColor,
        onChanged: _busy ? null : _set,
      ),
    );
  }
}

/// Asks for the master password and turns the key on or off with it,
/// showing a wrong password or a store failure in place.
class _DeviceKeyPasswordDialog extends StatefulWidget {
  const _DeviceKeyPasswordDialog({required this.enable});

  final bool enable;

  @override
  State<_DeviceKeyPasswordDialog> createState() =>
      _DeviceKeyPasswordDialogState();
}

class _DeviceKeyPasswordDialogState extends State<_DeviceKeyPasswordDialog> {
  final _passwordCtrl = TextEditingController();
  bool _obscure = true;
  bool _working = false;
  String? _error;

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final password = _passwordCtrl.text;
    if (password.isEmpty || _working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    final bytes = encodeMasterPassword(password);
    try {
      if (widget.enable) {
        await VaultService.instance.enableDeviceKey(bytes);
      } else {
        await VaultService.instance.disableDeviceKey(bytes);
      }
      if (mounted) Navigator.of(context).pop(true);
    } on VaultError catch (e) {
      _fail(e.userMessage);
    } on DeviceKeyStoreException {
      _fail('This device could not store the key. Nothing was changed.');
    } catch (_) {
      _fail('Something went wrong. Nothing was changed.');
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _working = false;
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MacosGlassDialog(
      title: widget.enable
          ? 'Turn On Device Secret Key'
          : 'Turn Off Device Secret Key',
      subtitle: 'Enter your master password to continue.',
      icon: CupertinoIcons.lock_fill,
      maxWidth: 400,
      actions: [
        MacosGlassPillButton(
          label: 'Cancel',
          onPressed: _working ? null : () => Navigator.of(context).pop(false),
        ),
        MacosGlassPillButton(
          label: _working
              ? 'Working…'
              : (widget.enable ? 'Turn On' : 'Turn Off'),
          primary: true,
          onPressed: _working ? null : _submit,
        ),
      ],
      child: TextField(
        controller: _passwordCtrl,
        obscureText: _obscure,
        autofocus: true,
        enabled: !_working,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: 'Master password',
          errorText: _error,
          errorMaxLines: 3,
          prefixIcon: const Icon(CupertinoIcons.lock, size: 18),
          suffixIcon: _working
              ? const Padding(
                  padding: EdgeInsets.all(14),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: RoundedSpinner(strokeWidth: 2),
                  ),
                )
              : IconButton(
                  tooltip: _obscure ? 'Show password' : 'Hide password',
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
