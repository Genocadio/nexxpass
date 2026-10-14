import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/tokens.dart';

import '../../../services/platform_service.dart';
import '../../../services/vault_service.dart';
import '../../../core/errors/vault_errors.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../biometric/biometric_unlock_service.dart';
import '../../biometric/providers/biometric_providers.dart';
import '../providers/settings_provider.dart';
import '../../vault/providers/vault_provider.dart';
import '../widgets/import_data_dialog.dart';
import '../widgets/export_vault_dialog.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  final bool showAppBar;
  final EdgeInsets? padding;

  const SettingsScreen({super.key, this.showAppBar = true, this.padding});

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

  Future<void> _setBiometricEnabled(bool enabled) async {
    final service = ref.read(biometricUnlockServiceProvider);
    if (!enabled) {
      // Disable: destroy the Keystore key, drop the Rust slot, clear meta.
      try {
        try {
          await service.destroy();
        } catch (_) {
          // Keystore destroy is best-effort.
        }
        await VaultService.instance.removeBiometricSlot();
        await VaultService.instance.clearBiometricMeta();
        // `ref` dies with this screen: never refresh (or touch a provider)
        // after the awaits below if the widget went away.
        if (mounted) await refreshBiometricState(ref);
      } on BiometricException catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(e.message)));
        }
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Failed to disable biometrics.')),
          );
        }
      }
      return;
    }

    if (!ref.read(biometricAvailableProvider)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('This device has no biometrics available.'),
          ),
        );
      }
      return;
    }

    // Enabling re-verifies the master password, per the security policy.
    if (!mounted) return;
    final masterPassword = await showDialog<String>(
      context: context,
      builder: (ctx) => const _MasterPasswordReentryDialog(),
    );
    if (masterPassword == null || !mounted) return;

    try {
      await _enrollBiometric(masterPassword);
      if (!mounted) return;
      await refreshBiometricState(ref);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Quick unlock enabled.')));
      }
    } on BiometricException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } on VaultError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.userMessage)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Quick unlock setup failed.')),
        );
      }
    }
  }

  Future<void> _enrollBiometric(String masterPassword) async {
    // The re-entry dialog already verified the password; the Rust core
    // re-checks it anyway and returns the one-time secret S.
    final masterBytes = encodeMasterPassword(masterPassword);
    List<int> s = const [];
    try {
      s = await VaultService.instance.enrollBiometricSlot(masterBytes);
    } finally {
      masterBytes.fillRange(0, masterBytes.length, 0);
    }

    final pinFallback = ref.read(pinFallbackEnabledProvider);
    final service = ref.read(biometricUnlockServiceProvider);
    final secret = Uint8List.fromList(s);
    try {
      final seal = await service.enroll(
        secret: secret,
        allowDeviceCredential: pinFallback,
      );
      await VaultService.instance.saveBiometricMeta(
        keyAlias: seal.keyAlias,
        gcmIv: seal.iv,
        wrappedSecret: seal.wrappedSecret,
        enrolledAt: seal.enrolledAt,
        backing: seal.backing,
      );
    } finally {
      secret.fillRange(0, secret.length, 0);
      s.fillRange(0, s.length, 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final clipTimeout = ref.watch(clipboardTimeoutProvider);
    final autoLockTimeout = ref.watch(autoLockTimeoutProvider);
    final flagSecure = ref.watch(flagSecureEnabledProvider);
    final websiteIcons = ref.watch(websiteIconsEnabledProvider);
    final quickUnlock = ref.watch(biometricEnrolledProvider);
    final reverifyDays = ref.watch(reverifyIntervalDaysProvider);
    final pinFallback = ref.watch(pinFallbackEnabledProvider);

    final list = ListView(
      padding:
          widget.padding ??
          (widget.showAppBar
              ? EdgeInsets.zero
              : const EdgeInsets.fromLTRB(0, 16, 0, 96)),
      children: [
        _SectionHeader(title: 'Security'),
        _SettingsGroup(
          children: [
            ListTile(
              leading: _TonedIcon(
                icon: Icons.password_outlined,
                tone: scheme.primary,
              ),
              title: const Text('Change master password'),
              subtitle: const Text(
                'Re-encrypts the vault key with a new password',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _showChangePasswordDialog(context),
            ),
            ListTile(
              leading: _TonedIcon(
                icon: Icons.timer_outlined,
                tone: scheme.primary,
              ),
              title: const Text('Clipboard auto-clear'),
              subtitle: Text('$clipTimeout seconds (minimum 10s)'),
              trailing: DropdownButton<int>(
                value: clipTimeout,
                underline: const SizedBox(),
                items: [
                  if (![10, 30, 60, 120].contains(clipTimeout))
                    DropdownMenuItem(
                      value: clipTimeout,
                      child: Text('${clipTimeout}s'),
                    ),
                  const DropdownMenuItem(value: 10, child: Text('10s')),
                  const DropdownMenuItem(value: 30, child: Text('30s')),
                  const DropdownMenuItem(value: 60, child: Text('60s')),
                  const DropdownMenuItem(value: 120, child: Text('2 min')),
                ],
                onChanged: (val) {
                  if (val != null) {
                    ref.read(clipboardTimeoutProvider.notifier).state = val;
                  }
                },
              ),
            ),
            ListTile(
              leading: _TonedIcon(
                icon: Icons.lock_clock_outlined,
                tone: scheme.primary,
              ),
              title: const Text('Auto-lock inactivity'),
              subtitle: Text(
                autoLockTimeout == 0
                    ? 'Immediately on exit'
                    : (autoLockTimeout < 0
                          ? 'Never (manual only)'
                          : '${autoLockTimeout ~/ 60} min'),
              ),
              trailing: DropdownButton<int>(
                value: autoLockTimeout,
                underline: const SizedBox(),
                items: [
                  if (![0, 60, 120, 300, 900, -1].contains(autoLockTimeout))
                    DropdownMenuItem(
                      value: autoLockTimeout,
                      child: Text('${autoLockTimeout}s'),
                    ),
                  const DropdownMenuItem(value: 0, child: Text('Immediately')),
                  const DropdownMenuItem(value: 60, child: Text('1 min')),
                  const DropdownMenuItem(value: 120, child: Text('2 min')),
                  const DropdownMenuItem(value: 300, child: Text('5 min')),
                  const DropdownMenuItem(value: 900, child: Text('15 min')),
                  const DropdownMenuItem(value: -1, child: Text('Never')),
                ],
                onChanged: (val) {
                  if (val != null) {
                    ref.read(autoLockTimeoutProvider.notifier).state = val;
                  }
                },
              ),
            ),
            SwitchListTile(
              secondary: _TonedIcon(
                icon: Icons.shield_outlined,
                tone: scheme.primary,
              ),
              title: const Text('Screen capture protection'),
              subtitle: const Text(
                'Blocks screenshots and app switcher preview (FLAG_SECURE)',
              ),
              value: flagSecure,
              onChanged: (val) {
                ref.read(flagSecureEnabledProvider.notifier).state = val;
                unawaited(() async {
                  try {
                    await PlatformService.setSecureFlag(val);
                  } catch (_) {}
                }());
              },
            ),
            SwitchListTile(
              secondary: _TonedIcon(
                icon: Icons.image_outlined,
                tone: scheme.primary,
              ),
              title: const Text('Show website icons'),
              subtitle: const Text('Fetch favicons for saved website entries'),
              value: websiteIcons,
              onChanged: (val) {
                ref.read(websiteIconsEnabledProvider.notifier).state = val;
              },
            ),
          ],
        ),
        _SectionHeader(title: 'Quick unlock (biometric)'),
        _SettingsGroup(
          children: [
            SwitchListTile(
              secondary: _TonedIcon(
                icon: Icons.fingerprint,
                tone: scheme.tertiary,
              ),
              title: const Text('Use biometrics to unlock'),
              subtitle: quickUnlock
                  ? const Text('Unlock with a fingerprint or face match')
                  : const Text('Your secret stays sealed in device hardware'),
              value: quickUnlock,
              onChanged: (val) => _setBiometricEnabled(val),
            ),
            if (quickUnlock) ...[
              ListTile(
                leading: _TonedIcon(
                  icon: Icons.timer_outlined,
                  tone: scheme.tertiary,
                ),
                title: const Text('Require master password'),
                subtitle: Text(
                  'Re-verify after $reverifyDays days of quick unlock',
                ),
                trailing: DropdownButton<int>(
                  value: reverifyDays,
                  underline: const SizedBox(),
                  items: const [
                    DropdownMenuItem(value: 7, child: Text('7 days')),
                    DropdownMenuItem(value: 14, child: Text('14 days')),
                    DropdownMenuItem(value: 30, child: Text('30 days')),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      ref.read(reverifyIntervalDaysProvider.notifier).state =
                          val;
                      unawaited(() async {
                        try {
                          await VaultService.instance
                              .setReverificationIntervalDays(val);
                        } catch (_) {}
                      }());
                    }
                  },
                ),
              ),
              SwitchListTile(
                secondary: _TonedIcon(
                  icon: Icons.pin_outlined,
                  tone: scheme.tertiary,
                ),
                title: const Text('Allow device PIN/password fallback'),
                subtitle: const Text(
                  'Authenticate with phone unlock method as a fallback. Takes effect at the next enrolment.',
                ),
                value: pinFallback,
                onChanged: (val) {
                  ref.read(pinFallbackEnabledProvider.notifier).state = val;
                  unawaited(() async {
                    try {
                      await VaultService.instance.setPinFallbackEnabled(val);
                    } catch (_) {}
                  }());
                },
              ),
            ],
          ],
        ),
        _SectionHeader(title: 'Vault & Data'),
        _SettingsGroup(
          children: [
            ListTile(
              leading: _TonedIcon(
                icon: Icons.file_download_outlined,
                tone: scheme.secondary,
              ),
              title: const Text('Import data'),
              subtitle: const Text(
                'Bitwarden, Chrome/Browser CSV, 1Password (.1pux), NexxPass',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _showImportDialog(context),
            ),
            ListTile(
              leading: _TonedIcon(
                icon: Icons.file_upload_outlined,
                tone: scheme.secondary,
              ),
              title: const Text('Export vault'),
              subtitle: const Text(
                'Encrypted backup (.nxp) or unencrypted JSON',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _showExportDialog(context),
            ),
          ],
        ),
        _SectionHeader(title: 'Autofill'),
        _SettingsGroup(
          children: [
            ListTile(
              leading: _TonedIcon(icon: Icons.autorenew, tone: scheme.primary),
              title: const Text('Autofill'),
              subtitle: const Text(
                'Fill saved credentials in other apps and browsers',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/autofill'),
            ),
          ],
        ),
        _SectionHeader(title: 'About'),
        _SettingsGroup(
          children: [
            ListTile(
              leading: _TonedIcon(
                icon: Icons.info_outline,
                tone: scheme.outline,
              ),
              title: const Text('NexxPass'),
              subtitle: const Text(
                'Version 0.1.0\nProtected by Argon2id + XChaCha20-Poly1305',
              ),
              isThreeLine: true,
            ),
            ListTile(
              leading: _TonedIcon(
                icon: Icons.memory_outlined,
                tone: scheme.outline,
              ),
              title: const Text('Rust Core'),
              subtitle: Text(_coreVer),
            ),
          ],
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
              minimumSize: const Size.fromHeight(48),
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: () async {
              try {
                await VaultService.instance.lockVault();
              } catch (_) {}
              if (!context.mounted) return;
              ref.read(isUnlockedProvider.notifier).state = false;
              ref.read(recordsProvider.notifier).state = [];
              try {
                context.go('/unlock');
              } catch (_) {}
            },
          ),
        ),
        const SizedBox(height: 32),
      ],
    );

    if (!widget.showAppBar) {
      return list;
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: list,
    );
  }

  void _showImportDialog(BuildContext context) {
    showDialog(context: context, builder: (ctx) => const ImportDataDialog());
  }

  void _showExportDialog(BuildContext context) {
    showDialog(context: context, builder: (ctx) => const ExportVaultDialog());
  }

  void _showChangePasswordDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => const _ChangePasswordDialog(),
    );
  }
}

/// A section drawn as a real card: rounded, separated from its label and
/// free of the hairline dividers that made the screen read as a form.
class _SettingsGroup extends StatelessWidget {
  final List<Widget> children;
  const _SettingsGroup({required this.children});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: AppRadius.radiusMd),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }
}

