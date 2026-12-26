part of '../../screens/sync_settings_screen.dart';

// Sync settings: the connected-devices list and its formatting helpers.

extension _SyncDevicesList on _SyncSettingsScreenState {
  IconData _getDeviceIcon(String label) {
    final lower = label.toLowerCase();
    if (lower.contains('phone') ||
        lower.contains('android') ||
        lower.contains('iphone') ||
        lower.contains('mobile') ||
        lower.contains('pixel') ||
        lower.contains('galaxy') ||
        lower.contains('s24') ||
        lower.contains('emulator')) {
      return Icons.smartphone_rounded;
    }
    if (lower.contains('mac') ||
        lower.contains('pc') ||
        lower.contains('laptop') ||
        lower.contains('desktop') ||
        lower.contains('windows') ||
        lower.contains('linux')) {
      return Icons.laptop_rounded;
    }
    if (lower.contains('tablet') || lower.contains('ipad')) {
      return Icons.tablet_mac_rounded;
    }
    return Icons.devices_rounded;
  }

  String _formatLastSyncTime(String? isoString) {
    if (isoString == null || isoString.isEmpty) return 'Never';
    try {
      final dt = DateTime.parse(isoString).toLocal();
      final diff = DateTime.now().difference(dt);
      if (diff.inSeconds < 60) return 'Just now';
      if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
      if (diff.inHours < 24) return '${diff.inHours}h ago';
      return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} '
          '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return 'Unknown';
    }
  }

  String _formatLastSynced(int? timestamp) {
    if (timestamp == null || timestamp == 0) return 'Never';
    final now = DateTime.now().millisecondsSinceEpoch;
    final diffSec = (now - timestamp) ~/ 1000;
    if (diffSec < 60) return 'Just now';
    if (diffSec < 3600) return '${diffSec ~/ 60}m ago';
    if (diffSec < 86400) return '${diffSec ~/ 3600}h ago';
    return DateTime.fromMillisecondsSinceEpoch(timestamp)
        .toLocal()
        .toString()
        .split('.')[0];
  }

  Widget _buildDevicesList(ThemeData theme, bool isDark, Color primaryBlack) {
    if (_loadingDevices) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: RoundedSpinner(strokeWidth: 2),
          ),
        ),
      );
    }

    final currentDeviceId = SettingsStore.syncDeviceId.isNotEmpty
        ? SettingsStore.syncDeviceId
        : SyncCrypto.instance.deviceId;

    final visibleDevices = _devices.where((d) => !d.isRevoked).toList();

    if (visibleDevices.isEmpty) {
      final isMac = isMacOSUi;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: SettingsIconBadge(
          icon: isMac ? Icons.laptop_mac_rounded : Icons.smartphone_rounded,
        ),
        title: Text(
          isMac ? 'This Mac' : 'This Device',
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
        ),
        subtitle: Text(
          _devicesError != null ? 'Local session • Offline' : 'Active session',
          style: TextStyle(
            fontSize: 12,
            color: primaryBlack.withValues(alpha: 0.65),
          ),
        ),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: AppColors.success.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Text(
            'Current',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: AppColors.stateText(
                AppColors.success,
                isDark: Theme.of(context).brightness == Brightness.dark,
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      children: [
        for (var i = 0; i < visibleDevices.length; i++) ...[
          if (i > 0) const Divider(height: 1, indent: 52),
          _buildDeviceTile(
            visibleDevices[i],
            currentDeviceId,
            theme,
            primaryBlack,
          ),
        ],
      ],
    );
  }

  Widget _buildDeviceTile(
    SyncDeviceSession device,
    String currentDeviceId,
    ThemeData theme,
    Color primaryBlack,
  ) {
    final isThisDevice = device.deviceId == currentDeviceId;
    final hasSynced = device.firstSyncAt?.isNotEmpty == true;
    final syncStatus = !hasSynced
        ? 'Not synced'
        : device.accountHighWatermark == null
        ? 'Status unavailable'
        : device.lastSeenSeq >= device.accountHighWatermark!
        ? 'Up to date'
        : 'Behind';
    final syncStatusColor = switch (syncStatus) {
      'Up to date' => AppColors.success,
      'Behind' => AppColors.warningStrong,
      _ => Colors.grey,
    };
    final lastSyncAt = device.lastSeenAt ?? device.firstSyncAt;
    final lastSyncLabel = hasSynced
        ? 'Last synced ${_formatLastSyncTime(lastSyncAt)}'
        : 'Never synced';

    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: SettingsIconBadge(
        icon: _getDeviceIcon(device.deviceLabel),
        color: isThisDevice ? theme.colorScheme.primary : null,
      ),
      title: Text(
        isThisDevice
            ? '${device.deviceLabel} (This device)'
            : device.deviceLabel,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
      ),
      subtitle: Text(
        device.isRevoked ? 'Revoked session' : lastSyncLabel,
        style: TextStyle(
          fontSize: 12,
          color: device.isRevoked
              ? theme.colorScheme.error
              : primaryBlack.withValues(alpha: 0.65),
        ),
      ),
      trailing: device.isRevoked
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              child: const Text(
                'Revoked',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey,
                ),
              ),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: syncStatusColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Text(
                    syncStatus,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: syncStatusColor,
                    ),
                  ),
                ),
                if (!isThisDevice)
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 40,
                      height: 40,
                    ),
                    icon: Icon(
                      Icons.remove_circle_outline,
                      color: theme.colorScheme.error,
                      size: 20,
                    ),
                    tooltip: 'Revoke Device Session',
                    onPressed: () => _confirmRevokeDevice(device),
                  ),
              ],
            ),
    );
  }
}
