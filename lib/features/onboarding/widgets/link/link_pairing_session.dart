part of '../../screens/link_account_screen.dart';

// Link account: this device's pairing QR, session-code rotation, relay
// polling and applying the received credentials.

extension _LinkPairingSession on _LinkAccountScreenState {
  Future<void> _buildPairingUri() async {
    try {
      await SyncCrypto.instance.init(persistToVault: false);
      final devId = SyncCrypto.instance.deviceId;
      final edPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
      final xPub = await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      if (mounted) {
        _setState(() {
          _deviceId = devId;
          _pairingUri =
              'nexxpass://pair-request?device_id=${Uri.encodeComponent(devId)}&label=${Uri.encodeComponent(_deviceLabel)}&ed_pub=$edPub&x_pub=$xPub';
        });
      }
      _startPairingRelayPolling();
      _startAutoRotateTimer();
    } catch (_) {
      final devId = SyncCrypto.instance.deviceId;
      if (mounted) {
        _setState(() {
          _deviceId = devId;
          _pairingUri =
              'nexxpass://pair-request?device_id=${Uri.encodeComponent(devId)}&label=${Uri.encodeComponent(_deviceLabel)}';
        });
      }
      _startPairingRelayPolling();
      _startAutoRotateTimer();
    }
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
    if (!encPayload.startsWith('x25519.')) return;
    try {
      final payload = await SyncCrypto.instance
          .decryptPairingPayloadWithPrivateKey(
            encryptedString: encPayload,
            deviceId: _deviceId,
          );

      final status =
          payload['status'] as String? ??
          (payload.containsKey('wrap') ? 'approved' : 'challenge');
      final accountId = payload['account_id'] as String?;
      final pairingId = payload['pairing_id'] as String?;

      if (accountId == null || pairingId == null) {
        throw const FormatException('Missing required pairing fields');
      }

      // Compute SAS verification code (§14.2)
      final edPub = await SyncCrypto.instance.devicePublicKey;
      final xPubBytes = SyncCrypto.decodeBase64Url(
        await SyncCrypto.instance.deviceX25519PublicKeyBase64Url,
      );
      final sasCode = SyncCrypto.computePairingVerificationCode(
        pairingId: pairingId,
        accountId: SyncCrypto.decodeBase64Url(accountId),
        deviceId: _deviceId,
        deviceEd25519Pub: edPub.bytes,
        deviceX25519Pub: xPubBytes,
      );

      if (status == 'challenge' && !payload.containsKey('wrap')) {
        // Active challenge received: display SAS code on screen while waiting for approver
        if (mounted && _activeSasCode != sasCode) {
          _setState(() {
            _activeSasCode = sasCode;
          });
        }
        return;
      }

      final wrapStr = payload['wrap'] as String?;
      final keyVer = (payload['key_version'] as num?)?.toInt() ?? 1;
      final identityPrivateKey = payload['identity_private_key'] as String?;
      final directScan = payload['direct_scan'] == true;
      final alreadyConfirmedInvite = _activeSasCode == sasCode;
      if (wrapStr == null) return;

      _pollTimer?.cancel();
      final wrapBytes = SyncCrypto.decodeBase64Url(wrapStr);

      if (mounted) {
        _setState(() {
          _pendingEncryptedPayload = encPayload;
          _activeSasCode = sasCode;
        });
        await _showVerificationCodeAndMasterPasswordDialog(
          sasCode: sasCode,
          accountId: accountId,
          wrapBytes: wrapBytes,
          keyVersion: keyVer,
          identityPrivateKey: identityPrivateKey,
          skipCodeConfirmation: directScan || alreadyConfirmedInvite,
        );
      }
    } catch (e) {
      debugPrint('[Pairing] Direct decrypt / unwrap error: $e');
    }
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
