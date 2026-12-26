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

part '../widgets/link/link_pairing_session.dart';
part '../widgets/link/link_scan_join.dart';
part '../widgets/link/link_recovery_import.dart';
part '../widgets/link/link_password_dialogs.dart';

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

  /// Phones and tablets lead with scanning the other device's code; the Mac
  /// leads with showing its own.
  bool get _scanFirst => qrScanSupported && !isMacOSUi;

  /// "Show a code instead" was chosen (scan-first layouts only).
  bool _showingOwnCode = false;

  void _showOwnCode() {
    _setState(() => _showingOwnCode = true);
    if (_pairingUri.isEmpty) unawaited(_buildPairingUri());
  }

  /// The secret in this device's own pairing QR (`ps=`), new with each QR.
  List<int>? _qrSecret;

  /// The secret from a scanned `pair-invite` QR.
  List<int>? _inviteSecret;

  /// Credentials arrive keyed to one of these secrets; nothing else is
  /// accepted, so the server that relays them cannot write its own.
  void _replaceSecret(List<int>? old, List<int>? next, bool invite) {
    old?.fillRange(0, old.length, 0);
    if (invite) {
      _inviteSecret = next;
    } else {
      _qrSecret = next;
    }
  }

  /// Part-file extensions cannot call the protected [setState]; they call
  /// this instead.
  void _setState(VoidCallback fn) => setState(fn);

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

    // Where a camera scans best, the other device usually shows its code:
    // this device's own code (and its server session) waits until asked.
    if (!_scanFirst) _buildPairingUri();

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
    _replaceSecret(_qrSecret, null, false);
    _replaceSecret(_inviteSecret, null, true);
    if (widget.syncClient == null) {
      _syncClient.close();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = isDark ? Colors.white : const Color(0xFF111114);

    final isMacOS =
        !kIsWeb && (isMacOSUi || theme.platform == TargetPlatform.macOS);

    if (isMacOS) {
      final accent = MacosUiTokens.accentOf(context);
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
                                    PairingCodeView(_activeSasCode!, size: 26),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Tap this on your other device',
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
                    if (_scanFirst &&
                        !_showingOwnCode &&
                        _activeSasCode == null &&
                        _pendingEncryptedPayload == null)
                      _buildScanFirstHero(theme, primaryBlack)
                    else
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
                                    color: theme.colorScheme.onSurface
                                        .withValues(alpha: 0.08),
                                  ),
                                ),
                                child: Column(
                                  children: [
                                    PairingCodeView(_activeSasCode!, size: 28),
                                    const SizedBox(height: 8),
                                    Text(
                                      'Tap this on your other device',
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
                                icon: const Icon(
                                  Icons.lock_open_rounded,
                                  size: 18,
                                ),
                                label: const Text('Enter Master Password'),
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
                            if (_scanFirst &&
                                _activeSasCode == null &&
                                _pendingEncryptedPayload == null) ...[
                              const SizedBox(height: 8),
                              TextButton.icon(
                                key: const Key('link_scan_instead'),
                                onPressed: _isProcessing
                                    ? null
                                    : _scanExistingDeviceQr,
                                icon: const Icon(
                                  Icons.qr_code_scanner,
                                  size: 18,
                                ),
                                label: const Text('Scan a code instead'),
                              ),
                            ],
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

  /// Phones: the other device (usually a computer) shows its pairing code
  /// and this one scans it. Showing this device's own code stays one tap
  /// away, for when the camera cannot be used.
  Widget _buildScanFirstHero(ThemeData theme, Color primaryBlack) {
    return FrostedSettingsCard(
      margin: EdgeInsets.zero,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(
            Icons.qr_code_scanner_rounded,
            size: 44,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: 12),
          Text(
            'Scan your other device',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: primaryBlack,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'On a device already signed in, open Settings → Sync → Show '
            'Pairing QR Code, then scan it here.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: primaryBlack.withValues(alpha: 0.7),
              height: 1.35,
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const Key('link_scan_primary'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(double.infinity, 50),
            ),
            onPressed: _isProcessing ? null : _scanExistingDeviceQr,
            icon: const Icon(Icons.qr_code_scanner, size: 20),
            label: const Text('Scan QR Code'),
          ),
          const SizedBox(height: 6),
          TextButton(
            key: const Key('link_show_code'),
            onPressed: _isProcessing ? null : _showOwnCode,
            child: const Text('Show a code instead'),
          ),
        ],
      ),
    );
  }
}
