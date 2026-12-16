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

          return AlertDialog(
            title: const Text(
              'Capture blacklist',
              textAlign: TextAlign.center,
            ),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'NexxPass will not offer to save or autofill credentials on these domains or apps.',
                    textAlign: TextAlign.center,
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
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
                  const SizedBox(height: 12),
                  if (entries.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'No blocked domains or apps yet.',
                        textAlign: TextAlign.center,
                        style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          color: scheme.outline,
                        ),
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 200),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: entries.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, index) {
                          final item = entries[index];
                          return ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),
                            leading: Icon(
                              Icons.block_rounded,
                              size: 18,
                              color: scheme.error,
                            ),
                            title: Text(
                              item,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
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
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              FilledButton.icon(
                onPressed: () => Navigator.of(ctx).pop(),
                icon: const Icon(Icons.check_rounded, size: 18),
                label: const Text('Done', maxLines: 1, softWrap: false),
              ),
            ],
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
    final theme = Theme.of(context);
    final primaryAccent = theme.colorScheme.primary;
    final titleColor = theme.colorScheme.onSurface;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: primaryAccent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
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
            'Confirm Master Password',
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Enter your master password to set up quick unlock.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: titleColor.withValues(alpha: 0.7),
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
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        TextButton.icon(
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close_rounded, size: 18),
          label: const Text('Cancel', maxLines: 1, softWrap: false),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: _submit,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text('Confirm', maxLines: 1, softWrap: false),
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
    final primaryAccent = theme.colorScheme.primary;
    final titleColor = theme.colorScheme.onSurface;

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: primaryAccent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: primaryAccent.withValues(alpha: 0.20),
              ),
            ),
            child: Icon(
              Icons.password_outlined,
              color: primaryAccent,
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
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        TextButton.icon(
          onPressed: _loading ? null : () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close_rounded, size: 18),
          label: const Text('Cancel', maxLines: 1, softWrap: false),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: _loading ? null : _submit,
          icon: _loading
              ? const FilledButtonSpinner(size: 18)
              : const Icon(Icons.check_rounded, size: 18),
          label: const Text('Update', maxLines: 1, softWrap: false),
        ),
      ],
    );
  }
}
