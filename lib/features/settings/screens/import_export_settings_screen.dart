import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../widgets/macos_ui_ref_kit.dart';
import '../widgets/export_vault_dialog.dart';
import '../widgets/import_data_dialog.dart';
import '../widgets/settings_frosted_widgets.dart';

class ImportExportSettingsScreen extends ConsumerWidget {
  final bool showAppBar;
  const ImportExportSettingsScreen({super.key, this.showAppBar = true});

  void _showImportDialog(BuildContext context) {
    showDialog(context: context, builder: (ctx) => const ImportDataDialog());
  }

  void _showExportDialog(BuildContext context) {
    showDialog(context: context, builder: (ctx) => const ExportVaultDialog());
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!showAppBar && !kIsWeb && Platform.isMacOS) {
      final theme = Theme.of(context);
      return Material(
        color: Colors.transparent,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
          children: [
            Text(
              'Import & Export',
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
                  title: 'Import data',
                  subtitle:
                      'Bitwarden, Chrome/Browser CSV, 1Password (.1pux), NexxPass',
                  trailing: MacosGlassPillButton(
                    label: 'Import…',
                    onPressed: () => _showImportDialog(context),
                  ),
                ),
                MacosSettingsRow(
                  title: 'Export vault',
                  subtitle: 'Encrypted backup (.nxp) or unencrypted JSON',
                  isLast: true,
                  trailing: MacosGlassPillButton(
                    label: 'Export…',
                    onPressed: () => _showExportDialog(context),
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
        showAppBar ? floatingHeaderTopOffset(context) : 8,
        0,
        48,
      ),
      children: [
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
      ],
    );

    if (!showAppBar) {
      return Scaffold(backgroundColor: Colors.transparent, body: body);
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: buildFrostedAppBar(context: context, title: 'Import & Export'),
      body: body,
    );
  }
}
