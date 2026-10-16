import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../services/vault_service.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../autofill/screens/autofill_settings_screen.dart';
import '../../vault/providers/vault_provider.dart';
import '../widgets/settings_frosted_widgets.dart';
import 'about_settings_screen.dart';
import 'import_export_settings_screen.dart';
import 'preferences_settings_screen.dart';
import 'security_settings_screen.dart';

export 'about_settings_screen.dart';
export 'import_export_settings_screen.dart';
export 'preferences_settings_screen.dart';
export 'security_settings_screen.dart';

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

    final content = ListView(
      padding: widget.padding ??
          (widget.showAppBar
              ? const EdgeInsets.fromLTRB(0, 8, 0, 48)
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

        // 5. About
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
        ),
      ],
    );

    if (!widget.showAppBar) {
      return content;
    }

    return Scaffold(
      appBar: buildFrostedAppBar(
        context: context,
        title: 'Settings',
      ),
      body: content,
    );
  }
}
