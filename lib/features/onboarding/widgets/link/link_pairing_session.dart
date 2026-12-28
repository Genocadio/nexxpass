part of '../../screens/link_account_screen.dart';

// Link account: this device's pairing QR, session-code rotation, relay
// polling and applying the received credentials.

extension _LinkPairingSession on _LinkAccountScreenState {
  Future<void> _buildPairingUri() async {
    if (mounted && _pairingError != null) {
      _setState(() => _pairingError = null);
    }
    try {
      await SyncCrypto.instance.init(persistToVault: false);
      final devId = SyncCrypto.instance.deviceId;
      final edPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
      final xPub = await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      final secret = SyncCrypto.newPairingSecret();
      if (mounted) {
        _setState(() {
          _deviceId = devId;
          _replaceSecret(_qrSecret, secret, false);
          _pairingUri =
              'nexxpass://pair-request?device_id=${Uri.encodeComponent(devId)}&label=${Uri.encodeComponent(_deviceLabel)}&ed_pub=$edPub&x_pub=$xPub&ps=${SyncCrypto.base64UrlNoPad(secret)}';
        });
      }
      _startPairingRelayPolling();
      _startAutoRotateTimer();
    } catch (e) {
      // Without its keys and secret the QR cannot pair, and the other device
      // would blame its own version: show no code and wait for a retry.
      debugPrint('[Pairing] Could not prepare this device\'s pairing code: $e');
      _pollTimer?.cancel();
      _autoRotateTimer?.cancel();
      if (mounted) {
        _setState(() {
          _replaceSecret(_qrSecret, null, false);
          _pairingUri = '';
          _pairingError =
              'This device could not prepare its pairing code. Try again, '
              'or restart NexxPass if it keeps failing.';
        });
      }
    }
  }

