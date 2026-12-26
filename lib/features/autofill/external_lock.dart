import 'package:flutter/foundation.dart';

/// Hook for a vault lock that originates outside the active Flutter screen
/// (Rust lazy deadline expiry, Android `ACTION_SCREEN_OFF`, macOS screen lock /
/// sleep, browser extension lock, or an epoch bump).
///
/// The root app registers [onLocked] so Riverpod providers, SSH/CLI agent
/// approvals, clipboard state, and the router immediately clear and land on
/// `/unlock`.
abstract final class ExternalLock {
  static VoidCallback? onLocked;
}
