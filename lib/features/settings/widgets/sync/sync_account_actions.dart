part of '../../screens/sync_settings_screen.dart';

// Sync settings: revoke a device, turn sync off and rotate the sync key.

extension _SyncAccountActions on _SyncSettingsScreenState {
  Future<void> _confirmRevokeDevice(SyncDeviceSession device) async {
    final currentDeviceId = SettingsStore.syncDeviceId.isNotEmpty
        ? SettingsStore.syncDeviceId
        : SyncCrypto.instance.deviceId;
    if (device.deviceId == currentDeviceId) {
      // Revoking this device is leaving sync: same choices, same checks.
      final active = _devices.where((d) => !d.isRevoked).length;
      await _leaveSync(otherDevices: active > 1 ? active - 1 : 0);
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        actionsAlignment: MainAxisAlignment.center,
        title: const Text(
          'Revoke Device Session?',
          textAlign: TextAlign.center,
        ),
        content: Text(
          'Are you sure you want to disconnect "${device.deviceLabel}"? '
          'It will immediately lose access to sync changes to this vault.',
          textAlign: TextAlign.center,
        ),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: () => Navigator.of(ctx).pop(false),
            label: const Text('Cancel', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.link_off_rounded, size: 18),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            label: const Text('Revoke', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );

    if (confirm == true && mounted) {
      try {
        // Another device leaves the list at once; it comes back if the
        // server refuses.
        final before = _devices;
        _setState(
          () => _devices = _devices
              .where((d) => d.deviceId != device.deviceId)
              .toList(),
        );
        try {
          await _syncClient.revokeDevice(device.deviceId);
        } catch (_) {
          if (mounted) _setState(() => _devices = before);
          rethrow;
        }
        if (mounted) {
          AppToast.snack(
            context,
            SnackBar(
              content: Text('Session "${device.deviceLabel}" revoked.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        unawaited(_loadDevices(quiet: true));
      } catch (e) {
        if (mounted) {
          AppToast.snack(
            context,
            SnackBar(
              content: Text('Failed to revoke session: $e'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    }
  }

  Future<void> _confirmTurnOffSync() async {
    var devices = _devices;
    try {
      devices = await _syncClient.listDevices();
    } catch (_) {
      // Fall back to last loaded devices list if offline or unreachable.
    }
    if (!mounted) return;
    final active = devices.where((d) => !d.isRevoked).length;
    await _leaveSync(otherDevices: active > 1 ? active - 1 : 0);
  }

  /// Leaving sync from this device. **Turn Off Sync** and revoking this
  /// device in the list both come here: keep the vault (first, the safe
  /// choice) or erase it, a warning for changes not synced yet, and the
  /// master password before an erase.
  Future<void> _leaveSync({required int otherDevices}) async {
    final choice = await askLeaveSync(context, otherDevices: otherDevices);
    if (choice == null || !mounted) return;
    final erase = choice == LeaveSyncChoice.erase;
    if (!await confirmUnsyncedChanges(context, erasing: erase)) return;
    if (!mounted) return;
    if (erase &&
        !await confirmErase(
          context,
          passwordReason: 'Enter your master password to erase this device.',
        )) {
      return;
    }
    final result = await OffboardingService.instance.leaveSync(
      client: _syncClient,
      erase: erase,
      lastDeviceHint: otherDevices == 0,
    );
    // An erase hands over to setup (SyncEngine.localVaultWipedNotifier).
    if (!mounted || result.outcome == LeaveSyncOutcome.erased) return;
    ref.read(syncEnabledProvider.notifier).state = false;
    AppToast.snack(
      context,
      SnackBar(
        content: Text(
          result.outcome == LeaveSyncOutcome.lastDeviceKept
              ? 'Sync off. Server copy deleted in ${result.graceDays} days'
              : 'Sync off on this device. Your vault stays here.',
        ),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 6),
      ),
    );
    if (widget.showAppBar && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  /// Rotates the account's sync key after a confirmation. Other devices
  /// pick up the new key on their next sync; a revoked device never gets it.
  Future<void> _confirmRotateSyncKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Change sync key?'),
        content: const Text(
          'Your synced data is re-encrypted with a new key. Your other '
          'devices switch to it on their next sync. Remove a lost device '
          'first, so it never gets the new key.',
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Change key'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final status = ValueNotifier<String>('Starting');
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          content: Row(
            children: [
              const RoundedSpinner(),
              const SizedBox(width: 16),
              Expanded(
                child: ValueListenableBuilder<String>(
                  valueListenable: status,
                  builder: (_, value, _) => Text('$value…'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    String? error;
    try {
      await SyncEngine.instance.rotateSyncKey(
        onProgress: (s) => status.value = s,
      );
    } catch (e) {
      error = e is SyncProtocolError ? e.message : '$e';
    }
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    AppToast.snack(
      context,
      SnackBar(
        content: Text(
          error == null
              ? 'Sync key changed'
              : 'Could not change the sync key: $error',
        ),
      ),
    );
    status.dispose();
  }
}
