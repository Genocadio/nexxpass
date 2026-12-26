import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/settings_store.dart';
import '../../../services/qr_scanner.dart';
import '../../../services/sync/sync_client.dart';
import '../../../services/sync/sync_crypto.dart';
import '../../../services/sync/sync_engine.dart';
import '../../../services/sync/sync_protocol_error.dart';
import '../../../services/sync/sync_lease.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../biometric/providers/biometric_providers.dart';
import '../providers/settings_provider.dart';
import '../widgets/export_account_recovery_dialog.dart';
import '../widgets/settings_frosted_widgets.dart';
import '../../../app/tokens.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/pairing_code.dart';
import '../../../widgets/rounded_spinner.dart';
import '../../../widgets/app_switch.dart';
import '../../../services/offboarding_service.dart';
import '../widgets/offboarding_dialogs.dart';

part '../widgets/sync/sync_pairing_actions.dart';
part '../widgets/sync/sync_account_actions.dart';
part '../widgets/sync/sync_devices_list.dart';
part '../widgets/sync/sync_pairing_dialog.dart';
part '../widgets/sync/sync_pairing_auth_dialog.dart';
part '../widgets/sync/sync_invite_qr_dialog.dart';

/// Central management screen for Cloud Sync, active pairings, and server configuration.
///
/// Collects all synchronization and multi-device pairing options into a unified,
/// clean view, free of redundant testing controls.
class SyncSettingsScreen extends ConsumerStatefulWidget {
  final SyncClient? syncClient;
  final bool showAppBar;

  /// Opens "Add device" (the invite code) once the screen is up: the sync
  /// wizard's next step.
  final bool openAddDevice;

  const SyncSettingsScreen({
    super.key,
    this.syncClient,
    this.showAppBar = true,
    this.openAddDevice = false,
  });

  @override
  ConsumerState<SyncSettingsScreen> createState() => _SyncSettingsScreenState();
}

class _SyncSettingsScreenState extends ConsumerState<SyncSettingsScreen> {
  late final SyncClient _syncClient;
  bool _ownsClient = false;
  List<SyncDeviceSession> _devices = [];
  bool _loadingDevices = true;
  String? _devicesError;
  bool _isSyncing = false;
  SyncState? _lastObservedSyncState;

  /// Part-file extensions cannot call the protected [setState]; they call
  /// this instead.
  void _setState(VoidCallback fn) => setState(fn);

