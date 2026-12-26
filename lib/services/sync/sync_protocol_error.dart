import 'dart:io';

/// Stable machine-readable sync protocol error codes.
///
/// The server keeps emitting its legacy lowercase `error.code` values during
/// rollout and additionally advertises `error.code_canonical`. Clients accept
/// both, so old servers and old clients keep working while the protocol moves
/// to typed errors.
abstract class SyncErrorCode {
  static const String invalidInput = 'INVALID_INPUT';
  static const String invalidCheckpoint = 'INVALID_CHECKPOINT';
  static const String sessionExpired = 'SESSION_EXPIRED';
  static const String quotaExceeded = 'QUOTA_EXCEEDED';
  static const String versionConflict = 'VERSION_CONFLICT';
  static const String itemGone = 'ITEM_GONE';
  static const String deleteProofRequired = 'DELETE_PROOF_REQUIRED';
  static const String deviceRevoked = 'DEVICE_REVOKED';
  static const String syncDisabled = 'SYNC_DISABLED';
  static const String rateLimited = 'RATE_LIMITED';
  static const String conflict = 'CONFLICT';
  static const String invalidSignature = 'INVALID_SIGNATURE';
  static const String httpError = 'HTTP_ERROR';
}

const Map<String, String> _legacyErrorCodes = <String, String>{
  'invalid_input': SyncErrorCode.invalidInput,
  'bad_request': SyncErrorCode.invalidInput,
  'resync_required': SyncErrorCode.invalidCheckpoint,
  'invalid_checkpoint': SyncErrorCode.invalidCheckpoint,
  'checkpoint_mismatch': SyncErrorCode.invalidCheckpoint,
  'session_expired': SyncErrorCode.sessionExpired,
  'session_invalid': SyncErrorCode.sessionExpired,
  'quota_exceeded': SyncErrorCode.quotaExceeded,
  'version_conflict': SyncErrorCode.versionConflict,
  'base_version_conflict': SyncErrorCode.versionConflict,
  'item_deleted': SyncErrorCode.itemGone,
  'item_gone': SyncErrorCode.itemGone,
  'delete_proof_required': SyncErrorCode.deleteProofRequired,
  'device_revoked': SyncErrorCode.deviceRevoked,
  'sync_disabled': SyncErrorCode.syncDisabled,
  'rate_limited': SyncErrorCode.rateLimited,
  'conflict': SyncErrorCode.conflict,
  'invalid_signature': SyncErrorCode.invalidSignature,
};

/// Normalizes both canonical and legacy wire codes to a canonical code.
///
/// Accepts bare codes (`quota_exceeded`) and the `code: message` shape used by
/// [HttpException] so fakes and older error bodies remain parseable.
String canonicalSyncErrorCode(String rawCode) {
  final token = rawCode.trim().split(':').first.trim();
  if (token.isEmpty) return SyncErrorCode.httpError;
  final mapped = _legacyErrorCodes[token.toLowerCase()];
  if (mapped != null) return mapped;
  return token.toUpperCase();
}

/// An [HttpException] enriched with the normalized protocol error code.
///
/// It deliberately extends [HttpException] so existing network error handling
/// continues to work during rollout.
class SyncProtocolError extends HttpException {
  final String code;
  final String? legacyCode;
  final int? statusCode;

  /// How long the server asked us to wait (`retry_after_s`), if it did.
  final int? retryAfterSeconds;

  SyncProtocolError({
    required this.code,
    required String message,
    this.legacyCode,
    this.statusCode,
    this.retryAfterSeconds,
    Uri? uri,
  }) : super(message, uri: uri);

  factory SyncProtocolError.fromServerResponse({
    required String rawCode,
    String? canonicalCode,
    required String message,
    int? statusCode,
    int? retryAfterSeconds,
    Uri? uri,
  }) {
    final normalized = canonicalSyncErrorCode(canonicalCode ?? rawCode);
    return SyncProtocolError(
      code: normalized,
      legacyCode: rawCode.toUpperCase() == normalized ? null : rawCode,
      message: message,
      statusCode: statusCode,
      retryAfterSeconds: retryAfterSeconds,
      uri: uri,
    );
  }

  /// Builds a typed error from the server's `error` object.
  factory SyncProtocolError.fromErrorBody({
    required Map<String, dynamic> body,
    int? statusCode,
    Uri? uri,
    String? fallbackMessage,
  }) {
    final rawCode = (body['code'] ?? 'http_${statusCode ?? 0}').toString();
    final message =
        (body['message'] as String?) ??
        fallbackMessage ??
        'HTTP ${statusCode ?? 0}';
    return SyncProtocolError.fromServerResponse(
      rawCode: rawCode,
      canonicalCode: body['code_canonical'] as String?,
      message: message,
      statusCode: statusCode,
      retryAfterSeconds: (body['retry_after_s'] as num?)?.toInt(),
      uri: uri,
    );
  }

  @override
  String toString() => 'SyncProtocolError($code): $message';
}

/// Returns the normalized protocol code for [error], or `null` when the error
/// has no protocol code (for example a socket failure).
String? syncErrorCode(Object error) {
  if (error is SyncProtocolError) return error.code;
  if (error is HttpException) {
    return canonicalSyncErrorCode(error.message);
  }
  return null;
}

bool matchesSyncErrorCode(Object error, String code) {
  return syncErrorCode(error) == code;
}

bool matchesAnySyncErrorCode(Object error, Iterable<String> codes) {
  final code = syncErrorCode(error);
  return code != null && codes.contains(code);
}

/// Errors that mean the server rejected our checkpoint/continuation token and
/// the pull must restart from a clean checkpoint. Includes the legacy
/// `invalid_input` and `resync_required` wire codes.
const Set<String> pullCheckpointResetCodes = <String>{
  SyncErrorCode.invalidInput,
  SyncErrorCode.invalidCheckpoint,
};

bool isPullCheckpointResetError(Object error) =>
    matchesAnySyncErrorCode(error, pullCheckpointResetCodes);

/// The account's sync key was rotated by another device, and this device
/// only holds the old one: it can neither read new items nor write ones the
/// server accepts. Until this client implements rotation hand-off, the fix
/// is to pair the device again (which delivers the current key).
class SyncKeyRotatedError implements Exception {
  const SyncKeyRotatedError({
    this.seenKeyVersion,
    required this.heldKeyVersion,
  });

  /// The version the server used, when known.
  final int? seenKeyVersion;
  final int heldKeyVersion;

  /// What the person sees.
  static const String userMessage =
      'The sync key was changed on another device. Pair this device again '
      'to keep syncing.';

  @override
  String toString() =>
      'SyncKeyRotatedError(seen: $seenKeyVersion, held: $heldKeyVersion)';
}
