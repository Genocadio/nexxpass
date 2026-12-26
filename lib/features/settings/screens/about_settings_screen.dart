import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/vault_lock.dart';
import '../../../services/platform_service.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/app_logo.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../widgets/offboarding_dialogs.dart';
import '../widgets/settings_frosted_widgets.dart';
import '../../../core/constants/settings_store.dart';
import '../../../services/offboarding_service.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../app/tokens.dart';

class AboutSettingsScreen extends StatefulWidget {
  final bool showAppBar;
  const AboutSettingsScreen({super.key, this.showAppBar = true});

  @override
  State<AboutSettingsScreen> createState() => _AboutSettingsScreenState();
}

class _AboutSettingsScreenState extends State<AboutSettingsScreen> {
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
    final primaryColor = theme.colorScheme.primary;
    final titleColor = theme.colorScheme.onSurface;

    if (!widget.showAppBar && isMacOSUi) {
      final accent = MacosUiTokens.accentOf(context);
      return Material(
        color: Colors.transparent,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
          children: [
            Text(
              'About',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 16),
            MacosSettingsCard(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
              children: [
                Row(
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        borderRadius: AppRadius.radiusSm,
                        color: MacosUiTokens.selectedPillFillOf(context),
                      ),
                      child: Center(child: AppLogo(size: 32, color: accent)),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'NexxPass',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: titleColor,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Zero-Knowledge, Offline-First Password Manager',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const MacosSettingsTag(label: 'v0.1.0'),
                  ],
                ),
              ],
            ),
            const MacosSectionLabel('Architecture & Encryption'),
            MacosSettingsCard(
              children: [
                MacosSettingsRow(title: 'Rust Core', subtitle: _coreVer),
                const MacosSettingsRow(
                  title: 'Encryption Standards',
                  subtitle: 'Argon2id + XChaCha20-Poly1305',
                ),
                const MacosSettingsRow(
                  title: 'Zero-Knowledge Vault',
                  subtitle: 'Encrypted on this device',
                  isLast: true,
                ),
              ],
            ),
            const MacosSectionLabel('App'),
            MacosSettingsCard(
              children: [
                MacosSettingsRow(
                  title: 'Quit NexxPass',
                  subtitle: 'Close NexxPass and stop the Menu Bar helper',
                  trailing: MacosGlassPillButton(
                    label: 'Quit',
                    onPressed: () => PlatformService.quitApp(),
                  ),
                ),
                MacosSettingsRow(
                  title: 'Uninstall NexxPass',
                  subtitle:
                      'Remove login items, browser links and keychain '
                      'entries; keep or delete the vault',
                  isLast: true,
                  trailing: MacosGlassPillButton(
                    key: const Key('about_uninstall'),
                    label: 'Uninstall…',
                    onPressed: () => _showUninstallDialog(context),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final body = ListView(
      padding: EdgeInsets.fromLTRB(
        0,
        widget.showAppBar ? floatingHeaderTopOffset(context) : 8,
        0,
        48,
      ),
      children: [
        // Frosted App Monogram & Info Banner
        FrostedSettingsCard(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
          child: Center(
            child: Column(
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: primaryColor.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(
                      color: primaryColor.withValues(alpha: 0.14),
                      width: 1.5,
                    ),
                  ),
                  child: Center(child: AppLogo(size: 44, color: primaryColor)),
                ),
                const SizedBox(height: 16),
                Text(
                  'NexxPass',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    letterSpacing: -0.5,
                    color: titleColor,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: primaryColor.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                  ),
                  child: Text(
                    'Version 0.1.0',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: primaryColor.withValues(alpha: 0.8),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Zero-Knowledge, Offline-First Security',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: titleColor.withValues(alpha: 0.65),
                  ),
                ),
              ],
            ),
          ),
        ),

        const SettingsSectionHeader(title: 'ARCHITECTURE & ENCRYPTION'),
        FrostedSettingsCard(
          child: Column(
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBadge(icon: Icons.memory_outlined),
                title: const Text(
                  'Rust Core',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(_coreVer),
              ),
              const Divider(height: 1, indent: 52),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBadge(
                  icon: Icons.enhanced_encryption_outlined,
                ),
                title: const Text(
                  'Encryption Standards',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Protected by Argon2id + XChaCha20-Poly1305',
                ),
                isThreeLine: false,
              ),
              const Divider(height: 1, indent: 52),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBadge(icon: Icons.lock_outline),
                title: const Text(
                  'Zero-Knowledge Vault',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Encrypted on this device. Keys stay in memory.',
                ),
              ),
            ],
          ),
        ),

