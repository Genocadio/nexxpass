import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../services/platform_service.dart';
import '../../../services/vault_service.dart';
import '../../../core/errors/vault_errors.dart';
import '../../authentication/providers/auth_provider.dart';
import '../providers/settings_provider.dart';
import '../../vault/providers/vault_provider.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  String _coreVer = 'Loading…';

  @override
  void initState() {
    super.initState();
    _loadCoreVersion();
  }

  Future<void> _loadCoreVersion() async {
    try {
      final ver = await VaultService.instance.coreVersion();
      if (mounted) setState(() => _coreVer = ver);
    } catch (_) {
      if (mounted) setState(() => _coreVer = 'NexxPass Rust Core');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final clipTimeout = ref.watch(clipboardTimeoutProvider);
    final autoLockTimeout = ref.watch(autoLockTimeoutProvider);
    final flagSecure = ref.watch(flagSecureEnabledProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          _SectionHeader(title: 'Security'),
          ListTile(
            leading: const Icon(Icons.password_outlined),
            title: const Text('Change master password'),
            subtitle: const Text('Re-encrypts the vault key with a new password'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _showChangePasswordDialog(context),
          ),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: const Text('Clipboard auto-clear'),
            subtitle: Text('$clipTimeout seconds (minimum 10s)'),
            trailing: DropdownButton<int>(
              value: clipTimeout,
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: 10, child: Text('10s')),
                DropdownMenuItem(value: 30, child: Text('30s')),
                DropdownMenuItem(value: 60, child: Text('60s')),
                DropdownMenuItem(value: 120, child: Text('2 min')),
              ],
              onChanged: (val) {
                if (val != null) {
                  ref.read(clipboardTimeoutProvider.notifier).state = val;
                }
              },
            ),
          ),
          ListTile(
            leading: const Icon(Icons.lock_clock_outlined),
            title: const Text('Auto-lock inactivity'),
            subtitle: Text('${autoLockTimeout ~/ 60} min'),
            trailing: DropdownButton<int>(
              value: autoLockTimeout,
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: 60, child: Text('1 min')),
                DropdownMenuItem(value: 120, child: Text('2 min')),
                DropdownMenuItem(value: 300, child: Text('5 min')),
                DropdownMenuItem(value: 600, child: Text('10 min')),
              ],
              onChanged: (val) {
                if (val != null) {
                  ref.read(autoLockTimeoutProvider.notifier).state = val;
                }
              },
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.shield_outlined),
            title: const Text('Screen capture protection'),
            subtitle: const Text('Blocks screenshots and app switcher preview (FLAG_SECURE)'),
            value: flagSecure,
            onChanged: (val) {
              ref.read(flagSecureEnabledProvider.notifier).state = val;
              unawaited(PlatformService.setSecureFlag(val));
            },
          ),
          const Divider(),
          _SectionHeader(title: 'Tools'),
          ListTile(
            leading: const Icon(Icons.auto_fix_high_outlined),
            title: const Text('Password generator'),
            subtitle: const Text('Generate strong random passwords'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/password-generator'),
          ),
          const Divider(),
          _SectionHeader(title: 'About'),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('NexxPass'),
            subtitle: const Text('Version 0.1.0\nProtected by Argon2id + XChaCha20-Poly1305'),
            isThreeLine: true,
          ),
          ListTile(
            leading: const Icon(Icons.memory_outlined),
            title: const Text('Rust Core'),
            subtitle: Text(_coreVer),
          ),
          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OutlinedButton.icon(
              icon: const Icon(Icons.lock_outline),
              label: const Text('Lock Vault Now'),
              style: OutlinedButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
                side: BorderSide(color: theme.colorScheme.error),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: () async {
                await VaultService.instance.lockVault();
                if (!context.mounted) return;
                ref.read(isUnlockedProvider.notifier).state = false;
                ref.read(recordsProvider.notifier).state = [];
                context.go('/unlock');
              },
            ),
          ),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  void _showChangePasswordDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => const _ChangePasswordDialog(),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.bold,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

class _ChangePasswordDialog extends ConsumerStatefulWidget {
  const _ChangePasswordDialog();

  @override
  ConsumerState<_ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends ConsumerState<_ChangePasswordDialog> {
  final _oldPassCtrl = TextEditingController();
  final _newPassCtrl = TextEditingController();
  final _confirmPassCtrl = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _oldPassCtrl.dispose();
    _newPassCtrl.dispose();
    _confirmPassCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final oldPass = _oldPassCtrl.text;
    final newPass = _newPassCtrl.text;
    final confirmPass = _confirmPassCtrl.text;

    if (oldPass.isEmpty || newPass.isEmpty || confirmPass.isEmpty) {
      setState(() => _error = 'Please fill all fields.');
      return;
    }
    if (newPass != confirmPass) {
      setState(() => _error = 'New passwords do not match.');
      return;
    }
    if (newPass.length < 8) {
      setState(() => _error = 'New password must be at least 8 characters.');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final oldBytes = Uint8List.fromList(oldPass.codeUnits);
      final newBytes = Uint8List.fromList(newPass.codeUnits);
      await VaultService.instance.changeMasterPassword(
        oldPassword: oldBytes,
        newPassword: newBytes,
      );
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Master password updated successfully.')),
      );
    } on VaultError catch (e) {
      setState(() => _error = e.userMessage);
    } catch (e) {
      setState(() => _error = 'Failed to update master password.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Change Master Password'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _oldPassCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Current password'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _newPassCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'New master password'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _confirmPassCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Confirm new password'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 13)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _loading ? null : _submit,
          child: _loading
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Update'),
        ),
      ],
    );
  }
}
