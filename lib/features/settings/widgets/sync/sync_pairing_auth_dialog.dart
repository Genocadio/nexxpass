part of '../../screens/sync_settings_screen.dart';

// Sync settings: master-password confirmation before pairing.

class _PairingMasterPasswordDialog extends StatefulWidget {
  const _PairingMasterPasswordDialog();

  @override
  State<_PairingMasterPasswordDialog> createState() =>
      _PairingMasterPasswordDialogState();
}

class _PairingMasterPasswordDialogState
    extends State<_PairingMasterPasswordDialog> {
  final _controller = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      actionsAlignment: MainAxisAlignment.end,
      clipBehavior: Clip.antiAlias,
      title: const Row(
        children: [
          Icon(Icons.shield_outlined, size: 24),
          SizedBox(width: 10),
          Text('Verify Master Password', style: TextStyle(fontSize: 18)),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Enter your master password to authorize this sensitive sync operation:',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _controller,
            obscureText: _obscure,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Master Password',
              prefixIcon: const Icon(Icons.key_rounded, size: 20),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 20,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
            ),
            onSubmitted: (_) {
              final pwd = _controller.text;
              if (pwd.isNotEmpty) Navigator.of(context).pop(pwd);
            },
          ),
        ],
      ),
      actions: [
        TextButton.icon(
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: () => Navigator.of(context).pop(),
          label: const Text('Cancel', maxLines: 1, softWrap: false),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.verified_user_outlined, size: 18),
          onPressed: () {
            final pwd = _controller.text;
            if (pwd.isNotEmpty) Navigator.of(context).pop(pwd);
          },
          label: const Text('Verify', maxLines: 1, softWrap: false),
        ),
      ],
    );
  }
}

class _PairingAuthDialog extends _PairingMasterPasswordDialog {
  const _PairingAuthDialog();
}
