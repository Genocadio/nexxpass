import 'package:nexxpass/core/rust/api/totp.dart';
import 'package:nexxpass/services/totp_service.dart';

/// A bridge-free [TotpService] for widget tests: the host test VM cannot load
/// the native library, exactly as with [FakeVaultService] for the vault.
///
/// Validation is deliberately dumb — set [rejectWith] to make `parseSetup`
/// fail so a screen's reaction can be asserted. The real parser is covered by
/// the Rust known-answer suite (`rust/src/tests/totp_tests.rs`).
///
/// [FakeVaultService]: vault_service_fake.dart
class FakeTotpService extends TotpService {
  /// Every input `parseSetup` was handed, in order.
  final List<String> parsedInputs = [];

  /// Every stored value `generate` was handed, in order.
  final List<String> generatedFor = [];

  /// When set, every non-empty input is rejected with this message.
  String? rejectWith;

  /// Codes handed out by `generate`, one per call, then repeating the last.
  final List<String> codes;

  /// Seconds left on the *first* generated code (later calls derive it from
  /// the timestamp like the real engine does).
  final int? fixedRemaining;

  FakeTotpService({
    this.rejectWith,
    List<String>? codes,
    this.fixedRemaining,
  }) : codes = codes ?? ['123456'];

  @override
  Future<TotpSetup> parseSetup(String input) async {
    parsedInputs.add(input);
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      return _setup(valid: true, stored: '');
    }
    if (rejectWith != null) {
      return _setup(valid: false, stored: trimmed, error: rejectWith);
    }
    return _setup(valid: true, stored: trimmed);
  }

  @override
  Future<TotpCode> generate(String stored, int timestamp) async {
    generatedFor.add(stored);
    if (stored.isEmpty || stored.contains('!')) {
      return TotpCode(
        valid: false,
        error: 'secret contains characters that are not base32',
        code: '',
        period: 30,
        remaining: 0,
        digits: 6,
      );
    }
    final index = generatedFor.length - 1;
    final code = codes[index.clamp(0, codes.length - 1)];
    final remaining =
        fixedRemaining ?? (30 - (timestamp % 30));
    return TotpCode(
      valid: true,
      error: '',
      code: code,
      period: 30,
      remaining: remaining,
      digits: 6,
    );
  }

  TotpSetup _setup({
    required bool valid,
    required String stored,
    String? error,
  }) {
    return TotpSetup(
      valid: valid,
      error: error ?? '',
      stored: stored,
      period: 30,
      digits: 6,
      algorithm: 'SHA1',
      issuer: '',
      account: '',
    );
  }
}
