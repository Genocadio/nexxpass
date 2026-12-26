import 'package:material_ui/material_ui.dart';

import '../../../services/offboarding_service.dart';
import '../../../services/sync/sync_engine.dart';
import 'export_vault_dialog.dart';
import 'master_password_reentry_dialog.dart';

// The questions asked before leaving sync or erasing this device. Each
// screen that offers either (Sync settings, the devices list, Security, the
// macOS uninstaller) asks the same ones in the same order.

/// The two ways to leave sync.
enum LeaveSyncChoice {
  /// Stop syncing; the vault stays on this device.
  keep,

  /// Stop syncing and erase the vault on this device.
  erase,
}

/// Warns when local changes have not reached the server yet, with **Sync
/// now** to send them first. True to go on. [erasing] says what happens to
/// them: lost with the device, or kept only here.
Future<bool> confirmUnsyncedChanges(
  BuildContext context, {
  required bool erasing,
}) async {
  var pending = await OffboardingService.instance.pendingChanges();
  while (pending > 0) {
    if (!context.mounted) return false;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          pending == 1
              ? '1 change hasn’t synced'
              : '$pending changes haven’t synced',
        ),
        content: Text(
          erasing
              ? 'Your other devices don’t have ${pending == 1 ? 'it' : 'them'} '
                    'yet, and erasing this device deletes '
                    '${pending == 1 ? 'it' : 'them'}. Sync first to keep '
                    '${pending == 1 ? 'it' : 'them'}.'
              : 'Your other devices don’t have ${pending == 1 ? 'it' : 'them'} '
                    'yet. If you leave now, ${pending == 1 ? 'it stays' : 'they stay'} '
                    'on this device only.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('continue'),
            child: const Text('Continue anyway'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('sync'),
            child: const Text('Sync now'),
          ),
        ],
      ),
    );
    if (choice == 'continue') return true;
    if (choice != 'sync') return false;
    await SyncEngine.instance.triggerSync(silent: false);
    pending = await OffboardingService.instance.pendingChanges();
  }
  return true;
}

/// Asks how to leave sync. Keeping the vault is the first and safe choice;
/// erasing is the second. Null when cancelled. [otherDevices] is how many
/// other devices still sync (0: this is the last one).
Future<LeaveSyncChoice?> askLeaveSync(
  BuildContext context, {
  required int otherDevices,
}) {
  final last = otherDevices == 0;
  return showDialog<LeaveSyncChoice>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return AlertDialog(
        title: const Text('Stop syncing on this device?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              last
                  ? 'This is the only device using this sync account. The '
                        'server copy is deleted after 10 days; until then '
                        'your recovery file can restore it.'
                  : '$otherDevices other '
                        '${otherDevices == 1 ? 'device keeps' : 'devices keep'} '
                        'syncing. This one disconnects and its sync keys are '
                        'removed.',
            ),
            const SizedBox(height: 20),
            FilledButton(
              key: const Key('leave_sync_keep'),
              onPressed: () => Navigator.of(ctx).pop(LeaveSyncChoice.keep),
              child: const Text('Stop syncing, keep this vault'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('leave_sync_erase'),
              style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
              onPressed: () => Navigator.of(ctx).pop(LeaveSyncChoice.erase),
              child: const Text('Sign out and erase this device'),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    },
  );
}

/// Before erasing the vault on this device: says it cannot be undone,
/// offers an encrypted backup first, then asks for the master password.
/// True to erase.
Future<bool> confirmErase(
  BuildContext context, {
  required String passwordReason,
}) async {
  while (true) {
    if (!context.mounted) return false;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Erase the vault on this device?'),
        content: const Text(
          'Every item stored on this device is deleted, and this can’t be '
          'undone. Export an encrypted backup first if you might need it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('export'),
            child: const Text('Export backup…'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop('erase'),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (choice == 'export') {
      if (!context.mounted) return false;
      await showDialog<void>(
        context: context,
        builder: (_) => const ExportVaultDialog(),
      );
      continue;
    }
    if (choice != 'erase' || !context.mounted) return false;
    return confirmMasterPassword(
      context,
      subtitle: passwordReason,
      confirmLabel: 'Erase',
    );
  }
}
