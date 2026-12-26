part of '../vault_service.dart';

// Mapping Rust bridge errors to typed VaultErrors.

VaultError _mapError(Object e) {
  // Typed first: the bridge hands over a freezed `NexxError`, whose
  // variants carry the real details (format version, integrity kind, …).
  // String-matching those threw the numbers away and told the user
  // "format 0, supported 1".
  if (e is frb.NexxError) {
    final mapped = switch (e) {
      frb.NexxError_VaultNotFound() => const VaultNotFoundError(),
      frb.NexxError_VaultAlreadyExists() => const VaultAlreadyExistsError(),
      frb.NexxError_InvalidMasterPassword() =>
        const InvalidMasterPasswordError(),
      frb.NexxError_VaultLocked() => const VaultLockedError(),
      frb.NexxError_RecordNotFound() => const RecordNotFoundError(),
      frb.NexxError_FolderNotFound() => const FolderNotFoundError(),
      frb.NexxError_FolderCycle() => const FolderCycleError(),
      frb.NexxError_AttachmentNotFound() => const AttachmentNotFoundError(),
      frb.NexxError_AttachmentTooLarge(:final limit) => AttachmentTooLargeError(
        limit: limit.toInt(),
      ),
      frb.NexxError_VaultIntegrityError(:final kind) => VaultIntegrityError(
        _integrityLabel(kind),
      ),
      frb.NexxError_StorageError(:final field0) => StorageError(field0),
      frb.NexxError_CryptoError(:final field0) => CryptoError(field0),
      frb.NexxError_InvalidRecord(:final field0) => InvalidRecordError(field0),
      frb.NexxError_UnsupportedFormatVersion(:final found, :final supported) =>
        UnsupportedFormatVersionError(found: found, supported: supported),
      frb.NexxError_UnsupportedCryptoProfile(:final found) =>
        UnsupportedCryptoProfileError(found: found),
      frb.NexxError_UnlockThrottled(:final retryAfterSecs) =>
        UnlockThrottledError(retryAfterSecs: retryAfterSecs.toInt()),
      frb.NexxError_DeviceKeyMissing() => const DeviceKeyMissingError(),
    };
    if (mapped is VaultLockedError) {
      VaultService.instance.handleRustVaultLocked();
    }
    return mapped;
  }

  // Fallback for anything that is not a bridge error (a test double, a
  // platform exception, …): FRB freezed errors produce camelCase
  // toString() (e.g. "NexxError.vaultNotFound()"), while runtimeType uses
  // PascalCase ("NexxError_VaultNotFound"). Match against both.
  final msg = e.toString().toLowerCase();
  final typeName = e.runtimeType.toString().toLowerCase();
  final combined = '$msg $typeName';
  if (combined.contains('vaultnotfound')) return const VaultNotFoundError();
  if (combined.contains('vaultalreadyexists')) {
    return const VaultAlreadyExistsError();
  }
  if (combined.contains('invalidmasterpassword')) {
    return const InvalidMasterPasswordError();
  }
  if (combined.contains('vaultlocked')) return const VaultLockedError();
  if (combined.contains('recordnotfound')) return const RecordNotFoundError();
  if (combined.contains('foldernotfound')) return const FolderNotFoundError();
  if (combined.contains('foldercycle')) return const FolderCycleError();
  if (combined.contains('attachmentnotfound')) {
    return const AttachmentNotFoundError();
  }
  if (combined.contains('attachmenttoolarge')) {
    return const AttachmentTooLargeError(limit: 10 * 1024 * 1024);
  }
  if (combined.contains('vaultintegrityerror')) {
    return VaultIntegrityError(e.toString());
  }
  if (combined.contains('unsupportedformatversion')) {
    return const UnsupportedFormatVersionError(found: 0, supported: 0);
  }
  if (combined.contains('unsupportedcryptoprofile')) {
    return const UnsupportedCryptoProfileError(found: 0);
  }
  if (combined.contains('unlockthrottled')) {
    // A test double or platform exception cannot carry the real window; the
    // message stays honest about the lockout without inventing a duration.
    return const UnlockThrottledError(retryAfterSecs: 0);
  }
  if (combined.contains('devicekeymissing')) {
    return const DeviceKeyMissingError();
  }
  if (combined.contains('storageerror')) return StorageError(e.toString());
  if (combined.contains('cryptoerror')) return CryptoError(e.toString());
  if (e is RangeError) {
    return InvalidRecordError(
      'The record payload is incompatible with this app version.',
    );
  }
  if (kDebugMode) {
    debugPrint('[VaultService] Unmapped error type: ${e.runtimeType}');
  }
  return UnknownVaultError(e.runtimeType.toString());
}

/// Turns the bridge's integrity kind into the parenthetical the user sees:
/// `IntegrityFailureKind.missingRecord` explains nothing, "a record was
/// deleted" does.
String _integrityLabel(frb.IntegrityFailureKind kind) => switch (kind) {
  frb.IntegrityFailureKind.missingRecord => 'a record was deleted',
  frb.IntegrityFailureKind.unexpectedRecord => 'an unexpected record appeared',
  frb.IntegrityFailureKind.versionMismatch => 'a record was rolled back',
  frb.IntegrityFailureKind.ciphertextHashMismatch => 'a record was modified',
};
