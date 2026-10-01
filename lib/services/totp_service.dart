import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/rust/api/totp.dart' as rust;

/// Validation and generation of authenticator (TOTP) codes.
///
/// A service seam rather than a direct bridge call for the same reason
/// `VaultService` is one: the host test VM cannot load the native library, so
/// widget tests swap in a fake exactly the way they swap
/// `VaultService.instance`. The production default is the Rust core, which is
/// where the RFC 6238 implementation and its known-answer tests live.
abstract class TotpService {
  const TotpService();

  static TotpService _service = RustTotpService();

  /// The active TOTP service (the Rust core unless a test swaps it).
  static TotpService get instance => _service;

  /// Replace the TOTP service instance.
  ///
  /// **Always** reset in `tearDown` / `addTearDown`:
  /// ```dart
  /// TotpService.instance = FakeTotpService();
  /// addTearDown(() => TotpService.instance = RustTotpService());
  /// ```
  @visibleForTesting
  static set instance(TotpService service) => _service = service;

  /// Validate a typed or pasted setup for the edit form.
  ///
  /// Empty input is valid and means "this record has no authenticator"; the
  /// returned `stored` field then carries what to persist.
  Future<rust.TotpSetup> parseSetup(String input);

  /// The code for [stored] (bare base32 or `otpauth://` URI) at [timestamp]
  /// (unix seconds), plus the seconds left before it rolls over.
  Future<rust.TotpCode> generate(String stored, int timestamp);
}

/// The real implementation: pure Rust, needs no unlocked vault.
class RustTotpService extends TotpService {
  const RustTotpService();

  @override
  Future<rust.TotpSetup> parseSetup(String input) =>
      rust.parseTotpSetup(input: input);

  @override
  Future<rust.TotpCode> generate(String stored, int timestamp) =>
      rust.generateTotp(stored: stored, timestamp: timestamp);
}
