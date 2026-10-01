import 'package:flutter/material.dart';

import '../features/vault/screens/qr_scan_screen.dart';

/// How the record editor opens the camera QR scanner.
///
/// The production implementation pushes [QrScanScreen]; tests swap in a fake
/// that hands back a canned code without touching a camera, exactly as
/// `TotpService` swaps out the Rust core.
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

  /// Opens the scanner and returns the decoded text, or null if the user
  /// backed out without scanning.
  Future<String?> scan(BuildContext context);
}

class CameraQrScanner extends QrScanner {
  const CameraQrScanner();

  @override
  Future<String?> scan(BuildContext context) => Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => const QrScanScreen()),
      );
}
