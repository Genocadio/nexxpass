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

/// Central management screen for Cloud Sync, active pairings, and server configuration.
///
/// Collects all synchronization and multi-device pairing options into a unified,
/// clean view, free of redundant testing controls.
class SyncSettingsScreen extends ConsumerStatefulWidget {
  final SyncClient? syncClient;
  final bool showAppBar;

  const SyncSettingsScreen({
    super.key,
    this.syncClient,
    this.showAppBar = true,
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
    _loadDevices();
  }

  @override
  void dispose() {
    SyncEngine.instance.stateNotifier.removeListener(_handleSyncStateChanged);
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
      unawaited(_loadDevices());
    }
  }

  Future<void> _loadDevices() async {
    if (!mounted) return;
    setState(() {
      _loadingDevices = true;
      _devicesError = null;
    });

    try {
      final list = await _syncClient.listDevices();
      if (mounted) {
        setState(() {
          _devices = list;
          _loadingDevices = false;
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
          _devicesError = e.toString();
          _loadingDevices = false;
        });
      }
    }
  }

  Future<bool> _authenticateForPairing() async {
    // 1. Try biometric if available & enrolled
    final canBiometric =
        ref.read(biometricAvailableProvider) &&
        ref.read(biometricEnrolledProvider);
    if (canBiometric) {
      try {
        final service = ref.read(biometricUnlockServiceProvider);
        final verified = await service.verify();
        if (verified) return true;
      } catch (_) {}
    }

    if (!mounted) return false;

    // 2. Prompt for master password
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => const _PairingAuthDialog(),
    );
    if (password == null || password.isEmpty) return false;

