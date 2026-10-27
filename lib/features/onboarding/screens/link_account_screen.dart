import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/settings_store.dart';
import '../../../services/qr_scanner.dart';
import '../../../services/sync/account_recovery_service.dart';
import '../../../services/sync/sync_client.dart';
import '../../../services/sync/sync_crypto.dart';
import '../../../services/sync/sync_engine.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/filled_button_spinner.dart';
import '../../settings/widgets/settings_frosted_widgets.dart';
import '../../vault/providers/vault_provider.dart';
import '../../authentication/providers/auth_provider.dart';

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

  const LinkAccountScreen({
    super.key,
    this.initialRecoveryBytes,
    this.initialScannedUri,
    this.enablePolling = true,
  });

  @override
  ConsumerState<LinkAccountScreen> createState() => _LinkAccountScreenState();
}

class _LinkAccountScreenState extends ConsumerState<LinkAccountScreen> {
  String _deviceId = '';
  late final String _deviceLabel;
  String _pairingUri = '';
  bool _isProcessing = false;
  final SyncClient _syncClient = SyncClient();
  Timer? _pollTimer;
  String? _pendingEncryptedPayload;
  bool _isCheckingRelay = false;

  @override
  void initState() {
    super.initState();
    _deviceId = SyncCrypto.instance.deviceId;
    _deviceLabel = Platform.isAndroid ? 'Android Phone' : 'Mobile Device';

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
    _syncClient.close();
    super.dispose();
  }

