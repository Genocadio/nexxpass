import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/vault_lock.dart';
import '../../../services/sync/sync_engine.dart';
import '../../autofill/screens/autofill_settings_screen.dart';
import '../providers/settings_provider.dart';
import '../widgets/settings_frosted_widgets.dart';
import 'about_settings_screen.dart';
import 'browser_extension_settings_screen.dart';
import 'import_export_settings_screen.dart';
import 'preferences_settings_screen.dart';
import 'security_settings_screen.dart';
import 'sync_settings_screen.dart';
import 'sync_setup_wizard_screen.dart';

export 'about_settings_screen.dart';
export 'browser_extension_settings_screen.dart';
export 'import_export_settings_screen.dart';
export 'preferences_settings_screen.dart';
export 'security_settings_screen.dart';
export 'sync_settings_screen.dart';
export 'sync_setup_wizard_screen.dart';

enum SettingsCategory {
  security,
  sync,
  preferences,
  importExport,
  autofill,
  browserExtension,
  about,
}

class SettingsScreen extends ConsumerStatefulWidget {
  final bool showAppBar;
  final EdgeInsets? padding;

  const SettingsScreen({
    super.key,
    this.showAppBar = true,
    this.padding,
  });

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final syncEnabled = ref.watch(syncEnabledProvider);

