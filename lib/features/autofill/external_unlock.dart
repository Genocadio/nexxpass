import 'package:flutter/foundation.dart';

/// Hook for a vault unlock that happens outside the unlock screen.
///
/// The native AutoFill and passkey unlock prompts unlock the vault through
/// the autofill bridge (`unlockWithBiometric` / `unlockWithPassword`); the
/// app sets [onUnlocked] so the router and unlock screen agree the vault is
/// open afterwards.
abstract final class ExternalUnlock {
  static VoidCallback? onUnlocked;
}
