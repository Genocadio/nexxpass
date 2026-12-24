import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../app/tokens.dart';
import '../../../core/constants/settings_store.dart';
import '../../../services/qr_scanner.dart';
import '../../../services/sync/account_recovery_service.dart';
import '../../../services/sync/sync_client.dart';
import '../../../services/sync/sync_crypto.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/ambient_auth_backdrop.dart';
import '../../../widgets/pairing_code.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../../../widgets/desktop_title_bar.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../settings/widgets/settings_frosted_widgets.dart';
import '../../vault/providers/vault_provider.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/rounded_spinner.dart';

/// Screen for linking an existing NexxPass account to a fresh device.
///
/// Enables zero-knowledge onboarding without needing to create a blank vault:
/// 1. Displays this device's pairing QR code for active devices to scan.
/// 2. Allows scanning the active device's pairing QR code directly.
/// 3. Allows manually entering a pairing code or URI.
/// 4. Allows importing an encrypted `.nxprec` account recovery file with Master Password.
class LinkAccountScreen extends ConsumerStatefulWidget {
  /// Test hook to simulate file picker results without platform channels.
  @visibleForTesting
  final Uint8List? initialRecoveryBytes;

  /// Test hook to simulate pairing scanned payload without camera.
  @visibleForTesting
  final String? initialScannedUri;

  /// Whether to poll the pairing relay in the background.
  final bool enablePolling;

  /// Optional custom [SyncClient] for testing without network calls.
  final SyncClient? syncClient;

  const LinkAccountScreen({
    super.key,
    this.initialRecoveryBytes,
    this.initialScannedUri,
    this.enablePolling = true,
    this.syncClient,
  });

  @override
  ConsumerState<LinkAccountScreen> createState() => _LinkAccountScreenState();
}

class _LinkAccountScreenState extends ConsumerState<LinkAccountScreen> {
  String _deviceId = '';
  late final String _deviceLabel;
  String _pairingUri = '';
  bool _isProcessing = false;
  late final SyncClient _syncClient;
  Timer? _pollTimer;
  Timer? _autoRotateTimer;
  String? _pendingEncryptedPayload;
  String? _activeSasCode;
  bool _isCheckingRelay = false;