  /// This device's pairing QR, a spinner while it is made, or why it could
  /// not be made, with a retry.
  Widget _pairingQrSlot(double size) {
    final error = _pairingError;
    if (error != null) {
      return SizedBox(
        width: size,
        height: size,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, color: Colors.black54, size: 28),
            const SizedBox(height: 8),
            Text(
              error,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.black87,
                fontSize: 12,
                height: 1.3,
              ),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => unawaited(_buildPairingUri()),
              child: const Text('Try again'),
            ),
          ],
        ),
      );
    }
    if (_pairingUri.isEmpty) {
      return SizedBox(
        width: size,
        height: size,
        child: const Center(child: RoundedSpinner()),
      );
    }
    return QrImageView(
      data: _pairingUri,
      version: QrVersions.auto,
      size: size,
      backgroundColor: Colors.white,
    );
  }

  void _startAutoRotateTimer() {
    _autoRotateTimer?.cancel();
    if (!widget.enablePolling) return;
    _autoRotateTimer = Timer.periodic(const Duration(seconds: 180), (_) {
      if (!mounted) return;
      if (_isProcessing ||
          _activeSasCode != null ||
          _pendingEncryptedPayload != null) {
        return;
      }
      unawaited(_rotateSessionCodeSilently());
    });
  }

  Future<void> _rotateSessionCodeSilently() async {
    final newId = const Uuid().v4();
    SettingsStore.syncDeviceId = newId;
    _deviceId = newId;
    await _buildPairingUri();
  }

  Future<void> _cancelPendingPairing() async {
    if (!mounted) return;
    _setState(() {
      _activeSasCode = null;
      _pendingEncryptedPayload = null;
    });
    await _rotateSessionCodeSilently();
  }

  void _startPairingRelayPolling() {
    _pollTimer?.cancel();
    if (!widget.enablePolling || _deviceId.isEmpty) return;
    _pollTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      _pollPairingRelay();
    });
  }

  Future<void> _pollPairingRelay() async {
    if (!mounted || _isCheckingRelay || _deviceId.isEmpty || _isProcessing) {
      return;
    }
    _isCheckingRelay = true;
    try {
      final res = await _syncClient.getPairingRelay(_deviceId);
      if (res['status'] == 'ready' && res['encrypted_payload'] != null) {
        final encPayload = res['encrypted_payload'] as String;
        if (mounted) {
          await _handlePendingPayload(encPayload);
        }
      }
    } catch (_) {
      // Ignore network errors during polling
    } finally {
      _isCheckingRelay = false;
    }
  }

  Future<void> _handlePendingPayload(String encPayload) async {
    if (SyncCrypto.isOutdatedPairingPayload(encPayload)) {
      // Made without the QR's secret, so it cannot be told apart from one
      // the server wrote: refused, once, with what to do.
      _pollTimer?.cancel();
      _showScanError(
        'Your other device needs the latest NexxPass to add this one. '
        'Update it, then try again.',
      );
      return;
    }
    // Only a device that saw one of the QR codes holds its secret.
    Map<String, dynamic>? payload;
    for (final secret in [_inviteSecret, _qrSecret]) {
      if (secret == null) continue;
      try {
        payload = await SyncCrypto.instance.decryptPairingPayloadWithPrivateKey(
          encryptedString: encPayload,
          deviceId: _deviceId,
          pairingSecret: secret,
        );
        break;
      } catch (_) {
        // Not keyed to this secret: try the other one.
      }
    }
    if (payload == null) {
      debugPrint('[Pairing] Ignored a payload not keyed to this pairing.');
      return;
    }

    final accountId = payload['account_id'] as String?;
    final wrapStr = payload['wrap'] as String?;
    if (accountId == null || wrapStr == null) return;
    final keyVer = (payload['key_version'] as num?)?.toInt() ?? 1;
    final identityPrivateKey = payload['identity_private_key'] as String?;

    _pollTimer?.cancel();
    if (!mounted) return;
    _setState(() => _pendingEncryptedPayload = encPayload);
    await _showMasterPasswordToJoin(
      accountId: accountId,
      wrapBytes: SyncCrypto.decodeBase64Url(wrapStr),
      keyVersion: keyVer,
      identityPrivateKey: identityPrivateKey,
    );
  }

  Future<void> _applyCredentialsAndSync({
    required String accountId,
    List<int>? vaultKey,
    int keyVersion = 1,
    required String masterPassword,
    String? identityPrivateKey,
  }) async {
    await _initializeLocalVault(masterPassword);
    await SyncCrypto.instance.persistPairingKeysToVault();

    if (identityPrivateKey != null && identityPrivateKey.isNotEmpty) {
      final decodedIdentity = SyncCrypto.decodeBase64Url(identityPrivateKey);
      if (decodedIdentity.length != 32) {
        throw StateError(
          'Invalid account identity key length received during pairing: ${decodedIdentity.length}',
        );
      }
      final idOk = await SettingsStore.setSyncIdentityPrivateKeySecure(
        identityPrivateKey,
      );
      if (!idOk) {
        throw StateError(
          'Failed to persist account identity key to secure storage during pairing',
        );
      }
      SyncCrypto.instance.clearMemoryCaches();
    }

    SettingsStore.syncAccountId = accountId;
    final syncVaultKey = vaultKey ?? SyncCrypto.instance.getSyncKey();
    final ok = await SettingsStore.setSyncKeyring(
      activeKey: SyncCrypto.base64UrlNoPad(syncVaultKey),
      activeVersion: vaultKey != null
          ? keyVersion
          : SyncCrypto.activeKeyVersion,
    );
    if (!ok) {
      throw StateError(
        'Failed to persist sync vault key to secure storage during pairing',
      );
    }
    SettingsStore.syncServerUrl = SettingsStore.defaultSyncServerUrl;
    SettingsStore.syncEnabled = true;
    SettingsStore.syncRegisteredOnServer = true;
    SettingsStore.syncSeedState = SyncSeedState.needed;
    SettingsStore.syncSeedProgress = 0;
    SettingsStore.syncSeedTotal = 0;
    SettingsStore.syncPullProgress = 0;
    SettingsStore.syncPullTotal = 0;
    SettingsStore.syncPullContinuationToken = '';
    SettingsStore.syncWatermarkSeq = 0;
    await SyncCrypto.instance.init();

    if (mounted) {
      context.go('/initial-sync');
    }
  }
}
