part of '../../screens/sync_settings_screen.dart';

// Sync settings: the pairing invite QR dialog.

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

  /// In the QR only (never sent to the server): keys the credentials sent to
  /// the device that scans it, so the server cannot write in their place.
  final List<int> _pairingSecret = SyncCrypto.newPairingSecret();
  late final String _inviteUri;
  Timer? _pollTimer;
  bool _checking = false;

  /// A request arrived without a valid proof (an older NexxPass, or keys
  /// the server made): it is not offered, and a hint says what to do.
  bool _sawUnproven = false;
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
    final secret = SyncCrypto.base64UrlNoPad(_pairingSecret);
    _inviteUri =
        'nexxpass://pair-invite?account=${Uri.encodeComponent(accountId)}&invite_id=${Uri.encodeComponent(_inviteId)}&ps=$secret';
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _pollIncomingRequest(),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _pairingSecret.fillRange(0, _pairingSecret.length, 0);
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
      // Only a request proven with this QR's secret: the server lists the
      // requests and could otherwise slip in keys of its own.
      final proven = pending.where(_isProven).toList();
      if (proven.length < pending.length && mounted && !_sawUnproven) {
        setState(() => _sawUnproven = true);
      }
      if (proven.isNotEmpty && mounted) {
        final req = proven.first;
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

  bool _isProven(Map<String, dynamic> req) {
    try {
      return SyncCrypto.inviteProofMatches(
        proofB64u: req['invite_proof'] as String?,
        pairingSecret: _pairingSecret,
        inviteId: _inviteId,
        accountId: SyncCrypto.instance.accountId,
        deviceId: req['device_id'] as String,
        deviceEd25519Pub: SyncCrypto.decodeBase64Url(
          req['device_ed25519_pub'] as String,
        ),
        deviceX25519Pub: SyncCrypto.decodeBase64Url(
          req['device_x25519_pub'] as String,
        ),
      );
    } catch (_) {
      return false;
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
        pairingSecret: _pairingSecret,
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
                if (_sawUnproven) ...[
                  const SizedBox(height: 10),
                  Text(
                    'A device answered without the latest NexxPass, so it '
                    'was not added. Update NexxPass on it and scan again.',
                    key: const Key('invite_unproven_hint'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: primaryBlack.withValues(alpha: 0.7),
                      height: 1.35,
                    ),
                  ),
                ],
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