    final content = ListView(
      padding: widget.padding ??
          (widget.showAppBar
              ? EdgeInsets.fromLTRB(0, floatingHeaderTopOffset(context), 0, 48)
              : const EdgeInsets.fromLTRB(0, 8, 0, 96)),
      children: [
        const SettingsSectionHeader(title: 'CATEGORIES'),

        // 1. Security
        FrostedSettingsCard(
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const SettingsIconBadge(
              icon: Icons.shield_outlined,
            ),
            title: const Text(
              'Security',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
            ),
            subtitle: const Text(
              'Master password, biometrics, auto-lock, clipboard, favicons',
              style: TextStyle(fontSize: 12.5),
            ),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (ctx) => const SecuritySettingsScreen(),
                ),
              );
            },
          ),
        ),

        // 2. Import & Export
        FrostedSettingsCard(
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const SettingsIconBadge(
              icon: Icons.swap_vert_rounded,
            ),
            title: const Text(
              'Import & Export',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
            ),
            subtitle: const Text(
              'Bitwarden, Chrome/Browser CSV, 1Password (.1pux), NexxPass',
              style: TextStyle(fontSize: 12.5),
            ),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (ctx) => const ImportExportSettingsScreen(),
                ),
              );
            },
          ),
        ),

        // 3. Autofill
        FrostedSettingsCard(
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const SettingsIconBadge(
              icon: Icons.auto_mode_rounded,
            ),
            title: const Text(
              'Autofill',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
            ),
            subtitle: const Text(
              'Fill saved credentials in other apps and browsers',
              style: TextStyle(fontSize: 12.5),
            ),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () {
              try {
                context.push('/autofill');
              } catch (_) {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (ctx) => const AutofillSettingsScreen(),
                  ),
                );
              }
            },
          ),
        ),

        if (!kIsWeb && Platform.isMacOS)
          // 3b. Browser Extension (macOS)
          FrostedSettingsCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const SettingsIconBadge(
                icon: Icons.extension_rounded,
              ),
              title: const Text(
                'Browser Extension',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
              ),
              subtitle: const Text(
                'Chrome, Firefox, and Edge native messaging',
                style: TextStyle(fontSize: 12.5),
              ),
              trailing: const Icon(Icons.chevron_right, size: 20),
              onTap: () {
                try {
                  context.push('/browser-extension');
                } catch (_) {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (ctx) => const BrowserExtensionSettingsScreen(),
                    ),
                  );
                }
              },
            ),
          ),

        // 4. Preferences
        FrostedSettingsCard(
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const SettingsIconBadge(
              icon: Icons.tune_rounded,
            ),
            title: const Text(
              'Preferences',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
            ),
            subtitle: const Text(
              'Theme mode, appearance, UI settings',
              style: TextStyle(fontSize: 12.5),
            ),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (ctx) => const PreferencesSettingsScreen(),
                ),
              );
            },
          ),
        ),

        const SizedBox(height: 12),

        // Backup & Cloud Sync (Default: Local Only)
        const SettingsSectionHeader(title: 'BACKUP & CLOUD SYNC'),
        FrostedSettingsCard(
          child: syncEnabled
              ? ValueListenableBuilder<SyncState>(
                  valueListenable: SyncEngine.instance.stateNotifier,
                  builder: (context, syncState, _) {
                    String subtitleText;
                    Color? subtitleColor;
                    Widget leadingIcon;
                    switch (syncState) {
                      case SyncState.syncing:
                        subtitleText = 'Syncing with cloud...';
                        leadingIcon = SettingsIconBadge(
                          icon: Icons.sync_rounded,
                          color: theme.colorScheme.primary,
                        );
                        break;
                      case SyncState.offline:
                        subtitleText = 'Offline • Network unreachable';
                        subtitleColor = Colors.orange;
                        leadingIcon = const SettingsIconBadge(
                          icon: Icons.cloud_off_rounded,
                          color: Colors.orange,
                        );
                        break;
                      case SyncState.error:
                        subtitleText = 'Sync Error • Attention required';
                        subtitleColor = theme.colorScheme.error;
                        leadingIcon = SettingsIconBadge(
                          icon: Icons.error_outline_rounded,
                          color: theme.colorScheme.error,
                        );
                        break;
                      case SyncState.idle:
                        subtitleText = 'Active • End-to-End Encrypted';
                        leadingIcon = SettingsIconBadge(
                          icon: Icons.cloud_sync_rounded,
                          color: theme.colorScheme.primary,
                        );
                        break;
                    }
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: leadingIcon,
                      title: const Text(
                        'Sync Settings',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                      ),
                      subtitle: Text(
                        subtitleText,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: subtitleColor ??
                              (isDark ? Colors.white : const Color(0xFF111114))
                                  .withValues(alpha: 0.65),
                          fontWeight: subtitleColor != null
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                      trailing: const Icon(Icons.chevron_right, size: 20),
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (ctx) => const SyncSettingsScreen(),
                          ),
                        );
                      },
                    );
                  },
                )
              : SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBadge(
                    icon: CupertinoIcons.arrow_2_circlepath_circle,
                  ),
                  title: const Text(
                    'Backup & Sync',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                  ),
                  subtitle: Text(
                    'Local only • Vault is stored solely on this device',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: (isDark ? Colors.white : const Color(0xFF111114))
                          .withValues(alpha: 0.65),
                    ),
                  ),
                  value: false,
                  onChanged: (val) async {
                    if (val) {
                      final completed = await Navigator.of(context).push<bool>(
                        MaterialPageRoute(
                          builder: (ctx) => const SyncSetupWizardScreen(),
                        ),
                      );
                      if (completed == true) {
                        ref.read(syncEnabledProvider.notifier).state = true;
                      }
                    }
                  },
                ),
        ),

        const SizedBox(height: 12),

        // 5. About
        const SettingsSectionHeader(title: 'SYSTEM & ABOUT'),
        FrostedSettingsCard(
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const SettingsIconBadge(
              icon: Icons.info_outline,
            ),
            title: const Text(
              'About',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
            ),
            subtitle: const Text(
              'NexxPass v0.1.0, Rust Core, encryption specs',
              style: TextStyle(fontSize: 12.5),
            ),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (ctx) => const AboutSettingsScreen(),
                ),
              );
            },
          ),
        ),

        if (kIsWeb || !Platform.isMacOS) ...[
          const SizedBox(height: 28),

          // Lock Vault Action
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FrostedSettingsCard(
              margin: EdgeInsets.zero,
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: SettingsIconBadge(
                  icon: Icons.lock_outline,
                  color: theme.colorScheme.error,
                ),
                title: Text(
                  'Lock Vault Now',
                  style: TextStyle(
                    color: theme.colorScheme.error,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                subtitle: Text(
                  'Immediately seals encryption keys in memory',
                  style: TextStyle(
                    fontSize: 12,
                    color: (isDark ? Colors.white : const Color(0xFF111114))
                        .withValues(alpha: 0.55),
                  ),
                ),
                trailing: Icon(
                  Icons.exit_to_app_rounded,
                  color: theme.colorScheme.error,
                  size: 20,
                ),
                onTap: () async {
                  await closeVaultSession();
                  if (!context.mounted) return;
                  finishVaultLock(ref.read);
                },
              ),
            ),
          ),
        ],
      ],
    );

    if (!widget.showAppBar) {
      return content;
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: buildFrostedAppBar(
        context: context,
        title: 'Settings',
      ),
      body: content,
    );
  }
}