    try {
      final bytes = encodeMasterPassword(password);
      await VaultService.instance.verifyMasterPassword(bytes);
      return true;
    } catch (_) {
      if (mounted) {
        AppToast.snack(
          context,
          const SnackBar(
            content: Text('Incorrect master password.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return false;
    }
  }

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
              foregroundColor: Colors.white,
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
        final resp = await _syncClient.revokeDevice(device.deviceId);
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
        await _loadDevices();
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

  Future<void> _manualSync() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);

    AppToast.snack(
      context,
      const SnackBar(content: Text('Syncing…'), duration: Duration(seconds: 2)),
    );

    await SyncEngine.instance.triggerSync(silent: false);

    if (mounted) {
      setState(() => _isSyncing = false);
    }
  }

  Future<bool> _ensureSyncReadyForPairing() async {
    if (!SettingsStore.syncEnabled) {
      if (mounted) {
        AppToast.snack(
          context,
          const SnackBar(
            content: Text('Set up sync here first'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return false;
    }
    if (!SettingsStore.syncRegisteredOnServer ||
        SettingsStore.syncAccountId.isEmpty ||
        SettingsStore.syncVaultKey.isEmpty) {
      await SyncEngine.instance.triggerSync(silent: false);
      if (!SettingsStore.syncRegisteredOnServer ||
          SettingsStore.syncAccountId.isEmpty ||
          SettingsStore.syncVaultKey.isEmpty) {
        if (mounted) {
          AppToast.snack(
            context,
            const SnackBar(
              content: Text('Not registered yet. Run Sync Now first'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return false;
      }
    }
    return true;
  }

  Future<void> _launchQrPairing() async {
    final ready = await _ensureSyncReadyForPairing();
    if (!ready || !mounted) return;

    final authenticated = await _authenticateForPairing();
    if (!authenticated || !mounted) return;

    final scanned = await QrScanner.instance.scanSync(context);
    if (scanned == null || scanned.isEmpty || !mounted) return;

    final trimmed = scanned.trim();
    try {
      final uri = Uri.parse(trimmed);
      // Check for incoming pairing request from a new device
      if (uri.host == 'pair-request' ||
          uri.path == 'pair-request' ||
          uri.queryParameters.containsKey('device_id')) {
        final newDeviceId = uri.queryParameters['device_id'] ?? '';
        final newDeviceLabel = uri.queryParameters['label'] ?? 'New Device';
        final edPub = uri.queryParameters['ed_pub'];
        final xPub = uri.queryParameters['x_pub'];

        if (newDeviceId.isEmpty) {
          if (mounted) {
            AppToast.snack(
              context,
              const SnackBar(
                content: Text('Invalid pairing code'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }

        if (mounted) {
          await showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => _PairingAnimationDialog(
              deviceId: newDeviceId,
              deviceLabel: newDeviceLabel,
              deviceEd25519Pub: edPub,
              deviceX25519Pub: xPub,
              syncClient: _syncClient,
            ),
          );
          await _loadDevices();
          return;
        }
      }

      // Legacy or direct pairing credentials
      String? serverUrl;
      String? accountId;
      if (uri.queryParameters.containsKey('server')) {
        serverUrl = uri.queryParameters['server'];
      } else if (uri.host.isNotEmpty &&
          (uri.scheme == 'http' || uri.scheme == 'https')) {
        serverUrl =
            '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
      }
      accountId =
          uri.queryParameters['account'] ?? uri.queryParameters['account_id'];

      // Reject untrusted server redirection via pairing QR code (§14)
      if (serverUrl != null && serverUrl.isNotEmpty) {
        final configuredUrl = SettingsStore.syncServerUrl.replaceAll(
          RegExp(r'/+$'),
          '',
        );
        final incomingUrl = serverUrl.replaceAll(RegExp(r'/+$'), '');
        if (configuredUrl.isNotEmpty && configuredUrl != incomingUrl) {
          if (mounted) {
            AppToast.snack(
              context,
              SnackBar(
                content: Text('Pairing refused: different server'),
                backgroundColor: Theme.of(context).colorScheme.error,
              ),
            );
          }
          return;
        }
      }
      if (accountId != null && accountId.isNotEmpty) {
        SettingsStore.syncAccountId = accountId;
      }

      if (mounted) {
        AppToast.snack(
          context,
          const SnackBar(
            content: Text('Device paired. Syncing…'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      await SyncEngine.instance.triggerSync(silent: false);
    } catch (e) {
      if (mounted) {
        AppToast.snack(
          context,
          SnackBar(content: Text('Failed to parse pairing code: $e')),
        );
      }
    }
  }

  Future<void> _showPairingInviteQrDialog() async {
    final ready = await _ensureSyncReadyForPairing();
    if (!ready || !mounted) return;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _PairingInviteQrDialog(syncClient: _syncClient),
    );
    await _loadDevices();
  }

  void _showExportRecoveryDialog() {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const ExportAccountRecoveryDialog(),
    );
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
              foregroundColor: Colors.white,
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
                subtitle: const Text(
                  'Encrypted backup file protected by master password',
                  style: TextStyle(fontSize: 12),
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
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const SettingsSectionHeader(title: 'CONNECTED DEVICES & SESSIONS'),
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: IconButton(
                icon: const Icon(Icons.refresh, size: 18),
                tooltip: 'Refresh Sessions',
                onPressed: _loadingDevices ? null : _loadDevices,
              ),
            ),
          ],
        ),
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
      final accent = MacosUiTokens.accent(isDark);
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
                subtitle: 'Encrypted backup file protected by master password',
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
                IconButton(
                  icon: const Icon(CupertinoIcons.refresh, size: 15),
                  tooltip: 'Refresh devices',
                  visualDensity: VisualDensity.compact,
                  onPressed: _loadingDevices ? null : _loadDevices,
                ),
                const SizedBox(width: 4),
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
                                color: Colors.white,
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
          child: const Text(
            'Current',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: AppColors.success,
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

class _PairingAnimationDialog extends StatefulWidget {
  final String deviceId;
  final String deviceLabel;
  final String? deviceEd25519Pub;
  final String? deviceX25519Pub;
  final SyncClient syncClient;

  const _PairingAnimationDialog({
    required this.deviceId,
    required this.deviceLabel,
    this.deviceEd25519Pub,
    this.deviceX25519Pub,
    required this.syncClient,
  });

  @override
  State<_PairingAnimationDialog> createState() =>
      _PairingAnimationDialogState();
}

class _PairingAnimationDialogState extends State<_PairingAnimationDialog>
    with SingleTickerProviderStateMixin {
  late AnimationController _animCtrl;
  bool _loading = true;
  bool _approving = false;
  bool _approved = false;
  String? _error;
  String? _pairingId;
  String? _expiresAt;
  String? _sasCode;

  @override
  void initState() {
    super.initState();
    _animCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);

    _initChallenge();
  }

  @override
  void dispose() {
    _animCtrl.dispose();
    super.dispose();
  }

  Future<void> _initChallenge() async {
    if (widget.deviceEd25519Pub == null || widget.deviceX25519Pub == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Invalid pairing request: device public keys are missing.';
        });
      }
      return;
    }

    try {
      final challenge = await widget.syncClient.createPairingChallenge(
        targetAccountId: SyncCrypto.instance.accountIdBase64Url,
        deviceId: widget.deviceId,
        deviceEd25519Pub: widget.deviceEd25519Pub!,
        deviceX25519Pub: widget.deviceX25519Pub!,
        deviceLabel: widget.deviceLabel,
      );

      final pairingId = challenge['pairing_id'] as String;
      final expiresAt = challenge['expires_at'] as String;

      final code = SyncCrypto.computePairingVerificationCode(
        pairingId: pairingId,
        accountId: SyncCrypto.instance.accountId,
        deviceId: widget.deviceId,
        deviceEd25519Pub: SyncCrypto.decodeBase64Url(widget.deviceEd25519Pub!),
        deviceX25519Pub: SyncCrypto.decodeBase64Url(widget.deviceX25519Pub!),
      );

      if (mounted) {
        setState(() {
          _pairingId = pairingId;
          _expiresAt = expiresAt;
          _sasCode = code;
          _loading = false;
        });
      }

      // Source device scanned target's QR directly: approve immediately without
      // an extra confirmation round-trip.
      await _approvePairing(directScan: true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _approvePairing({bool directScan = false}) async {
    if (_pairingId == null || _expiresAt == null) return;

    setState(() {
      _approving = true;
      _error = null;
    });

    try {
      final syncKey = SyncCrypto.instance.getSyncKey(
        keyVersion: SyncCrypto.activeKeyVersion,
      );
      final wrapBytes = await SyncCrypto.instance.wrapForDevice(
        syncKey: syncKey,
        deviceX25519Pub: SyncCrypto.decodeBase64Url(widget.deviceX25519Pub!),
        deviceId: widget.deviceId,
        keyVersion: SyncCrypto.activeKeyVersion,
      );
      final wrapB64u = SyncCrypto.base64UrlNoPad(wrapBytes);

      await widget.syncClient.approvePairing(
        pairingId: _pairingId!,
        accountId: SyncCrypto.instance.accountIdBase64Url,
        deviceId: widget.deviceId,
        deviceEd25519Pub: widget.deviceEd25519Pub!,
        deviceX25519Pub: widget.deviceX25519Pub!,
        expiry: _expiresAt!,
        activeKeyVersion: SyncCrypto.activeKeyVersion,
        wrap: wrapB64u,
      );

      final identityPrivateKey =
          SyncCrypto.instance.identityPrivateKeyBase64Url;
      final relayPayload = {
        'pairing_id': _pairingId!,
        'account_id': SyncCrypto.instance.accountIdBase64Url,
        'key_version': SyncCrypto.activeKeyVersion,
        'wrap': wrapB64u,
        if (directScan) 'direct_scan': true,
        if (identityPrivateKey.isNotEmpty)
          'identity_private_key': identityPrivateKey,
      };

      final encRelay = await SyncCrypto.encryptPairingPayloadWithPublicKey(
        remoteX25519PubB64u: widget.deviceX25519Pub!,
        payload: relayPayload,
        pairingId: _pairingId!,
        deviceId: widget.deviceId,
      );

      await widget.syncClient.submitPairingRelay(
        deviceId: widget.deviceId,
        encryptedPayload: encRelay,
      );

      if (mounted) {
        setState(() {
          _approving = false;
          _approved = true;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _approving = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    return Dialog(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_loading || _approving) ...[
              Center(
                child: AnimatedBuilder(
                  animation: _animCtrl,
                  builder: (context, child) {
                    return Container(
                      width: 90,
                      height: 90,
                      decoration: BoxDecoration(
                        borderRadius: AppRadius.radiusSm,
                        color: theme.colorScheme.primary.withValues(
                          alpha: 0.10 + 0.12 * _animCtrl.value,
                        ),
                        border: Border.all(
                          color: theme.colorScheme.primary.withValues(
                            alpha: 0.3 + 0.35 * _animCtrl.value,
                          ),
                          width: 2.5 + 2 * _animCtrl.value,
                        ),
                      ),
                      child: Center(
                        child: Icon(
                          Icons.devices_rounded,
                          size: 40,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 20),
              Text(
                _approving
                    ? 'Approving ${widget.deviceLabel}...'
                    : 'Connecting with ${widget.deviceLabel}...',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                _approving
                    ? 'Encrypting vault sync key and authorizing device...'
                    : 'Requesting secure pairing challenge from server...',
                style: TextStyle(
                  fontSize: 13,
                  color: primaryBlack.withValues(alpha: 0.65),
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              Center(
                child: TextButton.icon(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () => Navigator.of(context).pop(),
                  label: const Text('Cancel', maxLines: 1, softWrap: false),
                ),
              ),
            ] else if (_error != null) ...[
              Center(
                child: Icon(
                  Icons.error_outline_rounded,
                  color: theme.colorScheme.error,
                  size: 54,
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Pairing Failed',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(fontSize: 13, color: theme.colorScheme.error),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              Center(
                child: FilledButton.icon(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () => Navigator.of(context).pop(),
                  label: const Text('Close', maxLines: 1, softWrap: false),
                ),
              ),
            ] else if (_approved) ...[
              Center(
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.radiusSm,
                    color: AppColors.success.withValues(alpha: 0.15),
                  ),
                  child: const Icon(
                    Icons.check_circle_rounded,
                    color: AppColors.success,
                    size: 44,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Device Enrolled!',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Pairing approved for "${widget.deviceLabel}"! The device is now authorized and will receive your synced vault.',
                style: TextStyle(
                  fontSize: 13,
                  color: primaryBlack.withValues(alpha: 0.7),
                  height: 1.35,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              Center(
                child: FilledButton.icon(
                  icon: const Icon(Icons.check_rounded, size: 18),
                  onPressed: () => Navigator.of(context).pop(),
                  label: const Text('Done', maxLines: 1, softWrap: false),
                ),
              ),
            ] else ...[
              // Comparison & Approval state
              Center(
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.radiusSm,
                    color: theme.colorScheme.primary.withValues(alpha: 0.12),
                  ),
                  child: Icon(
                    Icons.security_rounded,
                    color: theme.colorScheme.primary,
                    size: 36,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Pairing Request',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                'Pairing with "${widget.deviceLabel}"',
                style: TextStyle(
                  fontSize: 13,
                  color: primaryBlack.withValues(alpha: 0.7),
                  height: 1.35,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              if (_sasCode != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: theme.colorScheme.primary.withValues(alpha: 0.25),
                      width: 1.5,
                    ),
                  ),
                  child: Center(child: PairingCodeView(_sasCode!, size: 30)),
                ),
              const SizedBox(height: 12),
              Text(
                'It shows the same code.',
                style: TextStyle(
                  fontSize: 11,
                  color: primaryBlack.withValues(alpha: 0.5),
                  fontStyle: FontStyle.italic,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => Navigator.of(context).pop(),
                      label: const Text(
                        'Reject',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.check_rounded, size: 18),
                      onPressed: _approvePairing,
                      label: const Text(
                        'Approve',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PairingMasterPasswordDialog extends StatefulWidget {
  const _PairingMasterPasswordDialog();

  @override
  State<_PairingMasterPasswordDialog> createState() =>
      _PairingMasterPasswordDialogState();
}

class _PairingMasterPasswordDialogState
    extends State<_PairingMasterPasswordDialog> {
  final _controller = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      actionsAlignment: MainAxisAlignment.end,
      clipBehavior: Clip.antiAlias,
      title: const Row(
        children: [
          Icon(Icons.shield_outlined, size: 24),
          SizedBox(width: 10),
          Text('Verify Master Password', style: TextStyle(fontSize: 18)),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Enter your master password to authorize this sensitive sync operation:',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _controller,
            obscureText: _obscure,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Master Password',
              prefixIcon: const Icon(Icons.key_rounded, size: 20),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 20,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
            ),
            onSubmitted: (_) {
              final pwd = _controller.text;
              if (pwd.isNotEmpty) Navigator.of(context).pop(pwd);
            },
          ),
        ],
      ),
      actions: [
        TextButton.icon(
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: () => Navigator.of(context).pop(),
          label: const Text('Cancel', maxLines: 1, softWrap: false),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.verified_user_outlined, size: 18),
          onPressed: () {
            final pwd = _controller.text;
            if (pwd.isNotEmpty) Navigator.of(context).pop(pwd);
          },
          label: const Text('Verify', maxLines: 1, softWrap: false),
        ),
      ],
    );
  }
}

class _PairingAuthDialog extends _PairingMasterPasswordDialog {
  const _PairingAuthDialog();
}

/// Interactive Pairing QR dialog displayed on an active (source) device —
/// especially desktop macOS — so a new device can scan it, send a join
/// request, and be confirmed by the active device before joining the sync chain.
class _PairingInviteQrDialog extends StatefulWidget {
  final SyncClient syncClient;

  const _PairingInviteQrDialog({required this.syncClient});

  @override
  State<_PairingInviteQrDialog> createState() => _PairingInviteQrDialogState();
}

class _PairingInviteQrDialogState extends State<_PairingInviteQrDialog> {
  late final String _inviteId;
  late final String _inviteUri;
  Timer? _pollTimer;
  bool _checking = false;
  Map<String, dynamic>? _incomingRequest;
  String? _sasCode;
  bool _approving = false;
  bool _approved = false;
  String? _error;
  bool _mismatch = false;

  @override
  void initState() {
    super.initState();
    _inviteId = const Uuid().v4();
    final accountId = SyncCrypto.instance.accountIdBase64Url;
    _inviteUri =
        'nexxpass://pair-invite?account=${Uri.encodeComponent(accountId)}&invite_id=${Uri.encodeComponent(_inviteId)}';
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _pollIncomingRequest(),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _pollIncomingRequest() async {
    if (!mounted ||
        _checking ||
        _incomingRequest != null ||
        _approving ||
        _approved) {
      return;
    }
    _checking = true;
    try {
      final pending = await widget.syncClient.listPendingPairingsForInvite(
        _inviteId,
      );
      if (pending.isNotEmpty && mounted) {
        final req = pending.first;
        final pairingId = req['pairing_id'] as String;
        final deviceId = req['device_id'] as String;
        final edPub = req['device_ed25519_pub'] as String;
        final xPub = req['device_x25519_pub'] as String;
        final code = SyncCrypto.computePairingVerificationCode(
          pairingId: pairingId,
          accountId: SyncCrypto.instance.accountId,
          deviceId: deviceId,
          deviceEd25519Pub: SyncCrypto.decodeBase64Url(edPub),
          deviceX25519Pub: SyncCrypto.decodeBase64Url(xPub),
        );
        _pollTimer?.cancel();
        setState(() {
          _incomingRequest = req;
          _sasCode = code;
        });
      }
    } catch (_) {
      // Transient poll errors are ignored until the user closes the dialog.
    } finally {
      _checking = false;
    }
  }

  Future<void> _approveIncoming() async {
    final req = _incomingRequest;
    if (req == null || _approving) return;
    setState(() {
      _approving = true;
      _error = null;
    });
    try {
      final pairingId = req['pairing_id'] as String;
      final deviceId = req['device_id'] as String;
      final edPub = req['device_ed25519_pub'] as String;
      final xPub = req['device_x25519_pub'] as String;
      final expiresAt = req['expires_at'] as String;

      final syncKey = SyncCrypto.instance.getSyncKey(
        keyVersion: SyncCrypto.activeKeyVersion,
      );
      final wrapBytes = await SyncCrypto.instance.wrapForDevice(
        syncKey: syncKey,
        deviceX25519Pub: SyncCrypto.decodeBase64Url(xPub),
        deviceId: deviceId,
        keyVersion: SyncCrypto.activeKeyVersion,
      );
      final wrapB64u = SyncCrypto.base64UrlNoPad(wrapBytes);

      await widget.syncClient.approvePairing(
        pairingId: pairingId,
        accountId: SyncCrypto.instance.accountIdBase64Url,
        deviceId: deviceId,
        deviceEd25519Pub: edPub,
        deviceX25519Pub: xPub,
        expiry: expiresAt,
        activeKeyVersion: SyncCrypto.activeKeyVersion,
        wrap: wrapB64u,
      );

      final identityPrivateKey =
          SyncCrypto.instance.identityPrivateKeyBase64Url;
      final relayPayload = {
        'pairing_id': pairingId,
        'account_id': SyncCrypto.instance.accountIdBase64Url,
        'key_version': SyncCrypto.activeKeyVersion,
        'wrap': wrapB64u,
        if (identityPrivateKey.isNotEmpty)
          'identity_private_key': identityPrivateKey,
      };
      final encRelay = await SyncCrypto.encryptPairingPayloadWithPublicKey(
        remoteX25519PubB64u: xPub,
        payload: relayPayload,
        pairingId: pairingId,
        deviceId: deviceId,
      );
      await widget.syncClient.submitPairingRelay(
        deviceId: deviceId,
        encryptedPayload: encRelay,
      );

      if (mounted) {
        setState(() {
          _approving = false;
          _approved = true;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _approving = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);
    final deviceLabel =
        (_incomingRequest?['device_label'] as String?) ?? 'New Device';

    return Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        // Scrolls on a short window instead of cutting off the QR.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_approved) ...[
                Center(
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      borderRadius: AppRadius.radiusSm,
                      color: AppColors.success.withValues(alpha: 0.15),
                    ),
                    child: const Icon(
                      Icons.check_circle_rounded,
                      color: AppColors.success,
                      size: 44,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'Device Enrolled!',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  '"$deviceLabel" has been approved and will now sync your vault.',
                  style: TextStyle(
                    fontSize: 13,
                    color: primaryBlack.withValues(alpha: 0.7),
                    height: 1.35,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Done'),
                ),
              ] else if (_mismatch) ...[
                const Text(
                  'Pairing cancelled',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  'The code did not match, so "$deviceLabel" was not added. '
                  'If it was yours, start again on that device.',
                  style: TextStyle(
                    fontSize: 13,
                    color: primaryBlack.withValues(alpha: 0.7),
                    height: 1.35,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Close'),
                ),
              ] else if (_incomingRequest != null) ...[
                const Text(
                  'Confirm new device',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                Text(
                  'Tap the code shown on "$deviceLabel"',
                  style: TextStyle(
                    fontSize: 13,
                    color: primaryBlack.withValues(alpha: 0.7),
                    height: 1.35,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                if (_sasCode != null)
                  AnimatedOpacity(
                    duration: const Duration(milliseconds: 150),
                    opacity: _approving ? 0.5 : 1,
                    child: PairingCodeChoices(
                      code: _sasCode!,
                      enabled: !_approving,
                      onPicked: (matched) {
                        if (matched) {
                          _approveIncoming();
                        } else {
                          setState(() => _mismatch = true);
                        }
                      },
                    ),
                  ),
                if (_approving) ...[
                  const SizedBox(height: 12),
                  const Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: RoundedSpinner(strokeWidth: 2),
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: theme.colorScheme.error,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ] else ...[
                const Row(
                  children: [
                    Icon(Icons.devices_rounded, size: 24),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Pair New Device',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'On your new device, choose Existing Account → Scan QR Code and point the camera here. You will confirm the request on this device before it joins.',
                  style: TextStyle(
                    fontSize: 13,
                    color: primaryBlack.withValues(alpha: 0.7),
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 18),
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.08),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: QrImageView(
                      data: _inviteUri,
                      version: QrVersions.auto,
                      size: 200,
                      backgroundColor: Colors.white,
                      semanticsLabel: 'Interactive device pairing QR code',
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: RoundedSpinner(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Waiting for new device to scan...',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
