/// Vault error types mirroring the Rust NexxError enum.
/// These are thrown by VaultService and caught by the UI layer.
sealed class VaultError implements Exception {
  const VaultError();

  @override
  String toString() => userMessage;

  /// A safe message to display to the user.
  /// NEVER includes key material, passwords, or record content.
  String get userMessage;
}

final class VaultNotFoundError extends VaultError {
  const VaultNotFoundError();
  @override
  String get userMessage => 'No vault found. Please create a new vault.';
}

final class VaultAlreadyExistsError extends VaultError {
  const VaultAlreadyExistsError();
  @override
  String get userMessage => 'A vault already exists.';
}

final class InvalidMasterPasswordError extends VaultError {
  const InvalidMasterPasswordError();
  @override
  String get userMessage => 'Incorrect password. Please try again.';
}

/// Too many consecutive failed master-password verifications: the attempt was
/// refused *before* any key derivation ran, so this is not a wrong-password
/// error and must never be reported as one.
///
/// See `docs/security.md` §9 and the Rust `vault::throttle` module.
/// The master password needs this device's Secret Key, and it is not
/// stored here any more (an OS reinstall or a cleared keychain). The master
/// password alone cannot open this vault: Touch ID / biometric unlock still
/// can if enrolled; otherwise restore from sync or a recovery export.
final class DeviceKeyMissingError extends VaultError {
  const DeviceKeyMissingError();

  @override
  String get userMessage =>
      "This device's Secret Key is missing, so the master password alone "
      'cannot open this vault. Use Touch ID or fingerprint unlock if set up, '
      'or restore from sync or your recovery export.';
}

final class UnlockThrottledError extends VaultError {
  /// Seconds remaining before another attempt will be accepted.
  final int retryAfterSecs;

  const UnlockThrottledError({required this.retryAfterSecs});

  @override
  String get userMessage =>
      'Too many failed attempts. Try again in ${_formatWait(retryAfterSecs)}.';

  /// A human-friendly wait: seconds under a minute, otherwise rounded up to
  /// whole minutes and hours. Rounds up so a still-open window is never
  /// reported as "0 seconds".
  static String _formatWait(int seconds) {
    if (seconds <= 1) return 'a moment';
    if (seconds < 60) return '$seconds seconds';
    final minutes = (seconds / 60).ceil();
    if (minutes < 60) return minutes == 1 ? '1 minute' : '$minutes minutes';
    final hours = (minutes / 60).ceil();
    return hours == 1 ? '1 hour' : '$hours hours';
  }
}

final class VaultLockedError extends VaultError {
  const VaultLockedError();
  @override
  String get userMessage => 'Vault is locked. Please unlock first.';
}

final class VaultIntegrityError extends VaultError {
  final String kind;
  const VaultIntegrityError(this.kind);
  @override
  String get userMessage =>
      'Vault integrity check failed ($kind). The vault file may have been tampered with.';
}

final class RecordNotFoundError extends VaultError {
  const RecordNotFoundError();
  @override
  String get userMessage => 'Record not found.';
}

final class FolderNotFoundError extends VaultError {
  const FolderNotFoundError();
  @override
  String get userMessage => 'That folder no longer exists.';
}

final class FolderCycleError extends VaultError {
  const FolderCycleError();
  @override
  String get userMessage => 'A folder cannot be moved inside itself.';
}

final class AttachmentNotFoundError extends VaultError {
  const AttachmentNotFoundError();
  @override
  String get userMessage => 'That attachment is no longer available.';
}

final class AttachmentTooLargeError extends VaultError {
  final int limit;
  const AttachmentTooLargeError({required this.limit});
  @override
  String get userMessage =>
      'That file is too large. Attachments can be up to '
      '${(limit / (1024 * 1024)).round()} MB.';
}

final class StorageError extends VaultError {
  final String detail;
  const StorageError(this.detail);
  @override
  String get userMessage => 'Storage error. Please check available disk space.';
}

final class CryptoError extends VaultError {
  final String detail;
  const CryptoError(this.detail);
  @override
  String get userMessage => 'A cryptographic error occurred.';
}

final class InvalidRecordError extends VaultError {
  final String detail;
  const InvalidRecordError(this.detail);
  @override
  String get userMessage =>
      'This record is invalid or was created by an incompatible version.';
}

final class UnsupportedFormatVersionError extends VaultError {
  final int found;
  final int supported;
  const UnsupportedFormatVersionError({
    required this.found,
    required this.supported,
  });
  @override
  String get userMessage =>
      'This vault was created by a newer version of NexxPass (format $found, supported: $supported). '
      'Please update the app.';
}

final class UnsupportedCryptoProfileError extends VaultError {
  final int found;
  const UnsupportedCryptoProfileError({required this.found});
  @override
  String get userMessage =>
      'This vault uses a cryptographic profile this version of NexxPass does not support '
      '(profile $found). Please update the app.';
}

final class UnknownVaultError extends VaultError {
  final String detail;
  const UnknownVaultError(this.detail);
  @override
  String get userMessage => 'An unexpected error occurred.';
}
