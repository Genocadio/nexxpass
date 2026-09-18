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

final class UnsupportedFormatVersionError extends VaultError {
  final int found;
  final int supported;
  const UnsupportedFormatVersionError({required this.found, required this.supported});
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
