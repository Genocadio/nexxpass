import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/tokens.dart';
import '../../../core/constants/settings_store.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/platform_service.dart';
import '../../../services/sync/sync_engine.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../../biometric/biometric_unlock_service.dart';
import '../../biometric/providers/biometric_providers.dart';
import '../providers/settings_provider.dart';
import '../widgets/settings_frosted_widgets.dart';

class SecuritySettingsScreen extends ConsumerStatefulWidget {
  final bool showAppBar;
  const SecuritySettingsScreen({super.key, this.showAppBar = true});

  @override
  ConsumerState<SecuritySettingsScreen> createState() =>
      _SecuritySettingsScreenState();
}

class _SecuritySettingsScreenState
    extends ConsumerState<SecuritySettingsScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(_loadUnlockPolicy());
  }

  Future<void> _loadUnlockPolicy() async {
    try {
      final policy = await VaultService.instance.unlockPolicy();
      if (!mounted) return;
      ref.read(unlockFreeAttemptsProvider.notifier).state = policy.freeAttempts;
      ref.read(unlockMaxDelaySecsProvider.notifier).state =
          policy.maxDelaySecs;
    } catch (_) {
      // Locked, or no vault: leave defaults.
    }
  }

  Future<void> _updateUnlockPolicy({
    int? freeAttempts,
    int? maxDelaySecs,
  }) async {
    try {
      final current = await VaultService.instance.unlockPolicy();
      await VaultService.instance.setUnlockPolicy(
        rust.UnlockPolicyConfig(
          freeAttempts: freeAttempts ?? current.freeAttempts,
          baseDelaySecs: current.baseDelaySecs,
          maxDelaySecs: maxDelaySecs ?? current.maxDelaySecs,
        ),
      );
      await _loadUnlockPolicy();
    } on UnlockThrottledError catch (e) {
      if (mounted) _showSnack(e.userMessage);
    } on VaultError catch (e) {
      if (mounted) _showSnack(e.userMessage);
    } catch (_) {
      if (mounted) {
        _showSnack('Could not save the lockout setting.');
      }
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  static String _formatLockout(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final minutes = seconds ~/ 60;
    if (minutes < 60) return '$minutes min';
    final hours = minutes ~/ 60;
    return hours == 1 ? '1 hour' : '$hours hours';
  }

  Future<void> _setBiometricEnabled(bool enabled) async {
    final service = ref.read(biometricUnlockServiceProvider);
    if (!enabled) {
      try {
        try {
          await service.destroy();
        } catch (_) {}
        await VaultService.instance.removeBiometricSlot();
        await VaultService.instance.clearBiometricMeta();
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
    final autoLockTimeout = ref.watch(autoLockTimeoutProvider);
    final flagSecure = ref.watch(flagSecureEnabledProvider);
    final quickUnlock = ref.watch(biometricEnrolledProvider);
    final reverifyDays = ref.watch(reverifyIntervalDaysProvider);
    final pinFallback = ref.watch(pinFallbackEnabledProvider);
    final unlockFreeAttempts = ref.watch(unlockFreeAttemptsProvider);
    final unlockMaxDelaySecs = ref.watch(unlockMaxDelaySecsProvider);
    final clipTimeout = ref.watch(clipboardTimeoutProvider);
    final websiteIcons = ref.watch(websiteIconsEnabledProvider);

    final body = ListView(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 48),
      children: [
          const SettingsSectionHeader(title: 'MASTER PASSWORD'),
          FrostedSettingsCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const SettingsIconBadge(
                icon: Icons.password_outlined,
              ),
              title: const Text(
                'Change master password',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'Re-encrypts the vault key with a new password',
              ),
              trailing: const Icon(Icons.chevron_right, size: 20),
              onTap: () => _showChangePasswordDialog(context),
            ),
          ),
          const SettingsSectionHeader(title: 'LOCKOUT POLICY'),
          FrostedSettingsCard(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.shield_outlined,
                  ),
                  title: const Text(
                    'Tries before a lockout',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Failed unlock attempts before a wait is imposed',
                  ),
                  trailing: DropdownButton<int>(
                    value: unlockFreeAttempts,
                    underline: const SizedBox(),
                    items: [
                      if (![1, 3, 5, 10].contains(unlockFreeAttempts))
                        DropdownMenuItem(
                          value: unlockFreeAttempts,
                          child: Text('$unlockFreeAttempts'),
                        ),
                      const DropdownMenuItem(value: 1, child: Text('1')),
                      const DropdownMenuItem(value: 3, child: Text('3')),
                      const DropdownMenuItem(value: 5, child: Text('5')),
                      const DropdownMenuItem(value: 10, child: Text('10')),
                    ],
                    onChanged: (val) {
                      if (val == null) return;
                      ref.read(unlockFreeAttemptsProvider.notifier).state = val;
                      unawaited(_updateUnlockPolicy(freeAttempts: val));
                    },
                  ),
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.hourglass_bottom_outlined,
                  ),
                  title: const Text(
                    'Longest lockout wait',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'Each further failure doubles the wait, up to '
                    '${_formatLockout(unlockMaxDelaySecs)}',
                  ),
                  trailing: DropdownButton<int>(
                    value: unlockMaxDelaySecs,
                    underline: const SizedBox(),
                    items: [
                      if (![60, 300, 900, 3600].contains(unlockMaxDelaySecs))
                        DropdownMenuItem(
                          value: unlockMaxDelaySecs,
                          child: Text(_formatLockout(unlockMaxDelaySecs)),
                        ),
                      const DropdownMenuItem(value: 60, child: Text('1 min')),
                      const DropdownMenuItem(value: 300, child: Text('5 min')),
                      const DropdownMenuItem(value: 900, child: Text('15 min')),
                      const DropdownMenuItem(value: 3600, child: Text('1 hour')),
                    ],
                    onChanged: (val) {
                      if (val == null) return;
                      ref.read(unlockMaxDelaySecsProvider.notifier).state = val;
                      unawaited(_updateUnlockPolicy(maxDelaySecs: val));
                    },
                  ),
                ),
              ],
            ),
          ),
          const SettingsSectionHeader(title: 'AUTO-LOCK & PRIVACY'),
          FrostedSettingsCard(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.lock_clock_outlined,
                  ),
                  title: const Text(
                    'Auto-lock inactivity',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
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
                      const DropdownMenuItem(
                          value: 0, child: Text('Immediately')),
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
                const Divider(height: 1, indent: 52),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBadge(
                    icon: Icons.security_outlined,
                  ),
                  title: const Text(
                    'Screen capture protection',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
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
              ],
            ),
          ),
          const SettingsSectionHeader(title: 'QUICK UNLOCK (BIOMETRIC)'),
          FrostedSettingsCard(
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBadge(
                    icon: Icons.fingerprint,
                  ),
                  title: const Text(
                    'Use biometrics to unlock',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: quickUnlock
                      ? const Text('Unlock with a fingerprint or face match')
                      : const Text('Your secret stays sealed in device hardware'),
                  value: quickUnlock,
                  onChanged: (val) => _setBiometricEnabled(val),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOutCubic,
                  child: quickUnlock
                      ? Column(
                          children: [
                            const Divider(height: 1, indent: 52),
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const SettingsIconBadge(
                                icon: Icons.timer_outlined,
                              ),
                              title: const Text(
                                'Require master password',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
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
                                    ref
                                        .read(reverifyIntervalDaysProvider.notifier)
                                        .state = val;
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
                            const Divider(height: 1, indent: 52),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              secondary: const SettingsIconBadge(
                                icon: Icons.pin_outlined,
                              ),
                              title: const Text(
                                'Allow device PIN/password fallback',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: const Text(
                                'Authenticate with phone unlock method as a fallback. Takes effect at the next enrolment.',
                              ),
                              value: pinFallback,
                              onChanged: (val) {
                                ref
                                    .read(pinFallbackEnabledProvider.notifier)
                                    .state = val;
                                unawaited(() async {
                                  try {
                                    await VaultService.instance
                                        .setPinFallbackEnabled(val);
                                  } catch (_) {}
                                }());
                              },
                            ),
                          ],
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
          const SettingsSectionHeader(title: 'CLIPBOARD & DATA PRIVACY'),
          FrostedSettingsCard(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.timer_outlined,
                  ),
                  title: const Text(
                    'Clipboard auto-clear',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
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
                const Divider(height: 1, indent: 52),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBadge(
                    icon: Icons.image_outlined,
                  ),
                  title: const Text(
                    'Show website icons',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Downloads icons from Google’s favicon service (privacy opt-in)',
                  ),
                  value: websiteIcons,
                  onChanged: (val) {
                    ref.read(websiteIconsEnabledProvider.notifier).state = val;
                  },
                ),
              ],
            ),
          ),
        ],
      );

    if (!widget.showAppBar) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: body,
      );
    }

    return Scaffold(
      appBar: buildFrostedAppBar(
        context: context,
        title: 'Security',
      ),
      body: body,
    );
  }

  void _showChangePasswordDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => const _ChangePasswordDialog(),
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
      Navigator.of(context).pop(password);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : AppColors.mainBlack;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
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
            'Confirm Master Password',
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Enter your master password to set up quick unlock.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: primaryBlack.withValues(alpha: 0.7),
              ),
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
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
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
          onPressed: _submit,
          child: const Text('Confirm'),
        ),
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
      final biometric = ref.read(biometricUnlockServiceProvider);
      try {
        await biometric.destroy();
      } catch (_) {}
      await refreshBiometricState(ref);

      if (SettingsStore.syncEnabled) {
        unawaited(SyncEngine.instance.triggerSync(silent: true));
      }

      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Master password updated successfully.')),
      );
    } on VaultError catch (e) {
      setState(() => _error = e.userMessage);
    } catch (_) {
      setState(() => _error = 'Failed to update master password.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : AppColors.mainBlack;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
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
              Icons.password_outlined,
              color: primaryBlack,
              size: 22,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Change Master Password',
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
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 13,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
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
          onPressed: _loading ? null : _submit,
          child: _loading
              ? const FilledButtonSpinner(size: 18)
              : const Text('Update'),
        ),
      ],
    );
  }
}
