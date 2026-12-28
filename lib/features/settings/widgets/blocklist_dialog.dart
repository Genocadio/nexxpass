import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/tokens.dart';
import '../../../core/constants/settings_store.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../autofill/autofill_platform_service.dart';
import '../providers/settings_provider.dart';
import 'block_app_picker_dialog.dart';

/// The one list of blocked sites and apps (Security and Autofill settings
/// both open it): nothing is filled or saved on them. A site covers its
/// subdomains; an Android app ID keeps NexxPass out of that whole app,
/// browsers included. On Android, apps can be picked from the installed
/// ones.
void showBlocklistDialog(BuildContext context) {
  final controller = TextEditingController();
  showDialog(
    context: context,
    builder: (ctx) => Consumer(
      builder: (ctx, dialogRef, _) {
        final entries = dialogRef.watch(captureBlacklistProvider);
        final scheme = Theme.of(ctx).colorScheme;

        void addEntry() {
          final normalized = SettingsStore.normalizeBlacklistEntry(
            controller.text,
          );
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
          title: 'Blocked sites and apps',
          subtitle: 'No saving or filling on these sites and apps.',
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
              if (defaultTargetPlatform == TargetPlatform.android) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const Key('blocklist_add_app'),
                    icon: const Icon(Icons.apps_rounded, size: 18),
                    label: const Text('Choose an app…'),
                    onPressed: () async {
                      final pkg = await showDialog<String>(
                        context: ctx,
                        builder: (_) => BlockAppPickerDialog(
                          installedAppsFuture: AutofillPlatformService.instance
                              .listInstalledApps(),
                          alreadyBlocked: entries,
                        ),
                      );
                      if (pkg == null || pkg.isEmpty) return;
                      final current = dialogRef.read(captureBlacklistProvider);
                      if (current.contains(pkg)) return;
                      dialogRef.read(captureBlacklistProvider.notifier).state =
                          [...current, pkg];
                    },
                  ),
                ),
              ],
              const SizedBox(height: 14),
              if (entries.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: Text(
                    'No blocked domains or apps yet.',
                    textAlign: TextAlign.center,
                    style: Theme.of(ctx).textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                )
              else
                Container(
                  constraints: const BoxConstraints(maxHeight: 200),
                  decoration: BoxDecoration(
                    color: Theme.of(ctx).brightness == Brightness.dark
                        ? Colors.white.withValues(alpha: 0.04)
                        : Colors.black.withValues(alpha: 0.03),
                    borderRadius: BorderRadius.circular(AppRadius.md),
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
