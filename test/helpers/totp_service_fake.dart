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
    // Enough of the real parser to exercise the UI: an `otpauth://` link
    // carries its issuer/account, a bare key carries neither.
    final issuer = _issuerOf(trimmed);
    final account = _accountOf(trimmed);
    return _setup(
      valid: true,
      stored: trimmed,
      issuer: issuer,
      account: account,
    );
  }

  static String _issuerOf(String input) {
    if (!input.toLowerCase().startsWith('otpauth://')) return '';
    return Uri.tryParse(input)?.queryParameters['issuer'] ?? '';
  }

  static String _accountOf(String input) {
    if (!input.toLowerCase().startsWith('otpauth://')) return '';
    final uri = Uri.tryParse(input);
    if (uri == null) return '';
    // Path shape: /totp/Issuer:account — the account is what follows the
    // optional issuer prefix.
    final segments = uri.pathSegments;
    if (segments.length < 2) return '';
    final label = segments[1];
    final colon = label.indexOf(':');
    return colon >= 0 ? label.substring(colon + 1) : label;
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
    String issuer = '',
    String account = '',
  }) {
    return TotpSetup(
      valid: valid,
      error: error ?? '',
      stored: stored,
      period: 30,
      digits: 6,
      algorithm: 'SHA1',
      issuer: issuer,
      account: account,
    );
  }
}