  @override
  void initState() {
    super.initState();
    _syncClient = widget.syncClient ?? SyncClient();
    // Always start with a fresh device UUID for a new pairing session so an
    // earlier incomplete attempt's device_id cannot collide on the server.
    if (widget.initialScannedUri == null &&
        widget.initialRecoveryBytes == null) {
      final freshId = const Uuid().v4();
      SettingsStore.syncDeviceId = freshId;
      _deviceId = freshId;
    } else {
      _deviceId = SyncCrypto.instance.deviceId;
    }
    _deviceLabel = Platform.isAndroid
        ? 'Android Phone'
        : (Platform.isMacOS ? 'Mac' : 'Desktop Device');

    _buildPairingUri();

    if (widget.initialRecoveryBytes != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _handleRecoveryBytes(widget.initialRecoveryBytes!);
      });
    } else if (widget.initialScannedUri != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _processScannedPairing(widget.initialScannedUri!);
      });
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _autoRotateTimer?.cancel();
    if (widget.syncClient == null) {
      _syncClient.close();
    }
    super.dispose();
  }

  Future<void> _buildPairingUri() async {
    try {
      await SyncCrypto.instance.init(persistToVault: false);
      final devId = SyncCrypto.instance.deviceId;
      final edPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
      final xPub = await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
      if (mounted) {
        setState(() {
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
        setState(() {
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
    setState(() {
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
          setState(() {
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
        setState(() {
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

  Future<void> _scanExistingDeviceQr() async {
    setState(() => _isProcessing = true);
    try {
      final scanned = await QrScanner.instance.scanSync(context);
      if (scanned == null || scanned.isEmpty || !mounted) return;
      await _processScannedPairing(scanned);
    } finally {
      if (mounted) setState(() => _isProcessing = false);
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
        setState(() {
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

  Future<void> _importRecoveryFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: false,
      );

      if (result == null || result.files.isEmpty) return;

      final file = result.files.first;
      Uint8List? bytes;

      if (file.path != null && file.path!.isNotEmpty) {
        final ioFile = File(file.path!);
        final length = await ioFile.length();
        if (length > AccountRecoveryService.maxRecoveryFileSizeBytes) {
          if (mounted) {
            AppToast.snack(
              context,
              const SnackBar(
                content: Text('File is over 10 MiB'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }
        bytes = await ioFile.readAsBytes();
      } else if (file.bytes != null) {
        if (file.bytes!.length >
            AccountRecoveryService.maxRecoveryFileSizeBytes) {
          if (mounted) {
            AppToast.snack(
              context,
              const SnackBar(
                content: Text('File is over 10 MiB'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }
        bytes = file.bytes;
      }

      if (bytes == null || bytes.isEmpty) {
        if (mounted) {
          AppToast.snack(
            context,
            const SnackBar(
              content: Text('Could not read that file'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      await _handleRecoveryBytes(bytes);
    } catch (e) {
      if (mounted) {
        AppToast.snack(
          context,
          SnackBar(
            content: Text('Failed to select file: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _handleRecoveryBytes(
    Uint8List bytes, {
    bool fromQr = false,
  }) async {
    // Basic format check
    final magic = AccountRecoveryService.magicBytes;
    var validMagic = bytes.length >= magic.length;
    if (validMagic) {
      for (var i = 0; i < magic.length; i++) {
        if (bytes[i] != magic[i]) {
          validMagic = false;
          break;
        }
      }
    }

    if (!validMagic) {
      if (mounted) {
        AppToast.snack(
          context,
          const SnackBar(
            content: Text('Not a recovery file (.nxprec)'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    if (!mounted) return;

    await _showMasterPasswordDialog(
      title: fromQr ? 'Decrypt Recovery QR' : 'Decrypt Recovery File',
      subtitle: fromQr
          ? 'Enter the master password used to encrypt this account recovery QR.'
          : 'Enter the master password used to encrypt this account recovery file.',
      buttonText: 'Decrypt & Restore',
      onSubmit: (password) async {
        final recoveryData = await AccountRecoveryService.instance
            .importEncryptedRecovery(
              fileBytes: bytes,
              masterPassword: password,
            );

        await _initializeLocalVault(password);
        await AccountRecoveryService.instance.applyRecoveryData(recoveryData);

        if (mounted) {
          context.go('/initial-sync');
        }
      },
    );
  }

  Future<void> _initializeLocalVault(String masterPassword) async {
    final exists = await VaultService.instance.vaultExists();
    if (!exists) {
      final createBytes = encodeMasterPassword(masterPassword);
      await VaultService.instance.createVault(createBytes);
    }
    final unlockBytes = encodeMasterPassword(masterPassword);
    await VaultService.instance.unlockVault(unlockBytes);

    ref.read(vaultExistsProvider.notifier).state = true;
    ref.read(isUnlockedProvider.notifier).state = true;
  }

  Future<void> _showVerificationCodeAndMasterPasswordDialog({
    required String sasCode,
    required String accountId,
    required List<int> wrapBytes,
    required int keyVersion,
    String? identityPrivateKey,
    bool skipCodeConfirmation = false,
  }) async {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    final passwordController = TextEditingController();
    var obscure = true;
    String? localError;
    var busy = false;
    var codesMatchConfirmed = skipCodeConfirmation;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          Future<void> submitUnlock() async {
            if (busy || !codesMatchConfirmed) return;
            final pwd = passwordController.text;
            if (pwd.isEmpty) {
              setDialogState(() {
                localError = 'Please enter your master password';
              });
              return;
            }

            setDialogState(() {
              busy = true;
              localError = null;
            });

            try {
              // Conformance requirement: refuse to unwrap without a confirmed code match (§14)
              final unwrappedKv = await SyncCrypto.instance.unwrapDeviceWrap(
                wrapBytes: wrapBytes,
                keyVersion: keyVersion,
                accountIdOverride: SyncCrypto.decodeBase64Url(accountId),
              );

              await _applyCredentialsAndSync(
                accountId: accountId,
                vaultKey: unwrappedKv,
                keyVersion: keyVersion,
                masterPassword: pwd,
                identityPrivateKey: identityPrivateKey,
              );
              if (ctx.mounted) {
                Navigator.of(ctx).pop();
              }
            } catch (e) {
              setDialogState(() {
                busy = false;
                localError = 'Failed to setup vault: $e';
              });
            }
          }

          return AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            title: Row(
              children: [
                Icon(
                  Icons.devices_rounded,
                  color: theme.colorScheme.primary,
                  size: 26,
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Device Paired!',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!skipCodeConfirmation) ...[
                    Text(
                      'Check that your other device shows this code:',
                      style: TextStyle(
                        fontSize: 13,
                        color: primaryBlack.withValues(alpha: 0.7),
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(
                          alpha: 0.08,
                        ),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        border: Border.all(
                          color: theme.colorScheme.primary.withValues(
                            alpha: 0.25,
                          ),
                          width: 1.5,
                        ),
                      ),
                      child: Center(child: PairingCodeView(sasCode, size: 28)),
                    ),
                    const SizedBox(height: 12),
                    InkWell(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      onTap: busy
                          ? null
                          : () {
                              setDialogState(() {
                                codesMatchConfirmed = !codesMatchConfirmed;
                                localError = null;
                              });
                            },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Checkbox(
                              value: codesMatchConfirmed,
                              onChanged: busy
                                  ? null
                                  : (v) {
                                      setDialogState(() {
                                        codesMatchConfirmed = v ?? false;
                                        localError = null;
                                      });
                                    },
                            ),
                            Expanded(
                              child: Text(
                                'I confirm the 6-digit code matches my primary device',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: primaryBlack.withValues(alpha: 0.85),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(
                    'Enter your Master Password to initialize and unlock your synced vault on this device:',
                    style: TextStyle(
                      fontSize: 13,
                      color: primaryBlack.withValues(alpha: 0.7),
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: passwordController,
                    obscureText: obscure,
                    autofocus: true,
                    enabled: !busy,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => submitUnlock(),
                    decoration: InputDecoration(
                      labelText: 'Master Password',
                      prefixIcon: const Icon(Icons.key_rounded, size: 20),
                      suffixIcon: IconButton(
                        icon: Icon(
                          obscure
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                        ),
                        onPressed: busy
                            ? null
                            : () => setDialogState(() => obscure = !obscure),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                  ),
                  if (localError != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      localError!,
                      style: TextStyle(
                        color: theme.colorScheme.error,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              TextButton.icon(
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                label: const Text('Cancel', maxLines: 1, softWrap: false),
              ),
              FilledButton.icon(
                icon: busy
                    ? const FilledButtonSpinner(size: 16)
                    : const Icon(Icons.lock_open_rounded, size: 18),
                onPressed: busy || !codesMatchConfirmed ? null : submitUnlock,
                label: const Text(
                  'Unlock & Sync',
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showMasterPasswordDialog({
    required String title,
    required String subtitle,
    required String buttonText,
    required Future<void> Function(String password) onSubmit,
  }) async {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    final controller = TextEditingController();
    var obscure = true;
    String? localError;
    var busy = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: !busy,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
            ),
            title: Row(
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  color: theme.colorScheme.primary,
                  size: 26,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(title, style: const TextStyle(fontSize: 18)),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 13,
                      color: primaryBlack.withValues(alpha: 0.7),
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: controller,
                    obscureText: obscure,
                    enabled: !busy,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: 'Master Password',
                      prefixIcon: const Icon(Icons.key_rounded, size: 20),
                      suffixIcon: IconButton(
                        icon: Icon(
                          obscure
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                        ),
                        onPressed: busy
                            ? null
                            : () => setDialogState(() => obscure = !obscure),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                  ),
                  if (localError != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      localError!,
                      style: TextStyle(
                        color: theme.colorScheme.error,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              TextButton.icon(
                onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                icon: const Icon(Icons.close_rounded, size: 18),
                label: const Text('Cancel', maxLines: 1, softWrap: false),
              ),
              FilledButton.icon(
                onPressed: busy
                    ? null
                    : () async {
                        final pwd = controller.text;
                        if (pwd.isEmpty) {
                          setDialogState(() {
                            localError = 'Please enter your master password';
                          });
                          return;
                        }

                        setDialogState(() {
                          busy = true;
                          localError = null;
                        });

                        try {
                          await onSubmit(pwd);
                          if (ctx.mounted) {
                            Navigator.of(ctx).pop();
                          }
                        } on RecoveryInvalidPasswordException {
                          if (context.mounted) {
                            setDialogState(() {
                              busy = false;
                              localError = 'Incorrect master password. Please verify and try again.';
                            });
                          }
                        } on RecoveryTamperedException catch (e) {
                          if (context.mounted) {
                            setDialogState(() {
                              busy = false;
                              localError = e.message;
                            });
                          }
                        } catch (e) {
                          if (context.mounted) {
                            setDialogState(() {
                              busy = false;
                              localError = 'Failed to restore: $e';
                            });
                          }
                        }
                      },
                icon: busy
                    ? const FilledButtonSpinner(size: 18)
                    : const Icon(Icons.lock_open_rounded, size: 18),
                label: Text(buttonText, maxLines: 1, softWrap: false),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    final isMacOS =
        !kIsWeb && (isMacOSUi || theme.platform == TargetPlatform.macOS);

    if (isMacOS) {
      final accent = MacosUiTokens.accent(isDark);
      return Scaffold(
        backgroundColor: isDark
            ? AppPalette.canvasDark
            : AppPalette.canvasLight,
        extendBodyBehindAppBar: true,
        appBar: const DesktopTitleBar(
          title: 'Existing Account',
          transparent: true,
        ),
        body: Stack(
          fit: StackFit.expand,
          children: [
            AmbientAuthBackdrop(isDark: isDark),
            SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 20,
                  ),
                  child: FrostedAuthCard(
                    maxWidth: 540,
                    padding: const EdgeInsets.fromLTRB(30, 26, 30, 26),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const MacosStepProgressBar(
                          currentStep: 2,
                          totalSteps: 3,
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'Pair with Active Device',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.4,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Pair this Mac with a device that already has your vault.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 13.5,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 20),
                        // Side-by-side QR + live pairing instructions (Setup 2 · Join sync chain.png)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(
                                  AppRadius.md,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.08),
                                    blurRadius: 12,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: _pairingUri.isNotEmpty
                                  ? QrImageView(
                                      data: _pairingUri,
                                      version: QrVersions.auto,
                                      size: 160,
                                      backgroundColor: Colors.white,
                                    )
                                  : const SizedBox(
                                      width: 160,
                                      height: 160,
                                      child: Center(child: RoundedSpinner()),
                                    ),
                            ),
                            const SizedBox(width: 20),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Scan from your other device',
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Open NexxPass → Settings → Sync → Scan QR to Pair Device, then scan this code.',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                      height: 1.4,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  if (_activeSasCode != null &&
                                      _pendingEncryptedPayload == null) ...[
                                    Row(
                                      children: [
                                        PairingCodeView(
                                          _activeSasCode!,
                                          size: 26,
                                        ),
                                        const Spacer(),
                                        const PairingCodeStyleSwitch(),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Tap this code on your other device',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
                                    const SizedBox(height: 6),
                                    TextButton.icon(
                                      onPressed: _cancelPendingPairing,
                                      style: TextButton.styleFrom(
                                        padding: EdgeInsets.zero,
                                        minimumSize: Size.zero,
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                      ),
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 15,
                                      ),
                                      label: const Text('Cancel'),
                                    ),
                                  ] else if (_pendingEncryptedPayload !=
                                      null) ...[
                                    FilledButton.icon(
                                      style: FilledButton.styleFrom(
                                        backgroundColor: accent,
                                        foregroundColor: AppPalette.on(accent),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: AppRadius.radiusSm,
                                        ),
                                      ),
                                      icon: const Icon(
                                        Icons.lock_open_rounded,
                                        size: 16,
                                      ),
                                      label: const Text(
                                        'Enter Master Password',
                                      ),
                                      onPressed: () => _handlePendingPayload(
                                        _pendingEncryptedPayload!,
                                      ),
                                    ),
                                  ] else ...[
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.wifi_tethering_rounded,
                                          size: 15,
                                          color: accent,
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            'Waiting for the other device…',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w500,
                                              color: accent,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Divider(
                          height: 1,
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.08)
                              : Colors.black.withValues(alpha: 0.08),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                borderRadius: AppRadius.radiusSm,
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.10)
                                    : const Color(0xFF5F6368),
                              ),
                              child: const Icon(
                                Icons.description_outlined,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Text(
                                    'Import Recovery File',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                  Text(
                                    'Restore from an encrypted .nxprec backup instead of pairing',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            OutlinedButton(
                              onPressed: _isProcessing
                                  ? null
                                  : _importRecoveryFile,
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.sm,
                                  ),
                                ),
                              ),
                              child: const Text('Choose file…'),
                            ),
                          ],
                        ),
                        if (Navigator.of(context).canPop()) ...[
                          const SizedBox(height: 18),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton(
                              onPressed: () => Navigator.of(context).maybePop(),
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 12,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.sm,
                                  ),
                                ),
                              ),
                              child: const Text('Back'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: isDark ? AppPalette.canvasDark : AppPalette.canvasLight,
      extendBodyBehindAppBar: true,
      appBar: isMacOS
          ? const DesktopTitleBar(title: 'Existing Account', transparent: true)
          : buildFrostedAppBar(context: context, title: 'Existing Account'),
      body: Stack(
        fit: StackFit.expand,
        children: [
          AmbientAuthBackdrop(isDark: isDark),
          SafeArea(
            top: isMacOS,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: ListView(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    isMacOS ? 16 : floatingHeaderTopOffset(context),
                    20,
                    32,
                  ),
                  children: [
                    // Hero QR Pairing Card
                    FrostedSettingsCard(
                      margin: EdgeInsets.zero,
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        children: [
                          Text(
                            'Pair with Active Device',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: primaryBlack,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'On your active device, go to Settings > Sync Settings > Scan QR to Pair Device and point the camera at this code:',
                            style: TextStyle(
                              fontSize: 13,
                              color: primaryBlack.withValues(alpha: 0.7),
                              height: 1.35,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 20),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(AppRadius.md),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.08),
                                  blurRadius: 12,
                                  offset: const Offset(0, 4),
                                ),
                              ],
                            ),
                            child: _pairingUri.isNotEmpty
                                ? QrImageView(
                                    data: _pairingUri,
                                    version: QrVersions.auto,
                                    size: 180,
                                    backgroundColor: Colors.white,
                                  )
                                : const SizedBox(
                                    width: 180,
                                    height: 180,
                                    child: Center(child: RoundedSpinner()),
                                  ),
                          ),
                          const SizedBox(height: 12),
                          if (_activeSasCode != null &&
                              _pendingEncryptedPayload == null) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 12,
                              ),
                              margin: const EdgeInsets.symmetric(vertical: 8),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.04,
                                ),
                                borderRadius: AppRadius.radiusMd,
                                border: Border.all(
                                  color: theme.colorScheme.onSurface.withValues(
                                    alpha: 0.08,
                                  ),
                                ),
                              ),
                              child: Column(
                                children: [
                                  PairingCodeView(_activeSasCode!, size: 28),
                                  const SizedBox(height: 8),
                                  const PairingCodeStyleSwitch(),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Tap this code on your other device',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: primaryBlack.withValues(
                                        alpha: 0.7,
                                      ),
                                      height: 1.3,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  TextButton.icon(
                                    onPressed: _cancelPendingPairing,
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('Cancel'),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                          ] else if (_pendingEncryptedPayload != null) ...[
                            FilledButton.icon(
                              icon: Icon(
                                _pendingEncryptedPayload!.startsWith('x25519.')
                                    ? Icons.lock_open_rounded
                                    : Icons.pin_rounded,
                                size: 18,
                              ),
                              label: Text(
                                _pendingEncryptedPayload!.startsWith('x25519.')
                                    ? 'Enter Master Password'
                                    : 'Enter PIN & Master Password',
                              ),
                              onPressed: () => _handlePendingPayload(
                                _pendingEncryptedPayload!,
                              ),
                            ),
                            const SizedBox(height: 8),
                          ] else ...[
                            Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 6,
                              children: [
                                Icon(
                                  Icons.wifi_tethering_rounded,
                                  size: 16,
                                  color: theme.colorScheme.primary,
                                ),
                                Text(
                                  'Waiting for active device to scan...',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                          ],
                          Text(
                            'Device: $_deviceLabel',
                            style: TextStyle(
                              fontSize: 12,
                              fontFamily: AppFonts.macOsMono,
                              fontFamilyFallback: AppFonts.monoFallback,
                              color: primaryBlack.withValues(alpha: 0.6),
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 20),

                    // Alternative Actions
                    const SettingsSectionHeader(title: 'RESTORE OPTIONS'),
                    FrostedSettingsCard(
                      margin: EdgeInsets.zero,
                      child: Column(
                        children: [
                          // macOS shows pairing codes instead of scanning them.
                          if (qrScanSupported) ...[
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: SettingsIconBadge(
                                icon: Icons.qr_code_scanner,
                                color: theme.colorScheme.primary,
                              ),
                              title: const Text(
                                'Scan QR Code',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14.5,
                                ),
                              ),
                              subtitle: const Text(
                                'Scan the pairing or recovery QR displayed on your existing device',
                                style: TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(
                                Icons.chevron_right,
                                size: 20,
                              ),
                              onTap: _isProcessing
                                  ? null
                                  : _scanExistingDeviceQr,
                            ),
                            const Divider(height: 1, indent: 52),
                          ],
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: SettingsIconBadge(
                              icon: Icons.file_open_outlined,
                              color: theme.colorScheme.secondary,
                            ),
                            title: const Text(
                              'Import Recovery File',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14.5,
                              ),
                            ),
                            subtitle: const Text(
                              'Restore account using an encrypted .nxprec backup file',
                              style: TextStyle(fontSize: 12),
                            ),
                            trailing: const Icon(Icons.chevron_right, size: 20),
                            onTap: _isProcessing ? null : _importRecoveryFile,
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
