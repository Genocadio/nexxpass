import 'dart:typed_data';

/// Hands the master password just typed on the create-vault screen to the
/// setup step that follows, once, so turning on quick unlock there needs no
/// second typing. Never passed through the router (its state outlives the
/// screen); [take] empties the hold, and anything left is zeroed by [clear].
class SetupPasswordHold {
  SetupPasswordHold._();

  static Uint8List? _bytes;

  /// Keeps [bytes] for the next [take], zeroing anything held before.
  static void hold(Uint8List bytes) {
    clear();
    _bytes = bytes;
  }

  /// The held bytes, now owned by the caller (who zeroes them), or null.
  static Uint8List? take() {
    final bytes = _bytes;
    _bytes = null;
    return bytes;
  }

  /// Zeroes and drops whatever is held.
  static void clear() {
    final bytes = _bytes;
    _bytes = null;
    bytes?.fillRange(0, bytes.length, 0);
  }
}
