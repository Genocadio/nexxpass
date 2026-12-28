part of '../../screens/link_account_screen.dart';

// Link account: scanning an existing device's QR and sending the invite
// join request.

extension _LinkScanJoin on _LinkAccountScreenState {
  Future<void> _scanExistingDeviceQr() async {
    _setState(() => _isProcessing = true);
    try {
      final scanned = await QrScanner.instance.scanSync(context);
      if (scanned == null || scanned.isEmpty || !mounted) return;
      await _processScannedPairing(scanned);
    } finally {
      if (mounted) _setState(() => _isProcessing = false);
    }
  }

  Future<void> _processScannedPairing(String scanned) async {
    String? accountId;
    String? identityKey;

    final trimmed = scanned.trim();
    final scannedUri = Uri.tryParse(trimmed);
    if (scannedUri?.scheme == 'nexxpass' && scannedUri?.host == 'pair-invite') {
      final targetAccountId =
          scannedUri!.queryParameters['account'] ??
          scannedUri.queryParameters['account_id'];
      final inviteId = scannedUri.queryParameters['invite_id'];
      if (targetAccountId == null ||
          targetAccountId.isEmpty ||
          inviteId == null ||
          inviteId.isEmpty) {
        _showScanError('Invalid pairing QR: missing account or invite ID.');
        return;
      }
      final secret = SyncCrypto.pairingSecretFromQr(
        scannedUri.queryParameters['ps'],
      );
      if (secret == null) {
        _showScanError(
          'Update NexxPass on your other device, then show its code again.',
        );
        return;
      }
      _replaceSecret(_inviteSecret, secret, true);
      await _submitInviteJoinRequest(
        targetAccountId: targetAccountId,
        inviteId: inviteId,
      );
      return;
    }

    if (scannedUri?.scheme == 'nexxpass' && scannedUri?.host == 'recovery') {
      final encodedRecovery = scannedUri!.queryParameters['data'];
      if (encodedRecovery == null || encodedRecovery.isEmpty) {
        _showScanError('Recovery QR is missing its encrypted data.');
        return;
      }
      if (encodedRecovery.length > 16 * 1024) {
        _showScanError('Recovery QR data exceeds the supported size.');
        return;
      }
      try {
        final recoveryBytes = SyncCrypto.decodeBase64Url(encodedRecovery);
        if (recoveryBytes.length >
            AccountRecoveryService.maxRecoveryFileSizeBytes) {
          _showScanError('Recovery QR data exceeds the supported size.');
          return;
        }
        await _handleRecoveryBytes(recoveryBytes, fromQr: true);
      } catch (e) {
        _showScanError('Could not read encrypted recovery QR: $e');
      }
      return;
    }

    try {
      if (trimmed.startsWith('{')) {
        final json = jsonDecode(trimmed) as Map<String, dynamic>;
        accountId = json['account_id'] as String? ?? json['account'] as String?;
        identityKey = json['key'] as String? ?? json['identity_key'] as String?;
      } else {
        final uri = Uri.parse(trimmed);
        accountId =
            uri.queryParameters['account'] ?? uri.queryParameters['account_id'];
        identityKey =
            uri.queryParameters['key'] ?? uri.queryParameters['identity_key'];
      }

      // Strictly reject legacy identity key transfer via plaintext QR
      if (identityKey != null && identityKey.isNotEmpty) {
        if (mounted) {
          AppToast.snack(
            context,
            const SnackBar(
              content: Text('Use device pairing or a recovery file'),
              behavior: SnackBarBehavior.floating,
              duration: Duration(seconds: 4),
            ),
          );
        }
        return;
      }
    } catch (_) {
      accountId = scanned.trim();
    }

    if (accountId == null || accountId.isEmpty) {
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

    if (!mounted) return;

    await _showMasterPasswordDialog(
      title: 'Enter Master Password',
      subtitle: 'Enter your vault master password to restore and sync your credentials.',
      buttonText: 'Restore & Sync Vault',
      onSubmit: (password) async {
        await _applyCredentialsAndSync(
          accountId: accountId!,
          masterPassword: password,
        );
      },
    );
  }

  Future<void> _submitInviteJoinRequest({
    required String targetAccountId,
    required String inviteId,
  }) async {
    try {
      await SyncCrypto.instance.init(persistToVault: false);
      final devId = SyncCrypto.instance.deviceId;
      final edPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
      final xPub = await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      final challenge = await _syncClient.createPairingChallenge(
        targetAccountId: targetAccountId,
        deviceId: devId,
        deviceEd25519Pub: edPub,
        deviceX25519Pub: xPub,
        deviceLabel: _deviceLabel,
        inviteId: inviteId,
        // Shows the inviting device these keys came from whoever scanned
        // its QR, not from the server.
        inviteProof: SyncCrypto.base64UrlNoPad(
          SyncCrypto.inviteProof(
            pairingSecret: _inviteSecret!,
            inviteId: inviteId,
            accountId: SyncCrypto.decodeBase64Url(targetAccountId),
            deviceId: devId,
            deviceEd25519Pub: SyncCrypto.decodeBase64Url(edPub),
            deviceX25519Pub: SyncCrypto.decodeBase64Url(xPub),
          ),
        ),
      );
      final pairingId = challenge['pairing_id'] as String?;
      if (pairingId == null || pairingId.isEmpty) {
        throw StateError('Server did not return a pairing challenge ID.');
      }
      final sasCode = SyncCrypto.computePairingVerificationCode(
        pairingId: pairingId,
        accountId: SyncCrypto.decodeBase64Url(targetAccountId),
        deviceId: devId,
        deviceEd25519Pub: SyncCrypto.decodeBase64Url(edPub),
        deviceX25519Pub: SyncCrypto.decodeBase64Url(xPub),
      );
      if (mounted) {
        _setState(() {
          _deviceId = devId;
          _activeSasCode = sasCode;
        });
        _startPairingRelayPolling();
        AppToast.snack(
          context,
          const SnackBar(
            content: Text('Confirm the code on your other device'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      _showScanError('Could not send pairing request: $e');
    }
  }

  void _showScanError(String message) {
    if (!mounted) return;
    AppToast.snack(
      context,
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }
}
