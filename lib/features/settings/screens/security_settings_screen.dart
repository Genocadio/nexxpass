import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/settings_store.dart';
import '../../../core/errors/vault_errors.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/platform_service.dart';
import '../../../services/sync/sync_engine.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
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

  Widget _buildMacosUiRefSecurity(
    BuildContext context, {
    required int autoLockTimeout,
    required bool lockOnScreenLock,
    required bool lockOnWindowClose,
    required bool localOnlyClipboard,
    required bool quickUnlock,
    required int reverifyDays,
    required int clipTimeout,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);

    const reverifyCycle = [1, 7, 14, 30, 0];

    return Material(
      color: Colors.transparent,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
        children: [
          Text(
            'Security',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 16),
          MacosSettingsCard(
            children: [
              MacosSettingsRow(
                title: 'Unlock with Touch ID',
                subtitle:
                    'Use your fingerprint instead of typing the master password',
                trailing: CupertinoSwitch(
                  value: quickUnlock,
                  activeTrackColor: accent,
                  onChanged: _setBiometricEnabled,
                ),
              ),
              MacosSettingsRow(
                title: 'Require master password',
                subtitle: 'After a restart or this many days',
                trailing: MacosSettingsTag(
                  label: reverifyDays <= 0
                      ? 'On restart'
                      : 'Every $reverifyDays ${reverifyDays == 1 ? 'day' : 'days'}',
                  onTap: () {
                    final idx = reverifyCycle.indexOf(reverifyDays);
                    final next =
                        reverifyCycle[(idx + 1) % reverifyCycle.length];
                    ref.read(reverifyIntervalDaysProvider.notifier).state =
                        next;
                  },
                ),
              ),
              MacosSettingsRow(
                title: 'Master password',
                subtitle: 'Change the password that encrypts your vault',
                isLast: true,
                trailing: MacosGlassPillButton(
                  label: 'Change',
                  onPressed: () {
                    showDialog<void>(
                      context: context,
                      builder: (_) => const _ChangePasswordDialog(),
                    );
                  },
                ),
              ),
            ],
          ),
          const MacosSectionLabel('Auto-lock'),
          MacosSettingsCard(
            children: [
              MacosSettingsRow(
                title: 'Lock after inactivity',
                subtitle: 'Applies to the app and browser extensions',
                trailing: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    MacosChoiceChip(
                      label: '1 min',
                      selected: autoLockTimeout == 1,
                      onTap: () =>
                          ref.read(autoLockTimeoutProvider.notifier).state = 1,
                    ),
                    MacosChoiceChip(
                      label: '5 min',
                      selected: autoLockTimeout == 5,
                      onTap: () =>
                          ref.read(autoLockTimeoutProvider.notifier).state = 5,
                    ),
                    MacosChoiceChip(
                      label: '15 min',
                      selected: autoLockTimeout == 15,
                      onTap: () =>
                          ref.read(autoLockTimeoutProvider.notifier).state = 15,
                    ),
                    MacosChoiceChip(
                      label: '1 hr',
                      selected: autoLockTimeout == 60,
                      onTap: () =>
                          ref.read(autoLockTimeoutProvider.notifier).state = 60,
                    ),
                    MacosChoiceChip(
                      label: 'On lock',
                      selected: autoLockTimeout == -1,
                      onTap: () =>
                          ref.read(autoLockTimeoutProvider.notifier).state = -1,
                    ),
                  ],
                ),
              ),
              MacosSettingsRow(
                title: 'Lock when Mac sleeps or locks',
                subtitle: 'Includes closing the lid and screen saver',
                trailing: CupertinoSwitch(
                  value: lockOnScreenLock,
                  activeTrackColor: accent,
                  onChanged: (v) =>
                      ref.read(lockOnScreenLockProvider.notifier).state = v,
                ),
              ),
              MacosSettingsRow(
                title: 'Lock when window closes',
                isLast: true,
                trailing: CupertinoSwitch(
                  value: lockOnWindowClose,
                  activeTrackColor: accent,
                  onChanged: (v) =>
                      ref.read(lockOnWindowCloseProvider.notifier).state = v,
                ),
              ),
            ],
          ),
          const MacosSectionLabel('Clipboard'),
          MacosSettingsCard(
            children: [
              MacosSettingsRow(
                title: 'Clear clipboard after',
                subtitle: 'Copied passwords are removed automatically',
                trailing: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    MacosChoiceChip(
                      label: '15 s',
                      selected: clipTimeout == 15,
                      onTap: () =>
                          ref.read(clipboardTimeoutProvider.notifier).state =
                              15,
                    ),
                    MacosChoiceChip(
                      label: '30 s',
                      selected: clipTimeout == 30,
                      onTap: () =>
                          ref.read(clipboardTimeoutProvider.notifier).state =
                              30,
                    ),
                    MacosChoiceChip(
                      label: '60 s',
                      selected: clipTimeout == 60,
                      onTap: () =>
                          ref.read(clipboardTimeoutProvider.notifier).state =
                              60,
                    ),
                  ],
                ),
              ),
              MacosSettingsRow(
                title: 'Local-only clipboard',
                subtitle: 'Keep copied secrets off Universal Clipboard',
                isLast: true,
                trailing: CupertinoSwitch(
                  value: localOnlyClipboard,
                  activeTrackColor: accent,
                  onChanged: (v) =>
                      ref.read(localOnlyClipboardProvider.notifier).state = v,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final autoLockTimeout = ref.watch(autoLockTimeoutProvider);
    final flagSecure = ref.watch(flagSecureEnabledProvider);
    final lockOnScreenLock = ref.watch(lockOnScreenLockProvider);
    final lockOnWindowClose = ref.watch(lockOnWindowCloseProvider);
    final localOnlyClipboard = ref.watch(localOnlyClipboardProvider);
    final quickUnlock = ref.watch(biometricEnrolledProvider);
    final reverifyDays = ref.watch(reverifyIntervalDaysProvider);
    final pinFallback = ref.watch(pinFallbackEnabledProvider);
    final unlockFreeAttempts = ref.watch(unlockFreeAttemptsProvider);
    final unlockMaxDelaySecs = ref.watch(unlockMaxDelaySecsProvider);
    final clipTimeout = ref.watch(clipboardTimeoutProvider);
    final websiteIcons = ref.watch(websiteIconsEnabledProvider);
    final allowInsecureCaptures = ref.watch(allowInsecureCapturesProvider);
    final captureBlacklist = ref.watch(captureBlacklistProvider);

    if (!widget.showAppBar && !kIsWeb && Platform.isMacOS) {
      return _buildMacosUiRefSecurity(
        context,
        autoLockTimeout: autoLockTimeout,
        lockOnScreenLock: lockOnScreenLock,
        lockOnWindowClose: lockOnWindowClose,
        localOnlyClipboard: localOnlyClipboard,
        quickUnlock: quickUnlock,
        reverifyDays: reverifyDays,
        clipTimeout: clipTimeout,
      );
    }
    final isMacOS = !kIsWeb && Platform.isMacOS;

    final body = ListView(
      padding: EdgeInsets.fromLTRB(
        0,
        widget.showAppBar ? floatingHeaderTopOffset(context) : 8,
        0,
        48,
      ),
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
                    borderRadius: BorderRadius.circular(14),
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
                    borderRadius: BorderRadius.circular(14),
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
                    icon: CupertinoIcons.lock,
                  ),
                  title: const Text(
                    'Auto-lock inactivity',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    autoLockTimeout == 0
                        ? (isMacOS
                            ? 'Immediately when hidden or backgrounded'
                            : 'Immediately on exit')
                        : autoLockTimeout == SettingsStore.autoLockOnDeviceLock
                            ? 'Stays unlocked until device locks'
                            : (autoLockTimeout < 0
                                ? 'Never (manual only)'
                                : '${autoLockTimeout ~/ 60} min'),
                  ),
                  trailing: DropdownButton<int>(
                    value: autoLockTimeout,
                    underline: const SizedBox(),
                    borderRadius: BorderRadius.circular(14),
                    items: [
                      if (![
                        0,
                        60,
                        120,
                        300,
                        900,
                        SettingsStore.autoLockOnDeviceLock,
                        -1,
                      ].contains(autoLockTimeout))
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
                      const DropdownMenuItem(
                        value: SettingsStore.autoLockOnDeviceLock,
                        child: Text('Until device locks'),
                      ),
                      const DropdownMenuItem(value: -1, child: Text('Never')),
                    ],
                    onChanged: (val) {
                      if (val != null) {
                        ref.read(autoLockTimeoutProvider.notifier).state = val;
                      }
                    },
                  ),
                ),
                if (isMacOS) ...[
                  const Divider(height: 1, indent: 52),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    secondary: const SettingsIconBadge(
                      icon: CupertinoIcons.moon_zzz,
                    ),
                    title: const Text(
                      'Lock when Mac sleeps or screen locks',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Automatically lock the vault when your Mac goes to sleep, the display sleeps, or the screen is locked',
                    ),
                    value: lockOnScreenLock,
                    onChanged: (val) {
                      ref.read(lockOnScreenLockProvider.notifier).state = val;
                    },
                  ),
                  const Divider(height: 1, indent: 52),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    secondary: const SettingsIconBadge(
                      icon: CupertinoIcons.macwindow,
                    ),
                    title: const Text(
                      'Lock when main window closes',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Immediately lock the vault when closing the main NexxPass window (⌘W)',
                    ),
                    value: lockOnWindowClose,
                    onChanged: (val) {
                      ref.read(lockOnWindowCloseProvider.notifier).state = val;
                    },
                  ),
                ] else ...[
                  const Divider(height: 1, indent: 52),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    secondary: const SettingsIconBadge(
                      icon: CupertinoIcons.shield,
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
              ],
            ),
          ),
          SettingsSectionHeader(
            title: isMacOS
                ? 'TOUCH ID & QUICK UNLOCK'
                : 'QUICK UNLOCK (BIOMETRIC)',
          ),
          FrostedSettingsCard(
            child: Column(
              children: [
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBadge(
                    icon: CupertinoIcons.viewfinder_circle,
                  ),
                  title: Text(
                    isMacOS
                        ? 'Unlock with Touch ID'
                        : 'Use biometrics to unlock',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: quickUnlock
                      ? Text(
                          isMacOS
                              ? 'Unlock the vault and Menu Bar popover with Touch ID or Apple Watch'
                              : 'Unlock with a fingerprint or face match',
                        )
                      : Text(
                          isMacOS
                              ? 'Your secret stays sealed in the macOS Secure Enclave & Keychain'
                              : 'Your secret stays sealed in device hardware',
                        ),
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
                                icon: CupertinoIcons.timer,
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
                                borderRadius: BorderRadius.circular(14),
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
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              secondary: const SettingsIconBadge(
                                icon: CupertinoIcons.number,
                              ),
                              title: Text(
                                isMacOS
                                    ? 'Allow macOS login password fallback'
                                    : 'Allow device PIN/password fallback',
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: Text(
                                isMacOS
                                    ? 'Allow unlocking with your Mac user account password when Touch ID is unavailable. Takes effect at the next enrollment.'
                                    : 'Authenticate with phone unlock method as a fallback. Takes effect at the next enrolment.',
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
                    icon: CupertinoIcons.timer,
                  ),
                  title: const Text(
                    'Clipboard auto-clear',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    isMacOS
                        ? '$clipTimeout seconds • Marked concealed for macOS clipboard managers'
                        : '$clipTimeout seconds (minimum 10s)',
                  ),
                  trailing: DropdownButton<int>(
                    value: clipTimeout,
                    underline: const SizedBox(),
                    borderRadius: BorderRadius.circular(14),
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
                if (isMacOS) ...[
                  const Divider(height: 1, indent: 52),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    secondary: const SettingsIconBadge(
                      icon: CupertinoIcons.doc_on_clipboard,
                    ),
                    title: const Text(
                      'Block Universal Clipboard (Handoff)',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Keep copied passwords and 2FA codes on this Mac only and prevent syncing to nearby iPhone or iPad devices',
                    ),
                    value: localOnlyClipboard,
                    onChanged: (val) {
                      ref.read(localOnlyClipboardProvider.notifier).state = val;
                    },
                  ),
                ],
                const Divider(height: 1, indent: 52),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBadge(
                    icon: CupertinoIcons.photo,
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
          const SettingsSectionHeader(title: 'CAPTURE & AUTOFILL'),
          FrostedSettingsCard(
            child: Column(
              children: [
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBadge(
                    icon: Icons.http_rounded,
                  ),
                  title: const Text(
                    'Allow insecure captures',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Permit saving credentials from non-HTTPS (HTTP) links',
                  ),
                  value: allowInsecureCaptures,
                  onChanged: (val) {
                    ref.read(allowInsecureCapturesProvider.notifier).state =
                        val;
                  },
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.block_rounded,
                  ),
                  title: const Text(
                    'Capture blacklist',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    captureBlacklist.isEmpty
                        ? 'No blocked domains or apps'
                        : '${captureBlacklist.length} blocked '
                            '${captureBlacklist.length == 1 ? 'entry' : 'entries'}',
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => _showBlacklistDialog(context),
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
      extendBodyBehindAppBar: true,
      appBar: buildFrostedAppBar(
        context: context,
        title: 'Security',
      ),
      body: body,
    );
  }

  void _showBlacklistDialog(BuildContext context) {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => Consumer(
        builder: (ctx, dialogRef, _) {
          final entries = dialogRef.watch(captureBlacklistProvider);
          final scheme = Theme.of(ctx).colorScheme;

          void addEntry() {
            final normalized =
                SettingsStore.normalizeBlacklistEntry(controller.text);
            if (normalized.isEmpty) return;
            if (!entries.contains(normalized)) {
              dialogRef.read(captureBlacklistProvider.notifier).state = [
                ...entries,
                normalized,
              ];
            }
            controller.clear();
          }

          return MacosGlassDialog(
            title: 'Capture Blacklist',
            subtitle:
                'NexxPass will not offer to save or autofill credentials on these domains or apps.',
            icon: CupertinoIcons.nosign,
            iconColor: scheme.error,
            maxWidth: 420,
            actions: [
              MacosGlassPillButton(
                label: 'Done',
                primary: true,
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ],
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: controller,
                        decoration: const InputDecoration(
                          labelText: 'Domain or app ID',
                          hintText: 'e.g. intranet.local or com.bank.app',
                        ),
                        onSubmitted: (_) => addEntry(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: 'Add to blacklist',
                      onPressed: addEntry,
                      icon: const Icon(Icons.add_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (entries.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Text(
                      'No blocked domains or apps yet.',
                      textAlign: TextAlign.center,
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  Container(
                    constraints: const BoxConstraints(maxHeight: 200),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).brightness == Brightness.dark
                          ? Colors.white.withValues(alpha: 0.04)
                          : Colors.black.withValues(alpha: 0.03),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: MacosUiTokens.hairline(
                          Theme.of(ctx).brightness == Brightness.dark,
                        ),
                      ),
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: entries.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, index) {
                        final item = entries[index];
                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                          ),
                          leading: Icon(
                            Icons.block_rounded,
                            size: 17,
                            color: scheme.error,
                          ),
                          title: Text(
                            item,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13.5),
                          ),
                          trailing: IconButton(
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                            ),
                            tooltip: 'Remove',
                            onPressed: () {
                              dialogRef
                                  .read(captureBlacklistProvider.notifier)
                                  .state = entries
                                  .where((e) => e != item)
                                  .toList();
                            },
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(controller.dispose);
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
  bool _obscure = true;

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
    return MacosGlassDialog(
      title: 'Confirm Master Password',
      subtitle: 'Enter your master password to set up quick unlock.',
      icon: CupertinoIcons.lock_fill,
      maxWidth: 400,
      actions: [
        MacosGlassPillButton(
          label: 'Cancel',
          onPressed: () => Navigator.of(context).pop(),
        ),
        MacosGlassPillButton(
          label: 'Confirm',
          primary: true,
          onPressed: _submit,
        ),
      ],
      child: TextField(
        controller: _passwordCtrl,
        obscureText: _obscure,
        autofocus: true,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: 'Master password',
          prefixIcon: const Icon(CupertinoIcons.lock, size: 18),
          suffixIcon: IconButton(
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
  bool _obscureOld = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _oldPassCtrl.dispose();
    _newPassCtrl.dispose();
    _confirmPassCtrl.dispose();
    super.dispose();
  }

  int _estimateStrengthScore(String password) {
    if (password.isEmpty) return 0;
    var score = 0;
    if (password.length >= 8) score++;
    if (password.length >= 12) score++;
    final hasLower = RegExp(r'[a-z]').hasMatch(password);
    final hasUpper = RegExp(r'[A-Z]').hasMatch(password);
    final hasDigit = RegExp(r'\d').hasMatch(password);
    final hasSymbol = RegExp(r'[^a-zA-Z0-9]').hasMatch(password);
    final classes = [hasLower, hasUpper, hasDigit, hasSymbol].where((b) => b).length;
    if (classes >= 3) score++;
    if (password.length >= 16 && classes >= 3) score++;
    return score.clamp(0, 4);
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
    final scheme = Theme.of(context).colorScheme;
    final newPassword = _newPassCtrl.text;

    return MacosGlassDialog(
      title: 'Change Master Password',
      subtitle: 'Re-wraps your vault encryption key locally with Argon2id.',
      icon: CupertinoIcons.lock_rotation,
      maxWidth: 430,
      dismissibleWithEscape: !_loading,
      actions: [
        MacosGlassPillButton(
          label: 'Cancel',
          onPressed: _loading ? null : () => Navigator.of(context).pop(),
        ),
        FilledButton(
          onPressed: _loading ? null : _submit,
          child: _loading
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: FilledButtonSpinner(size: 16),
                )
              : const Text('Update Password', maxLines: 1, softWrap: false),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _oldPassCtrl,
            obscureText: _obscureOld,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: 'Current password',
              prefixIcon: const Icon(CupertinoIcons.lock, size: 18),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureOld ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
                  size: 18,
                ),
                onPressed: () => setState(() => _obscureOld = !_obscureOld),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _newPassCtrl,
            obscureText: _obscureNew,
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'New master password',
              prefixIcon: const Icon(CupertinoIcons.lock_shield, size: 18),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureNew ? CupertinoIcons.eye : CupertinoIcons.eye_slash,
                  size: 18,
                ),
                onPressed: () => setState(() => _obscureNew = !_obscureNew),
              ),
            ),
          ),
          if (newPassword.isNotEmpty) ...[
            const SizedBox(height: 10),
            MacosStrengthSegments(
              score: _estimateStrengthScore(newPassword),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _confirmPassCtrl,
            obscureText: _obscureConfirm,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) {
              if (!_loading) _submit();
            },
            decoration: InputDecoration(
              labelText: 'Confirm new password',
              prefixIcon: const Icon(CupertinoIcons.checkmark_shield, size: 18),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureConfirm
                      ? CupertinoIcons.eye
                      : CupertinoIcons.eye_slash,
                  size: 18,
                ),
                onPressed: () =>
                    setState(() => _obscureConfirm = !_obscureConfirm),
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: scheme.error.withValues(alpha: 0.35),
                ),
              ),
              child: Text(
                _error!,
                style: TextStyle(
                  color: scheme.onErrorContainer,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
