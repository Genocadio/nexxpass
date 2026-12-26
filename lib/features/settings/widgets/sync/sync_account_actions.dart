part of '../../screens/sync_settings_screen.dart';

// Sync settings: revoke a device, turn sync off and rotate the sync key.

extension _SyncAccountActions on _SyncSettingsScreenState {
  Future<void> _confirmRevokeDevice(SyncDeviceSession device) async {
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
        final currentDeviceId = SettingsStore.syncDeviceId.isNotEmpty
            ? SettingsStore.syncDeviceId
            : SyncCrypto.instance.deviceId;
        final isSelf = device.deviceId == currentDeviceId;
        // Another device leaves the list at once; it comes back if the
        // server refuses.
        final before = _devices;
        if (!isSelf) {
          _setState(
            () => _devices = _devices
                .where((d) => d.deviceId != device.deviceId)
                .toList(),
          );
        }
        final Map<String, dynamic> resp;
        try {
          resp = await _syncClient.revokeDevice(device.deviceId);
        } catch (_) {
          if (mounted && !isSelf) _setState(() => _devices = before);
          rethrow;
        }
        if (isSelf) {
          final activeCount = _devices.where((d) => !d.isRevoked).length;
          final wasLastDevice =
              (resp['was_last_device'] as bool?) ?? (activeCount <= 1);
          final graceDays =
              (resp['deletion_grace_days'] as num?)?.toInt() ?? 10;
          if (wasLastDevice) {
            await SyncEngine.instance.disableSyncKeepLocalVault();
            if (mounted) {
              ref.read(syncEnabledProvider.notifier).state = false;
              AppToast.snack(
                context,
                SnackBar(
                  content: Text(
                    'Sync off. Server copy deleted in $graceDays days',
                  ),
                  behavior: SnackBarBehavior.floating,
                  duration: const Duration(seconds: 6),
                ),
              );
              if (widget.showAppBar && Navigator.of(context).canPop()) {
                Navigator.of(context).pop();
              }
            }
          } else {
            await SyncEngine.instance.handleDeviceRevoked(wipeLocalVault: true);
          }
          return;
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

    final activeDevices = devices.where((d) => !d.isRevoked).toList();
    final isLastDevice = activeDevices.length <= 1;
    final otherCount = activeDevices.length > 1 ? activeDevices.length - 1 : 0;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        actionsAlignment: MainAxisAlignment.center,
        title: Text(
          isLastDevice
              ? 'Turn Off Cloud Sync?'
              : 'Leave Sync & Erase This Device?',
          textAlign: TextAlign.center,
        ),
        content: Text(
          isLastDevice
              ? 'You are the only active device in this sync chain. Turning off sync will keep your local vault safe on this device and schedule all server sync data for permanent deletion in 10 days. You can still restore using your recovery file within 10 days.'
              : '$otherCount other ${otherCount == 1 ? 'device is' : 'devices are'} still connected to this sync account. Turning off sync will disconnect this device from the server, permanently erase the local vault on this device, and reset NexxPass to the setup screen.',
          textAlign: TextAlign.center,
        ),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: () => Navigator.of(ctx).pop(false),
            label: const Text('Cancel', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.cloud_off_rounded, size: 18),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            label: Text(
              isLastDevice ? 'Turn Off Sync' : 'Leave & Erase',
              maxLines: 1,
              softWrap: false,
            ),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    final currentDeviceId = SettingsStore.syncDeviceId.isNotEmpty
        ? SettingsStore.syncDeviceId
        : SyncCrypto.instance.deviceId;
    Map<String, dynamic>? serverResp;
    if (currentDeviceId.isNotEmpty && SettingsStore.syncRegisteredOnServer) {
      try {
        serverResp = await _syncClient.revokeDevice(currentDeviceId);
      } catch (e) {
        debugPrint(
          '[SyncSettings] Failed to notify server on sync opt-out: $e',
        );
      }
    }

    final wasLastDevice =
        (serverResp?['was_last_device'] as bool?) ?? isLastDevice;
    final graceDays =
        (serverResp?['deletion_grace_days'] as num?)?.toInt() ?? 10;

    if (wasLastDevice) {
      await SyncEngine.instance.disableSyncKeepLocalVault();
      if (mounted) {
        ref.read(syncEnabledProvider.notifier).state = false;
        AppToast.snack(
          context,
          SnackBar(
            content: Text('Sync off. Server copy deleted in $graceDays days'),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 6),
          ),
        );
        if (widget.showAppBar && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      }
    } else {
      await SyncEngine.instance.handleDeviceRevoked(wipeLocalVault: true);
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
