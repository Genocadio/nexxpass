import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../features/settings/screens/sync_qr_scan_screen.dart';
import '../features/vault/screens/qr_scan_screen.dart';

/// Whether the platform can open a camera QR scanner.
///
/// macOS only *displays* QR codes (pairing codes, 2FA setup codes) for
/// another device to scan — it never scans them, so every scan affordance is
/// hidden there and [CameraQrScanner] refuses to open. Matches the repo's
/// macOS detection idiom (`!kIsWeb && defaultTargetPlatform == macOS`), and
/// the test binding reports Android, so the scan flows stay covered by tests
/// on any host.
bool get qrScanSupported =>
    kIsWeb || defaultTargetPlatform != TargetPlatform.macOS;

/// How the app opens camera QR scanners for 2FA setup and Cloud Sync pairing.
///
/// The production implementation pushes [QrScanScreen] for 2FA authenticator
/// setup and [SyncQrScanScreen] for cloud sync pairing. Tests swap in a fake
/// that hands back a canned code without touching a camera.
abstract class QrScanner {
  const QrScanner();

  /// The active QR scanner unless a test replaces it.
  static QrScanner _service = const CameraQrScanner();

  static QrScanner get instance => _service;

  /// Replace the scanner instance.
  ///
  /// **Always** reset in `tearDown` / `addTearDown`, as with
  /// `TotpService.instance`.
  @visibleForTesting
  static set instance(QrScanner service) => _service = service;

  /// Opens the 2FA authenticator camera scanner.
  Future<String?> scan(BuildContext context);

  /// Opens the dedicated Cloud Sync pairing camera scanner.
  Future<String?> scanSync(BuildContext context);
}

class CameraQrScanner extends QrScanner {
  const CameraQrScanner();

  @override
  Future<String?> scan(BuildContext context) async {
    // macOS shows codes instead of scanning them; fail closed in case a
    // hidden affordance is reached anyway.
    if (!qrScanSupported) return null;
    return Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => const QrScanScreen()));
  }

  @override
  Future<String?> scanSync(BuildContext context) async {
    if (!qrScanSupported) return null;
    return Navigator.of(
      context,
    ).push<String>(MaterialPageRoute(builder: (_) => const SyncQrScanScreen()));
  }
}
