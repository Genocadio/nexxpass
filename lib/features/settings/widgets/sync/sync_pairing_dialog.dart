part of '../../screens/sync_settings_screen.dart';

// Sync settings: the pairing approval dialog (scan, challenge, approve).

class _PairingAnimationDialog extends StatefulWidget {
  final String deviceId;
  final String deviceLabel;
  final String? deviceEd25519Pub;
  final String? deviceX25519Pub;

  /// The secret from the new device's QR: keys the credentials sent back.
  final List<int> pairingSecret;
  final SyncClient syncClient;

  const _PairingAnimationDialog({
    required this.deviceId,
    required this.deviceLabel,
    this.deviceEd25519Pub,
    this.deviceX25519Pub,
    required this.pairingSecret,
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

      // This device scanned the new device's QR, so its keys and pairing
      // secret came through the camera: approve without a code round-trip.
      await _approvePairing();
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _approvePairing() async {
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
        if (identityPrivateKey.isNotEmpty)
          'identity_private_key': identityPrivateKey,
      };

      final encRelay = await SyncCrypto.encryptPairingPayloadWithPublicKey(
        remoteX25519PubB64u: widget.deviceX25519Pub!,
        payload: relayPayload,
        pairingId: _pairingId!,
        deviceId: widget.deviceId,
        pairingSecret: widget.pairingSecret,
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
                'It shows the same number or emoji.',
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