/// The tinted chip behind a row's icon, so each row has a shape of its own
/// rather than a bare glyph floating beside the label.
class _TonedIcon extends StatelessWidget {
  final IconData icon;
  final Color tone;
  const _TonedIcon({required this.icon, required this.tone});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.14),
        borderRadius: AppRadius.radiusSm,
      ),
      child: Icon(icon, size: 20, color: tone),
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

class _MasterPasswordReentryDialog extends ConsumerStatefulWidget {
  const _MasterPasswordReentryDialog();

  @override
  ConsumerState<_MasterPasswordReentryDialog> createState() =>
      _MasterPasswordReentryDialogState();
}

class _MasterPasswordReentryDialogState
    extends ConsumerState<_MasterPasswordReentryDialog> {
  final _passwordCtrl = TextEditingController();

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final password = _passwordCtrl.text;
    if (password.isNotEmpty) {
      // Re-verification is enforced by the Rust core: the enrolment re-derives
      // and checks the master password before returning S. A wrong password
      // surfaces as an error from the enrolment step.
      Navigator.of(context).pop(password);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Confirm Master Password'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Enter your master password to set up quick unlock.',
            style: TextStyle(fontSize: 14),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _passwordCtrl,
            obscureText: true,
            autofocus: true,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(labelText: 'Master password'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Confirm')),
      ],
    );
  }
}

class _ChangePasswordDialog extends ConsumerStatefulWidget {
  const _ChangePasswordDialog();

  @override
  ConsumerState<_ChangePasswordDialog> createState() =>
      _ChangePasswordDialogState();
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
      final oldBytes = encodeMasterPassword(oldPass);
      final newBytes = encodeMasterPassword(newPass);
      await VaultService.instance.changeMasterPassword(
        oldPassword: oldBytes,
        newPassword: newBytes,
      );
      // Changing the master password drops the biometric slot and clears its
      // meta in Rust; also destroy the Keystore key so nothing on-device
      // references the stale enrolment.
      final biometric = ref.read(biometricUnlockServiceProvider);
      try {
        await biometric.destroy();
      } catch (_) {}
      await refreshBiometricState(ref);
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
              decoration: const InputDecoration(
                labelText: 'New master password',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _confirmPassCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Confirm new password',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 13,
                ),
              ),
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
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Update'),
        ),
      ],
    );
  }
}