  Future<void> _buildPairingUri() async {
    try {
      await SyncCrypto.instance.init();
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
    }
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
        _pollTimer?.cancel();
        final encPayload = res['encrypted_payload'] as String;
        if (mounted) {
          setState(() {
            _pendingEncryptedPayload = encPayload;
          });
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
    if (encPayload.startsWith('x25519.')) {
      try {
        final payload = await SyncCrypto.instance
            .decryptPairingPayloadWithPrivateKey(encPayload);
        final accountId = payload['account_id'] as String?;
        final identityKey = payload['identity_key'] as String?;
        final serverUrl =
            payload['server_url'] as String? ?? SettingsStore.syncServerUrl;

        if (accountId != null && identityKey != null) {
          await _showMasterPasswordDialog(
            title: 'Device Paired!',
            subtitle:
                'Pairing approved! Enter your Master Password to restore and unlock your vault:',
            buttonText: 'Restore & Sync Vault',
            onSubmit: (pwd) => _applyCredentialsAndSync(
              serverUrl: serverUrl,
              accountId: accountId,
              identityKey: identityKey,
              masterPassword: pwd,
            ),
          );
          return;
        }
      } catch (e) {
        debugPrint('[Pairing] Direct decrypt error: $e');
      }
    }
    await _showPinAndPasswordDialog(encPayload);
  }

  Future<void> _applyCredentialsAndSync({
    required String? serverUrl,
    required String accountId,
    required String? identityKey,
    required String masterPassword,
  }) async {
    await _initializeLocalVault(masterPassword);

    SettingsStore.syncAccountId = accountId;
    if (identityKey != null && identityKey.isNotEmpty) {
      SettingsStore.syncIdentityPrivateKey = identityKey;
    }
    SettingsStore.syncServerUrl =
        serverUrl ?? SettingsStore.defaultSyncServerUrl;
    SettingsStore.syncEnabled = true;
    SettingsStore.syncRegisteredOnServer = true;
    SettingsStore.syncInitialSeeded = true;
    SettingsStore.syncWatermarkSeq = 0;

    await SyncCrypto.instance.init();

    if (identityKey != null && identityKey.isNotEmpty) {
      try {
        final client = SyncClient();
        final devEdPub = await SyncCrypto.instance.devicePublicKeyBase64Url;
        final devXPub =
            await SyncCrypto.instance.deviceX25519PublicKeyBase64Url;
        final label = Platform.isAndroid
            ? 'Android Phone'
            : Platform.isIOS
                ? 'iPhone'
                : 'NexxPass Device';
        await client.registerDevice(
          deviceId: SyncCrypto.instance.deviceId,
          deviceEd25519Pub: devEdPub,
          deviceX25519Pub: devXPub,
          deviceLabel: label,
        );
        SettingsStore.syncRegisteredOnServer = true;
        client.close();
      } catch (e) {
        debugPrint('[Pairing] Direct device enrollment note: $e');
      }
    }

    unawaited(SyncEngine.instance.triggerSync(silent: false));

    if (mounted) {
      context.go('/vault');
    }
  }

  Future<void> _regenerateDeviceAndCode() async {
    _pollTimer?.cancel();
    _pendingEncryptedPayload = null;
    final newId = const Uuid().v4();
    SettingsStore.syncDeviceId = newId;
    _deviceId = newId;
    await _buildPairingUri();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Generated fresh pairing session code.'),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );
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
    String? serverUrl;
    String? accountId;
    String? identityKey;

    try {
      final trimmed = scanned.trim();
      if (trimmed.startsWith('{')) {
        final json = jsonDecode(trimmed) as Map<String, dynamic>;
        serverUrl = json['server'] as String?;
        accountId = json['account_id'] as String? ?? json['account'] as String?;
        identityKey = json['key'] as String? ?? json['identity_key'] as String?;
      } else {
        final uri = Uri.parse(trimmed);
        if (uri.queryParameters.containsKey('server')) {
          serverUrl = uri.queryParameters['server'];
        } else if (uri.host.isNotEmpty &&
            (uri.scheme == 'http' || uri.scheme == 'https')) {
          serverUrl =
              '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
        }
        accountId =
            uri.queryParameters['account'] ?? uri.queryParameters['account_id'];
        identityKey =
            uri.queryParameters['key'] ?? uri.queryParameters['identity_key'];
      }
    } catch (_) {
      accountId = scanned.trim();
    }

    if (accountId == null || accountId.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Invalid pairing code. Please scan a valid pairing QR code.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    if (!mounted) return;

    await _showMasterPasswordDialog(
      title: 'Enter Master Password',
      subtitle:
          'Enter your vault master password to restore and sync your credentials.',
      buttonText: 'Restore & Sync Vault',
      onSubmit: (password) => _applyCredentialsAndSync(
        serverUrl: serverUrl,
        accountId: accountId!,
        identityKey: identityKey,
        masterPassword: password,
      ),
    );
  }

  Future<void> _importRecoveryFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: true,
      );

      if (result == null || result.files.isEmpty) return;

      final file = result.files.first;
      Uint8List? bytes = file.bytes;
      if (bytes == null && file.path != null && file.path!.isNotEmpty) {
        bytes = await File(file.path!).readAsBytes();
      }

      if (bytes == null || bytes.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Could not read the selected recovery file.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      await _handleRecoveryBytes(bytes);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to select file: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _handleRecoveryBytes(Uint8List bytes) async {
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
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Invalid recovery backup file format (must be .nxprec).'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    if (!mounted) return;

    await _showMasterPasswordDialog(
      title: 'Decrypt Recovery File',
      subtitle:
          'Enter the master password used to encrypt this account recovery file.',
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
          context.go('/vault');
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

  Future<void> _showPinAndPasswordDialog(String encryptedPayload) async {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    final pinController = TextEditingController();
    final passwordController = TextEditingController();
    var obscure = true;
    String? localError;
    var busy = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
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
                  Text(
                    'Your active device approved this pairing. Enter the 6-digit PIN displayed on your active device and your Master Password to complete setup:',
                    style: TextStyle(
                      fontSize: 13,
                      color: primaryBlack.withValues(alpha: 0.7),
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: pinController,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    enabled: !busy,
                    autofocus: true,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 6,
                    ),
                    textAlign: TextAlign.center,
                    decoration: InputDecoration(
                      labelText: '6-Digit Pairing PIN',
                      hintText: '123456',
                      counterText: '',
                      prefixIcon: const Icon(Icons.pin_rounded, size: 20),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: passwordController,
                    obscureText: obscure,
                    enabled: !busy,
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
                        borderRadius: BorderRadius.circular(12),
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
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: busy
                    ? null
                    : () async {
                        final pin = pinController.text.trim();
                        final pwd = passwordController.text;
                        if (pin.length != 6) {
                          setDialogState(() {
                            localError = 'Please enter the 6-digit PIN';
                          });
                          return;
                        }
                        if (pwd.isEmpty) {
                          setDialogState(() {
                            localError = 'Please enter your master password';
                          });
                          return;
                        }

                        final router = GoRouter.of(context);
                        setDialogState(() {
                          busy = true;
                          localError = null;
                        });

                        try {
                          final payload = await SyncCrypto.decryptPairingPayload(
                            pin: pin,
                            deviceId: _deviceId,
                            encryptedString: encryptedPayload,
                          );

                          final accountId = payload['account_id'] as String?;
                          final idKey = payload['identity_key'] as String?;
                          final serverUrl = payload['server_url'] as String?;

                          if (accountId == null || accountId.isEmpty) {
                            throw const FormatException('Missing account ID in payload');
                          }

                          await _initializeLocalVault(pwd);

                          SettingsStore.syncAccountId = accountId;
                          if (idKey != null && idKey.isNotEmpty) {
                            SettingsStore.syncIdentityPrivateKey = idKey;
                          }
                          SettingsStore.syncServerUrl = serverUrl ?? SettingsStore.defaultSyncServerUrl;
                          SettingsStore.syncEnabled = true;
                          SettingsStore.syncRegisteredOnServer = true;
                          SettingsStore.syncInitialSeeded = true;
                          SettingsStore.syncWatermarkSeq = 0;

                          await SyncCrypto.instance.init();
                          unawaited(SyncEngine.instance.triggerSync(silent: false));

                          if (ctx.mounted) {
                            Navigator.of(ctx).pop();
                          }
                          router.go('/vault');
                        } catch (e) {
                          if (context.mounted) {
                            setDialogState(() {
                              busy = false;
                              localError = 'Invalid PIN or Master Password. Please verify the 6-digit PIN on your active device.';
                            });
                          }
                        }
                      },
                child: busy
                    ? const FilledButtonSpinner(size: 18)
                    : const Text('Restore & Sync Vault'),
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
              borderRadius: BorderRadius.circular(20),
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
                  child: Text(
                    title,
                    style: const TextStyle(fontSize: 18),
                  ),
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
                        borderRadius: BorderRadius.circular(12),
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
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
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
                              localError =
                                  'Incorrect master password. Please verify and try again.';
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
                child: busy
                    ? const FilledButtonSpinner(size: 18)
                    : Text(buttonText),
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

    return Scaffold(
      appBar: buildFrostedAppBar(
        context: context,
        title: 'Existing Account',
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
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
                        borderRadius: BorderRadius.circular(16),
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
                              child: Center(
                                child: CircularProgressIndicator(),
                              ),
                            ),
                    ),
                    const SizedBox(height: 12),
                    if (_pendingEncryptedPayload != null) ...[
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
                        onPressed: () => _handlePendingPayload(_pendingEncryptedPayload!),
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
                        fontFamily: 'monospace',
                        color: primaryBlack.withValues(alpha: 0.6),
                      ),
                    ),
                    const SizedBox(height: 4),
                    TextButton.icon(
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('New Session Code',
                          style: TextStyle(fontSize: 12)),
                      onPressed: _regenerateDeviceAndCode,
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
                        'Scan pairing code displayed on your existing device',
                        style: TextStyle(fontSize: 12),
                      ),
                      trailing: const Icon(Icons.chevron_right, size: 20),
                      onTap: _isProcessing ? null : _scanExistingDeviceQr,
                    ),
                    const Divider(height: 1, indent: 52),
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
    );
  }
}