        const SettingsSectionHeader(title: 'PRIVACY & INTEGRITY'),
        FrostedSettingsCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'No trackers. No cloud telemetry. 100% offline-first storage backed by encrypted SQLite and hardened Rust cryptography.',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: titleColor.withValues(alpha: 0.72),
                ),
              ),
            ],
          ),
        ),

        if (isMacOSUi) ...[
          const SettingsSectionHeader(title: 'APP & SYSTEM CLEANUP'),
          FrostedSettingsCard(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.power_settings_new_rounded,
                  ),
                  title: const Text(
                    'Quit NexxPass',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Close NexxPass and stop the Menu Bar helper',
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => PlatformService.quitApp(),
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: SettingsIconBadge(
                    icon: Icons.delete_sweep_outlined,
                    color: theme.colorScheme.error,
                  ),
                  title: Text(
                    'Uninstall & Clean Up macOS Integrations…',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.error,
                    ),
                  ),
                  subtitle: const Text(
                    'Remove login items, browser links and keychain entries',
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    size: 20,
                    color: theme.colorScheme.error,
                  ),
                  onTap: () => _showUninstallDialog(context),
                ),
              ],
            ),
          ),
        ],
      ],
    );

    if (!widget.showAppBar) {
      return Scaffold(backgroundColor: Colors.transparent, body: body);
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: buildFrostedAppBar(context: context, title: 'About'),
      body: body,
    );
  }

  /// Deletes the vault and uninstalls: unsynced changes are warned about,
  /// a backup is offered, then the master password; a synced Mac signs out
  /// of sync first so no session is left behind on the server.
  Future<void> _deleteEverythingAndUninstall(BuildContext context) async {
    if (!await confirmUnsyncedChanges(context, erasing: true)) return;
    if (!context.mounted) return;
    if (!await confirmErase(
      context,
      passwordReason:
          'Enter your master password to delete everything and uninstall.',
    )) {
      return;
    }
    if (SettingsStore.syncEnabled) {
      final client = OffboardingService.instance.newClient();
      try {
        await OffboardingService.instance.revokeThisDevice(client);
      } finally {
        client.close();
      }
    }
    await closeVaultSession();
    await PlatformService.performUninstallCleanup(
      deleteVaultData: true,
      moveAppToTrash: true,
      quitAfter: true,
    );
  }

  Future<void> _showUninstallDialog(BuildContext context) async {
    final theme = Theme.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        constraints: const BoxConstraints(maxWidth: 440),
        title: const Text('Uninstall & Clean Up NexxPass?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'This removes NexxPass from /Applications and cleans up all macOS integrations:\n'
              '• /Applications/NexxPass.app (moved to Trash)\n'
              '• Login Item & LaunchAgent (com.nexxserve.nexxpass.login.plist)\n'
              '• Browser Native Messaging manifests (Chrome, Brave, Edge, Firefox, Chromium, Vivaldi)\n'
              '• macOS AutoFill credential identities & Keychain keys',
              style: TextStyle(fontSize: 13, height: 1.45),
            ),
            const SizedBox(height: 20),
            // Keeping the vault is the first, safe choice; deleting it is
            // second and asks for the master password.
            FilledButton.icon(
              key: const Key('uninstall_keep_data'),
              icon: const Icon(Icons.cleaning_services_outlined, size: 18),
              style: FilledButton.styleFrom(
                minimumSize: const Size(double.infinity, 42),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                alignment: Alignment.center,
              ),
              onPressed: () {
                Navigator.of(ctx).pop();
                PlatformService.performUninstallCleanup(
                  deleteVaultData: false,
                  moveAppToTrash: true,
                  quitAfter: true,
                );
              },
              label: const Text(
                'Uninstall App Only (Keep Vault Data)',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const Key('uninstall_delete_everything'),
              icon: const Icon(Icons.delete_forever_outlined, size: 18),
              style: OutlinedButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
                minimumSize: const Size(double.infinity, 42),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                alignment: Alignment.center,
              ),
              onPressed: () {
                Navigator.of(ctx).pop();
                unawaited(_deleteEverythingAndUninstall(context));
              },
              label: const Text(
                'Delete Everything & Uninstall App',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(double.infinity, 38),
              ),
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
  }
}
