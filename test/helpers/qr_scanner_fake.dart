import 'package:material_ui/material_ui.dart';
import 'package:nexxpass/services/qr_scanner.dart';

/// A QR scanner that returns a canned decode instead of opening a camera.
///
/// Counts calls so a test can prove the scan button was wired to the
/// scanner rather than, say, only to manual entry.
class FakeQrScanner extends QrScanner {
  FakeQrScanner({this.result});

  /// What the "camera" sees; null models the user backing out of the
  /// scanner without scanning anything.
  String? result;

  /// How many times `scan` or `scanSync` was invoked.
  int scanCount = 0;

  @override
  Future<String?> scan(BuildContext context) async {
    scanCount++;
    return result;
  }

  @override
  Future<String?> scanSync(BuildContext context) async {
    scanCount++;
    return result;
  }
}
