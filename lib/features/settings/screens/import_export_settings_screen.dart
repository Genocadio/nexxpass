import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/export_vault_dialog.dart';
import '../widgets/import_data_dialog.dart';
import '../widgets/settings_frosted_widgets.dart';

class ImportExportSettingsScreen extends ConsumerWidget {
  final bool showAppBar;
  const ImportExportSettingsScreen({super.key, this.showAppBar = true});

  void _showImportDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => const ImportDataDialog(),
    );
  }

  void _showExportDialog(BuildContext context) {
    showDialog(context: context, builder: (ctx) => const ExportVaultDialog());
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final body = ListView(
        padding: EdgeInsets.fromLTRB(
          0,
          showAppBar ? floatingHeaderTopOffset(context) : 8,
          0,
          48,
        ),
        children: [
          // Frosted Overview Banner
          FrostedSettingsCard(
            padding: const EdgeInsets.all(18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SettingsIconBadge(
                  icon: Icons.swap_vert_circle_outlined,
                  size: 24,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Data Portability',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Easily migrate accounts from other password managers or create an encrypted, portable backup of your vault.',
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          color: (isDark ? Colors.white : const Color(0xFF111114))
                              .withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SettingsSectionHeader(title: 'DATA ACTIONS'),
          FrostedSettingsCard(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.file_download_outlined,
                  ),
                  title: const Text(
                    'Import data',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Bitwarden, Chrome/Browser CSV, 1Password (.1pux), NexxPass',
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => _showImportDialog(context),
                ),
                const Divider(height: 1, indent: 52),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(
                    icon: Icons.file_upload_outlined,
                  ),
                  title: const Text(
                    'Export vault',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Encrypted backup (.nxp) or unencrypted JSON',
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => _showExportDialog(context),
                ),
              ],
            ),
          ),

          const SettingsSectionHeader(title: 'BACKUP FORMATS & SECURITY'),
          FrostedSettingsCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.lock_outline,
                      size: 16,
                      color: isDark ? Colors.white70 : const Color(0xFF111114),
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      'Encrypted Backup (.nxp)',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Standard encrypted file protected with Argon2id key derivation and XChaCha20-Poly1305. Safe to store in cloud storage or external drives.',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: (isDark ? Colors.white : const Color(0xFF111114))
                        .withValues(alpha: 0.65),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Divider(height: 1),
                ),
                Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 16,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      'Plaintext JSON (.json)',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Contains all your passwords and notes in human-readable plain text without encryption. Only use for manual migrations and delete immediately after use.',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: (isDark ? Colors.white : const Color(0xFF111114))
                        .withValues(alpha: 0.65),
                  ),
                ),
              ],
            ),
          ),
        ],
      );

    if (!showAppBar) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: body,
      );
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: buildFrostedAppBar(
        context: context,
        title: 'Import & Export',
      ),
      body: body,
    );
  }
}