  /// The device list keeps itself current, with no refresh button: after
  /// every sync, when the app comes back to the front, and once a minute
  /// while this screen is open. Background reloads never blank the list.
  static const _devicesPollInterval = Duration(seconds: 60);
  Timer? _devicesPoll;
  Timer? _devicesRetry;
  int _devicesRetries = 0;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lastObservedSyncState = SyncEngine.instance.stateNotifier.value;
    SyncEngine.instance.stateNotifier.addListener(_handleSyncStateChanged);
    if (widget.syncClient != null) {
      _syncClient = widget.syncClient!;
    } else {
      _syncClient = SyncClient();
      _ownsClient = true;
    }
    _lifecycle = AppLifecycleListener(
      onResume: () => unawaited(_loadDevices(quiet: true)),
    );
    _devicesPoll = Timer.periodic(
      _devicesPollInterval,
      (_) => unawaited(_loadDevices(quiet: true)),
    );
    _loadDevices();
    if (widget.openAddDevice) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_showPairingInviteQrDialog());
      });
    }
  }

  /// The recovery file row's subtitle: when it was saved, or a warning.
  String get _recoveryFileStatus {
    final saved = SettingsStore.recoveryFileSavedAt;
    if (saved == null) {
      return 'Not saved yet. Without it, losing every device loses this vault.';
    }
    final date = MaterialLocalizations.of(context).formatShortDate(saved);
    return 'Saved $date. Encrypted with your '
        'master password';
  }

  @override
  void dispose() {
    SyncEngine.instance.stateNotifier.removeListener(_handleSyncStateChanged);
    _lifecycle.dispose();
    _devicesPoll?.cancel();
    _devicesRetry?.cancel();
    if (_ownsClient) {
      _syncClient.close();
    }
    super.dispose();
  }

  void _handleSyncStateChanged() {
    final state = SyncEngine.instance.stateNotifier.value;
    final previousState = _lastObservedSyncState;
    _lastObservedSyncState = state;
    if (previousState == SyncState.syncing && state != SyncState.syncing) {
      unawaited(_loadDevices(quiet: true));
    }
  }

  /// A failed load tries again on its own, more slowly each time.
  void _scheduleDevicesRetry() {
    _devicesRetry?.cancel();
    if (_devicesRetries >= 4) return;
    _devicesRetries++;
    _devicesRetry = Timer(Duration(seconds: 2 << _devicesRetries), () {
      unawaited(_loadDevices(quiet: true));
    });
  }

  Future<void> _loadDevices({bool quiet = false}) async {
    if (!mounted) return;
    // Background reloads overlap neither each other nor a visible load.
    if (quiet && _loadingDevices) return;
    final showSpinner = !quiet || _devices.isEmpty;
    setState(() {
      _loadingDevices = showSpinner;
      if (!quiet) _devicesError = null;
    });

    try {
      final list = await _syncClient.listDevices();
      _devicesRetries = 0;
      if (mounted) {
        setState(() {
          _devices = list;
          _loadingDevices = false;
          _devicesError = null;
        });
      }
    } catch (e) {
      if (SyncEngine.isDeviceRevokedOrUnauthorized(e)) {
        await SyncEngine.instance.handleDeviceRevoked();
        if (mounted) {
          ref.read(syncEnabledProvider.notifier).state = false;
          setState(() {
            _devices = [];
            _devicesError = 'This device session has been revoked. Please re-pair to resume sync.';
            _loadingDevices = false;
          });
        }
        return;
      }
      if (mounted) {
        setState(() {
          // A background failure keeps the list that is already shown.
          if (!quiet || _devices.isEmpty) _devicesError = e.toString();
          _loadingDevices = false;
        });
        _scheduleDevicesRetry();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);
    final lastSynced = SettingsStore.syncLastSyncedAt;

    final body = ListView(
      padding: EdgeInsets.fromLTRB(
        0,
        widget.showAppBar ? floatingHeaderTopOffset(context) : 8,
        0,
        48,
      ),
      children: [
        // Actions & Pairing
        const SettingsSectionHeader(title: 'ACTIONS & PAIRING'),
        FrostedSettingsCard(
          child: Column(
            children: [
              ValueListenableBuilder<String>(
                valueListenable: SyncEngine.instance.progressNotifier,
                builder: (context, _, _) => ValueListenableBuilder<SyncState>(
                  valueListenable: SyncEngine.instance.stateNotifier,
                  builder: (context, syncState, _) {
                    String subtitleText;
                    Color? subtitleColor;
                    Widget badge;
                    switch (syncState) {
                      case SyncState.syncing:
                        final progress =
                            SyncEngine.instance.progressNotifier.value;
                        if (progress == 'seed') {
                          subtitleText =
                              'Preparing local vault • ${SettingsStore.syncSeedProgress}/${SettingsStore.syncSeedTotal}';
                        } else if (progress == 'pull') {
                          subtitleText =
                              'Downloading changes • ${SettingsStore.syncPullProgress} items';
                        } else if (progress == 'push') {
                          subtitleText = 'Uploading queued changes';
                        } else {
                          subtitleText = 'Syncing with cloud...';
                        }
                        badge = const SettingsIconBadge(
                          icon: Icons.sync_rounded,
                        );
                        break;
                      case SyncState.offline:
                        subtitleText = 'Offline • Network unreachable';
                        subtitleColor = AppColors.warningStrong;
                        badge = const SettingsIconBadge(
                          icon: Icons.cloud_off_rounded,
                          color: AppColors.warningStrong,
                        );
                        break;
                      case SyncState.error:
                        final reason =
                            SyncEngine.instance.lastErrorNotifier.value;
                        subtitleText = (reason != null && reason.isNotEmpty)
                            ? 'Sync Error • $reason'
                            : 'Sync Error • Decryption or server issue';
                        subtitleColor = theme.colorScheme.error;
                        badge = SettingsIconBadge(
                          icon: Icons.error_outline_rounded,
                          color: theme.colorScheme.error,
                        );
                        break;
                      case SyncState.idle when SyncLease.isExpired():
                        // Over 7 days without reaching the server: still
                        // usable, but changes and revocations from other
                        // devices may be missing.
                        subtitleText =
                            'No contact with the server for over 7 days • '
                            'Changes from other devices may be missing';
                        subtitleColor = AppColors.warningStrong;
                        badge = const SettingsIconBadge(
                          icon: Icons.history_toggle_off_rounded,
                          color: AppColors.warningStrong,
                        );
                        break;
                      case SyncState.idle:
                        final last = _formatLastSynced(lastSynced);
                        subtitleText = last == 'Never'
                            ? 'Not synced yet'
                            : last == 'Just now'
                            ? 'Up to date'
                            : 'Up to date • Last synced $last';
                        badge = const SettingsIconBadge(
                          icon: Icons.sync_rounded,
                        );
                        break;
                    }
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: badge,
                      title: const Text(
                        'Sync Now',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14.5,
                        ),
                      ),
                      subtitle: Text(
                        subtitleText,
                        style: TextStyle(
                          fontSize: 12,
                          color:
                              subtitleColor ??
                              (isDark ? Colors.white : const Color(0xFF111114))
                                  .withValues(alpha: 0.65),
                          fontWeight: subtitleColor != null
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                      trailing: syncState == SyncState.syncing || _isSyncing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: RoundedSpinner(strokeWidth: 2),
                            )
                          : const Icon(Icons.chevron_right, size: 20),
                      onTap: syncState == SyncState.syncing || _isSyncing
                          ? null
                          : _manualSync,
                    );
                  },
                ),
              ),
              const Divider(height: 1, indent: 52),
              // macOS shows pairing codes instead of scanning them.
              if (qrScanSupported) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const SettingsIconBadge(icon: Icons.qr_code_scanner),
                  title: const Text(
                    'Scan QR to Pair Device',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14.5,
                    ),
                  ),
                  subtitle: const Text(
                    'Pair with another device using camera scanner',
                    style: TextStyle(fontSize: 12),
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: _launchQrPairing,
                ),
                const Divider(height: 1, indent: 52),
              ],
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBadge(icon: Icons.devices_rounded),
                title: const Text(
                  'Show Pairing QR Code',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: const Text(
                  'Let a new device scan this code, then confirm its request here',
                  style: TextStyle(fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right, size: 20),
                onTap: _showPairingInviteQrDialog,
              ),
              const Divider(height: 1, indent: 52),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBadge(icon: Icons.shield_outlined),
                title: const Text(
                  'Export Account Recovery',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: Text(
                  _recoveryFileStatus,
                  key: const Key('sync_recovery_status'),
                  style: TextStyle(
                    fontSize: 12,
                    color: SettingsStore.recoveryFileSavedAt == null
                        ? AppColors.stateText(
                            AppColors.warningStrong,
                            isDark:
                                Theme.of(context).brightness == Brightness.dark,
                          )
                        : null,
                  ),
                ),
                trailing: const Icon(Icons.chevron_right, size: 20),
                onTap: _showExportRecoveryDialog,
              ),
              const Divider(height: 1, indent: 52),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBadge(icon: Icons.key_rounded),
                title: const Text(
                  'Change sync key',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                subtitle: const Text(
                  'Re-encrypt synced data with a new key, e.g. after losing a device',
                  style: TextStyle(fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right, size: 20),
                onTap: _confirmRotateSyncKey,
              ),
            ],
          ),
        ),

        const SizedBox(height: 8),

        // Section 2: Connected Devices & Sessions
        const SettingsSectionHeader(title: 'CONNECTED DEVICES & SESSIONS'),
        FrostedSettingsCard(
          child: _buildDevicesList(theme, isDark, primaryBlack),
        ),

        const SizedBox(height: 8),

        // Section 3: Turn Off Sync
        const SettingsSectionHeader(title: 'DISABLE SYNC'),
        FrostedSettingsCard(
          child: AppSwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: SettingsIconBadge(
              icon: Icons.cloud_off_outlined,
              color: theme.colorScheme.error,
            ),
            title: const Text(
              'Turn Off Sync',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
            ),
            subtitle: const Text(
              'Switch this vault back to local-only mode',
              style: TextStyle(fontSize: 12),
            ),
            value: true,
            onChanged: (_) => _confirmTurnOffSync(),
          ),
        ),

        const SizedBox(height: 24),
      ],
    );

    final isMacOS =
        !kIsWeb && (isMacOSUi || theme.platform == TargetPlatform.macOS);

    if (isMacOS && !widget.showAppBar) {
      final accent = MacosUiTokens.accentOf(context);
      final currentDeviceId = SettingsStore.syncDeviceId;
      final activeDevices = _devices.where((d) => !d.isRevoked).toList();

      final leftColumn = ListView(
        padding: const EdgeInsets.fromLTRB(36, 16, 36, 28),
        children: [
          Text(
            'Sync',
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
                title: 'Sync across devices',
                subtitle:
                    'End-to-end encrypted. Only your devices hold the keys.',
                trailing: AppSwitch(
                  value: true,
                  activeTrackColor: accent,
                  onChanged: (_) => _confirmTurnOffSync(),
                ),
              ),
              ValueListenableBuilder<SyncState>(
                valueListenable: SyncEngine.instance.stateNotifier,
                builder: (context, syncState, _) {
                  final syncing = syncState == SyncState.syncing || _isSyncing;
                  final statusText = syncing
                      ? 'Syncing encrypted changes…'
                      : syncState == SyncState.offline
                      ? 'Offline · will retry automatically'
                      : syncState == SyncState.error
                      ? 'Sync paused · tap Sync Now to retry'
                      : 'Last synced ${_formatLastSyncTime(SettingsStore.syncLastSyncedAt != null ? DateTime.fromMillisecondsSinceEpoch(SettingsStore.syncLastSyncedAt!).toIso8601String() : null)}';
                  return MacosSettingsRow(
                    title: 'Sync status',
                    subtitle: statusText,
                    trailing: MacosGlassPillButton(
                      label: syncing ? 'Syncing…' : 'Sync Now',
                      onPressed: syncing ? null : _manualSync,
                    ),
                  );
                },
              ),
              MacosSettingsRow(
                title: 'Export recovery file',
                subtitle: _recoveryFileStatus,
                trailing: MacosGlassPillButton(
                  label: 'Export…',
                  onPressed: _showExportRecoveryDialog,
                ),
              ),
              MacosSettingsRow(
                title: 'Change sync key',
                subtitle: 'Re-encrypt synced data with a new key',
                isLast: true,
                trailing: MacosGlassPillButton(
                  label: 'Change…',
                  onPressed: _confirmRotateSyncKey,
                ),
              ),
            ],
          ),
          MacosSectionLabel(
            'Devices',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton.icon(
                  onPressed: _showPairingInviteQrDialog,
                  icon: const Icon(CupertinoIcons.plus, size: 14),
                  label: const Text(
                    'Add Device',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: AppPalette.on(accent),
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.radiusSm,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    minimumSize: const Size(0, 32),
                  ),
                ),
              ],
            ),
          ),
          MacosSettingsCard(
            children: _loadingDevices && activeDevices.isEmpty
                ? const [
                    Padding(
                      padding: EdgeInsets.all(20),
                      child: Center(child: RoundedSpinner()),
                    ),
                  ]
                : activeDevices.isEmpty
                ? [
                    MacosSettingsRow(
                      title: 'This Mac',
                      subtitle: 'Active sync session',
                      isLast: true,
                      leading: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          borderRadius: AppRadius.radiusSm,
                          color: accent,
                        ),
                        child: Icon(
                          CupertinoIcons.desktopcomputer,
                          size: 16,
                          color: AppPalette.on(accent),
                        ),
                      ),
                    ),
                  ]
                : [
                    for (var i = 0; i < activeDevices.length; i++)
                      Builder(
                        builder: (context) {
                          final device = activeDevices[i];
                          final isThisDevice =
                              device.deviceId == currentDeviceId;
                          final lastSyncAt =
                              device.lastSeenAt ?? device.firstSyncAt;
                          return MacosSettingsRow(
                            title: isThisDevice
                                ? '${device.deviceLabel} · This Mac'
                                : device.deviceLabel,
                            subtitle: device.firstSyncAt?.isNotEmpty == true
                                ? 'Synced ${_formatLastSyncTime(lastSyncAt)}'
                                : 'Connected',
                            isLast: i == activeDevices.length - 1,
                            leading: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                borderRadius: AppRadius.radiusSm,
                                color: isThisDevice
                                    ? accent
                                    : (isDark
                                          ? AppPalette.raisedDark
                                          : const Color(0xFF5F5F64)),
                              ),
                              child: Icon(
                                _getDeviceIcon(device.deviceLabel),
                                size: 16,
                                color: isThisDevice
                                    ? MacosUiTokens.onAccentOf(context)
                                    : Colors.white,
                              ),
                            ),
                            trailing: isThisDevice
                                ? null
                                : MacosGlassPillButton(
                                    label: 'Remove',
                                    onPressed: () =>
                                        _confirmRevokeDevice(device),
                                  ),
                          );
                        },
                      ),
                  ],
          ),
        ],
      );

      return Material(color: Colors.transparent, child: leftColumn);
    }

    final Widget responsiveBody = body;

    if (!widget.showAppBar) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: responsiveBody,
      );
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: buildFrostedAppBar(context: context, title: 'Sync Settings'),
      body: responsiveBody,
    );
  }
}
