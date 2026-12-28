part of '../../screens/sync_settings_screen.dart';

// Sync settings: manual sync and device pairing (authenticate, QR scan,
// invite QR, recovery export).

extension _SyncPairingActions on _SyncSettingsScreenState {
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

  Future<void> _manualSync() async {
    if (_isSyncing) return;
    _setState(() => _isSyncing = true);

    AppToast.snack(
      context,
      const SnackBar(content: Text('Syncing…'), duration: Duration(seconds: 2)),
    );

    await SyncEngine.instance.triggerSync(silent: false);

    if (mounted) {
      _setState(() => _isSyncing = false);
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
        // Keys the credentials sent back, so only the device showing this
        // QR can read them, and the server cannot write in their place.
        final pairingSecret = SyncCrypto.pairingSecretFromQr(
          uri.queryParameters['ps'],
        );

        if (newDeviceId.isNotEmpty && pairingSecret == null) {
          if (mounted) {
            AppToast.snack(
              context,
              const SnackBar(
                content: Text(
                  'Update NexxPass on the new device, then show its code '
                  'again.',
                ),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }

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
              pairingSecret: pairingSecret!,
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

  Future<void> _showExportRecoveryDialog() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const ExportAccountRecoveryDialog(),
    );
    // The row shows when the file was saved.
    if (mounted) _setState(() {});
  }
}
