// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'errors.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

T _$identity<T>(T value) => value;

final _privateConstructorUsedError = UnsupportedError(
  'It seems like you constructed your class using `MyClass._()`. This constructor is only meant to be used by freezed and you are not supposed to need it nor use it.\nPlease check the documentation here for more information: https://github.com/rrousselGit/freezed#adding-getters-and-methods-to-our-models',
);

/// @nodoc
mixin _$NexxError {
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) => throw _privateConstructorUsedError;
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) => throw _privateConstructorUsedError;
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) => throw _privateConstructorUsedError;
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) => throw _privateConstructorUsedError;
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) => throw _privateConstructorUsedError;
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class $NexxErrorCopyWith<$Res> {
  factory $NexxErrorCopyWith(NexxError value, $Res Function(NexxError) then) =
      _$NexxErrorCopyWithImpl<$Res, NexxError>;
}

/// @nodoc
class _$NexxErrorCopyWithImpl<$Res, $Val extends NexxError>
    implements $NexxErrorCopyWith<$Res> {
  _$NexxErrorCopyWithImpl(this._value, this._then);

  // ignore: unused_field
  final $Val _value;
  // ignore: unused_field
  final $Res Function($Val) _then;

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc
abstract class _$$NexxError_VaultNotFoundImplCopyWith<$Res> {
  factory _$$NexxError_VaultNotFoundImplCopyWith(
    _$NexxError_VaultNotFoundImpl value,
    $Res Function(_$NexxError_VaultNotFoundImpl) then,
  ) = __$$NexxError_VaultNotFoundImplCopyWithImpl<$Res>;
}

/// @nodoc
class __$$NexxError_VaultNotFoundImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_VaultNotFoundImpl>
    implements _$$NexxError_VaultNotFoundImplCopyWith<$Res> {
  __$$NexxError_VaultNotFoundImplCopyWithImpl(
    _$NexxError_VaultNotFoundImpl _value,
    $Res Function(_$NexxError_VaultNotFoundImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc

class _$NexxError_VaultNotFoundImpl extends NexxError_VaultNotFound {
  const _$NexxError_VaultNotFoundImpl() : super._();

  @override
  String toString() {
    return 'NexxError.vaultNotFound()';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_VaultNotFoundImpl);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return vaultNotFound();
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return vaultNotFound?.call();
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (vaultNotFound != null) {
      return vaultNotFound();
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return vaultNotFound(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return vaultNotFound?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (vaultNotFound != null) {
      return vaultNotFound(this);
    }
    return orElse();
  }
}

abstract class NexxError_VaultNotFound extends NexxError {
  const factory NexxError_VaultNotFound() = _$NexxError_VaultNotFoundImpl;
  const NexxError_VaultNotFound._() : super._();
}

/// @nodoc
abstract class _$$NexxError_VaultAlreadyExistsImplCopyWith<$Res> {
  factory _$$NexxError_VaultAlreadyExistsImplCopyWith(
    _$NexxError_VaultAlreadyExistsImpl value,
    $Res Function(_$NexxError_VaultAlreadyExistsImpl) then,
  ) = __$$NexxError_VaultAlreadyExistsImplCopyWithImpl<$Res>;
}

/// @nodoc
class __$$NexxError_VaultAlreadyExistsImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_VaultAlreadyExistsImpl>
    implements _$$NexxError_VaultAlreadyExistsImplCopyWith<$Res> {
  __$$NexxError_VaultAlreadyExistsImplCopyWithImpl(
    _$NexxError_VaultAlreadyExistsImpl _value,
    $Res Function(_$NexxError_VaultAlreadyExistsImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc

class _$NexxError_VaultAlreadyExistsImpl extends NexxError_VaultAlreadyExists {
  const _$NexxError_VaultAlreadyExistsImpl() : super._();

  @override
  String toString() {
    return 'NexxError.vaultAlreadyExists()';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_VaultAlreadyExistsImpl);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return vaultAlreadyExists();
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return vaultAlreadyExists?.call();
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (vaultAlreadyExists != null) {
      return vaultAlreadyExists();
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return vaultAlreadyExists(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return vaultAlreadyExists?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (vaultAlreadyExists != null) {
      return vaultAlreadyExists(this);
    }
    return orElse();
  }
}

abstract class NexxError_VaultAlreadyExists extends NexxError {
  const factory NexxError_VaultAlreadyExists() =
      _$NexxError_VaultAlreadyExistsImpl;
  const NexxError_VaultAlreadyExists._() : super._();
}

/// @nodoc
abstract class _$$NexxError_InvalidMasterPasswordImplCopyWith<$Res> {
  factory _$$NexxError_InvalidMasterPasswordImplCopyWith(
    _$NexxError_InvalidMasterPasswordImpl value,
    $Res Function(_$NexxError_InvalidMasterPasswordImpl) then,
  ) = __$$NexxError_InvalidMasterPasswordImplCopyWithImpl<$Res>;
}

/// @nodoc
class __$$NexxError_InvalidMasterPasswordImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_InvalidMasterPasswordImpl>
    implements _$$NexxError_InvalidMasterPasswordImplCopyWith<$Res> {
  __$$NexxError_InvalidMasterPasswordImplCopyWithImpl(
    _$NexxError_InvalidMasterPasswordImpl _value,
    $Res Function(_$NexxError_InvalidMasterPasswordImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc

class _$NexxError_InvalidMasterPasswordImpl
    extends NexxError_InvalidMasterPassword {
  const _$NexxError_InvalidMasterPasswordImpl() : super._();

  @override
  String toString() {
    return 'NexxError.invalidMasterPassword()';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_InvalidMasterPasswordImpl);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return invalidMasterPassword();
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return invalidMasterPassword?.call();
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (invalidMasterPassword != null) {
      return invalidMasterPassword();
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return invalidMasterPassword(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return invalidMasterPassword?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (invalidMasterPassword != null) {
      return invalidMasterPassword(this);
    }
    return orElse();
  }
}

abstract class NexxError_InvalidMasterPassword extends NexxError {
  const factory NexxError_InvalidMasterPassword() =
      _$NexxError_InvalidMasterPasswordImpl;
  const NexxError_InvalidMasterPassword._() : super._();
}

/// @nodoc
abstract class _$$NexxError_VaultLockedImplCopyWith<$Res> {
  factory _$$NexxError_VaultLockedImplCopyWith(
    _$NexxError_VaultLockedImpl value,
    $Res Function(_$NexxError_VaultLockedImpl) then,
  ) = __$$NexxError_VaultLockedImplCopyWithImpl<$Res>;
}

/// @nodoc
class __$$NexxError_VaultLockedImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_VaultLockedImpl>
    implements _$$NexxError_VaultLockedImplCopyWith<$Res> {
  __$$NexxError_VaultLockedImplCopyWithImpl(
    _$NexxError_VaultLockedImpl _value,
    $Res Function(_$NexxError_VaultLockedImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc

class _$NexxError_VaultLockedImpl extends NexxError_VaultLocked {
  const _$NexxError_VaultLockedImpl() : super._();

  @override
  String toString() {
    return 'NexxError.vaultLocked()';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_VaultLockedImpl);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return vaultLocked();
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return vaultLocked?.call();
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (vaultLocked != null) {
      return vaultLocked();
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return vaultLocked(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return vaultLocked?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (vaultLocked != null) {
      return vaultLocked(this);
    }
    return orElse();
  }
}

abstract class NexxError_VaultLocked extends NexxError {
  const factory NexxError_VaultLocked() = _$NexxError_VaultLockedImpl;
  const NexxError_VaultLocked._() : super._();
}

/// @nodoc
abstract class _$$NexxError_VaultIntegrityErrorImplCopyWith<$Res> {
  factory _$$NexxError_VaultIntegrityErrorImplCopyWith(
    _$NexxError_VaultIntegrityErrorImpl value,
    $Res Function(_$NexxError_VaultIntegrityErrorImpl) then,
  ) = __$$NexxError_VaultIntegrityErrorImplCopyWithImpl<$Res>;
  @useResult
  $Res call({IntegrityFailureKind kind});
}

/// @nodoc
class __$$NexxError_VaultIntegrityErrorImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_VaultIntegrityErrorImpl>
    implements _$$NexxError_VaultIntegrityErrorImplCopyWith<$Res> {
  __$$NexxError_VaultIntegrityErrorImplCopyWithImpl(
    _$NexxError_VaultIntegrityErrorImpl _value,
    $Res Function(_$NexxError_VaultIntegrityErrorImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({Object? kind = null}) {
    return _then(
      _$NexxError_VaultIntegrityErrorImpl(
        kind: null == kind
            ? _value.kind
            : kind // ignore: cast_nullable_to_non_nullable
                  as IntegrityFailureKind,
      ),
    );
  }
}

/// @nodoc

class _$NexxError_VaultIntegrityErrorImpl
    extends NexxError_VaultIntegrityError {
  const _$NexxError_VaultIntegrityErrorImpl({required this.kind}) : super._();

  @override
  final IntegrityFailureKind kind;

  @override
  String toString() {
    return 'NexxError.vaultIntegrityError(kind: $kind)';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_VaultIntegrityErrorImpl &&
            (identical(other.kind, kind) || other.kind == kind));
  }

  @override
  int get hashCode => Object.hash(runtimeType, kind);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  @pragma('vm:prefer-inline')
  _$$NexxError_VaultIntegrityErrorImplCopyWith<
    _$NexxError_VaultIntegrityErrorImpl
  >
  get copyWith =>
      __$$NexxError_VaultIntegrityErrorImplCopyWithImpl<
        _$NexxError_VaultIntegrityErrorImpl
      >(this, _$identity);

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return vaultIntegrityError(kind);
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return vaultIntegrityError?.call(kind);
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (vaultIntegrityError != null) {
      return vaultIntegrityError(kind);
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return vaultIntegrityError(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return vaultIntegrityError?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (vaultIntegrityError != null) {
      return vaultIntegrityError(this);
    }
    return orElse();
  }
}

abstract class NexxError_VaultIntegrityError extends NexxError {
  const factory NexxError_VaultIntegrityError({
    required IntegrityFailureKind kind,
  }) = _$NexxError_VaultIntegrityErrorImpl;
  const NexxError_VaultIntegrityError._() : super._();

  IntegrityFailureKind get kind;

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  _$$NexxError_VaultIntegrityErrorImplCopyWith<
    _$NexxError_VaultIntegrityErrorImpl
  >
  get copyWith => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class _$$NexxError_RecordNotFoundImplCopyWith<$Res> {
  factory _$$NexxError_RecordNotFoundImplCopyWith(
    _$NexxError_RecordNotFoundImpl value,
    $Res Function(_$NexxError_RecordNotFoundImpl) then,
  ) = __$$NexxError_RecordNotFoundImplCopyWithImpl<$Res>;
}

/// @nodoc
class __$$NexxError_RecordNotFoundImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_RecordNotFoundImpl>
    implements _$$NexxError_RecordNotFoundImplCopyWith<$Res> {
  __$$NexxError_RecordNotFoundImplCopyWithImpl(
    _$NexxError_RecordNotFoundImpl _value,
    $Res Function(_$NexxError_RecordNotFoundImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc

class _$NexxError_RecordNotFoundImpl extends NexxError_RecordNotFound {
  const _$NexxError_RecordNotFoundImpl() : super._();

  @override
  String toString() {
    return 'NexxError.recordNotFound()';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_RecordNotFoundImpl);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return recordNotFound();
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return recordNotFound?.call();
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (recordNotFound != null) {
      return recordNotFound();
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return recordNotFound(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return recordNotFound?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (recordNotFound != null) {
      return recordNotFound(this);
    }
    return orElse();
  }
}

abstract class NexxError_RecordNotFound extends NexxError {
  const factory NexxError_RecordNotFound() = _$NexxError_RecordNotFoundImpl;
  const NexxError_RecordNotFound._() : super._();
}

/// @nodoc
abstract class _$$NexxError_FolderNotFoundImplCopyWith<$Res> {
  factory _$$NexxError_FolderNotFoundImplCopyWith(
    _$NexxError_FolderNotFoundImpl value,
    $Res Function(_$NexxError_FolderNotFoundImpl) then,
  ) = __$$NexxError_FolderNotFoundImplCopyWithImpl<$Res>;
}

/// @nodoc
class __$$NexxError_FolderNotFoundImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_FolderNotFoundImpl>
    implements _$$NexxError_FolderNotFoundImplCopyWith<$Res> {
  __$$NexxError_FolderNotFoundImplCopyWithImpl(
    _$NexxError_FolderNotFoundImpl _value,
    $Res Function(_$NexxError_FolderNotFoundImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc

class _$NexxError_FolderNotFoundImpl extends NexxError_FolderNotFound {
  const _$NexxError_FolderNotFoundImpl() : super._();

  @override
  String toString() {
    return 'NexxError.folderNotFound()';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_FolderNotFoundImpl);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return folderNotFound();
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return folderNotFound?.call();
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (folderNotFound != null) {
      return folderNotFound();
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return folderNotFound(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return folderNotFound?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (folderNotFound != null) {
      return folderNotFound(this);
    }
    return orElse();
  }
}

abstract class NexxError_FolderNotFound extends NexxError {
  const factory NexxError_FolderNotFound() = _$NexxError_FolderNotFoundImpl;
  const NexxError_FolderNotFound._() : super._();
}

/// @nodoc
abstract class _$$NexxError_AttachmentNotFoundImplCopyWith<$Res> {
  factory _$$NexxError_AttachmentNotFoundImplCopyWith(
    _$NexxError_AttachmentNotFoundImpl value,
    $Res Function(_$NexxError_AttachmentNotFoundImpl) then,
  ) = __$$NexxError_AttachmentNotFoundImplCopyWithImpl<$Res>;
}

/// @nodoc
class __$$NexxError_AttachmentNotFoundImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_AttachmentNotFoundImpl>
    implements _$$NexxError_AttachmentNotFoundImplCopyWith<$Res> {
  __$$NexxError_AttachmentNotFoundImplCopyWithImpl(
    _$NexxError_AttachmentNotFoundImpl _value,
    $Res Function(_$NexxError_AttachmentNotFoundImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc

class _$NexxError_AttachmentNotFoundImpl extends NexxError_AttachmentNotFound {
  const _$NexxError_AttachmentNotFoundImpl() : super._();

  @override
  String toString() {
    return 'NexxError.attachmentNotFound()';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_AttachmentNotFoundImpl);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return attachmentNotFound();
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return attachmentNotFound?.call();
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (attachmentNotFound != null) {
      return attachmentNotFound();
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return attachmentNotFound(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return attachmentNotFound?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (attachmentNotFound != null) {
      return attachmentNotFound(this);
    }
    return orElse();
  }
}

abstract class NexxError_AttachmentNotFound extends NexxError {
  const factory NexxError_AttachmentNotFound() =
      _$NexxError_AttachmentNotFoundImpl;
  const NexxError_AttachmentNotFound._() : super._();
}

/// @nodoc
abstract class _$$NexxError_InvalidRecordImplCopyWith<$Res> {
  factory _$$NexxError_InvalidRecordImplCopyWith(
    _$NexxError_InvalidRecordImpl value,
    $Res Function(_$NexxError_InvalidRecordImpl) then,
  ) = __$$NexxError_InvalidRecordImplCopyWithImpl<$Res>;
  @useResult
  $Res call({String field0});
}

/// @nodoc
class __$$NexxError_InvalidRecordImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_InvalidRecordImpl>
    implements _$$NexxError_InvalidRecordImplCopyWith<$Res> {
  __$$NexxError_InvalidRecordImplCopyWithImpl(
    _$NexxError_InvalidRecordImpl _value,
    $Res Function(_$NexxError_InvalidRecordImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({Object? field0 = null}) {
    return _then(
      _$NexxError_InvalidRecordImpl(
        null == field0
            ? _value.field0
            : field0 // ignore: cast_nullable_to_non_nullable
                  as String,
      ),
    );
  }
}

/// @nodoc

class _$NexxError_InvalidRecordImpl extends NexxError_InvalidRecord {
  const _$NexxError_InvalidRecordImpl(this.field0) : super._();

  @override
  final String field0;

  @override
  String toString() {
    return 'NexxError.invalidRecord(field0: $field0)';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_InvalidRecordImpl &&
            (identical(other.field0, field0) || other.field0 == field0));
  }

  @override
  int get hashCode => Object.hash(runtimeType, field0);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  @pragma('vm:prefer-inline')
  _$$NexxError_InvalidRecordImplCopyWith<_$NexxError_InvalidRecordImpl>
  get copyWith =>
      __$$NexxError_InvalidRecordImplCopyWithImpl<
        _$NexxError_InvalidRecordImpl
      >(this, _$identity);

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return invalidRecord(field0);
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return invalidRecord?.call(field0);
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (invalidRecord != null) {
      return invalidRecord(field0);
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return invalidRecord(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return invalidRecord?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (invalidRecord != null) {
      return invalidRecord(this);
    }
    return orElse();
  }
}

abstract class NexxError_InvalidRecord extends NexxError {
  const factory NexxError_InvalidRecord(String field0) =
      _$NexxError_InvalidRecordImpl;
  const NexxError_InvalidRecord._() : super._();

  String get field0;

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  _$$NexxError_InvalidRecordImplCopyWith<_$NexxError_InvalidRecordImpl>
  get copyWith => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class _$$NexxError_AttachmentTooLargeImplCopyWith<$Res> {
  factory _$$NexxError_AttachmentTooLargeImplCopyWith(
    _$NexxError_AttachmentTooLargeImpl value,
    $Res Function(_$NexxError_AttachmentTooLargeImpl) then,
  ) = __$$NexxError_AttachmentTooLargeImplCopyWithImpl<$Res>;
  @useResult
  $Res call({BigInt limit});
}

/// @nodoc
class __$$NexxError_AttachmentTooLargeImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_AttachmentTooLargeImpl>
    implements _$$NexxError_AttachmentTooLargeImplCopyWith<$Res> {
  __$$NexxError_AttachmentTooLargeImplCopyWithImpl(
    _$NexxError_AttachmentTooLargeImpl _value,
    $Res Function(_$NexxError_AttachmentTooLargeImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({Object? limit = null}) {
    return _then(
      _$NexxError_AttachmentTooLargeImpl(
        limit: null == limit
            ? _value.limit
            : limit // ignore: cast_nullable_to_non_nullable
                  as BigInt,
      ),
    );
  }
}

/// @nodoc

class _$NexxError_AttachmentTooLargeImpl extends NexxError_AttachmentTooLarge {
  const _$NexxError_AttachmentTooLargeImpl({required this.limit}) : super._();

  @override
  final BigInt limit;

  @override
  String toString() {
    return 'NexxError.attachmentTooLarge(limit: $limit)';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_AttachmentTooLargeImpl &&
            (identical(other.limit, limit) || other.limit == limit));
  }

  @override
  int get hashCode => Object.hash(runtimeType, limit);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  @pragma('vm:prefer-inline')
  _$$NexxError_AttachmentTooLargeImplCopyWith<
    _$NexxError_AttachmentTooLargeImpl
  >
  get copyWith =>
      __$$NexxError_AttachmentTooLargeImplCopyWithImpl<
        _$NexxError_AttachmentTooLargeImpl
      >(this, _$identity);

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return attachmentTooLarge(limit);
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return attachmentTooLarge?.call(limit);
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (attachmentTooLarge != null) {
      return attachmentTooLarge(limit);
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return attachmentTooLarge(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return attachmentTooLarge?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (attachmentTooLarge != null) {
      return attachmentTooLarge(this);
    }
    return orElse();
  }
}

abstract class NexxError_AttachmentTooLarge extends NexxError {
  const factory NexxError_AttachmentTooLarge({required BigInt limit}) =
      _$NexxError_AttachmentTooLargeImpl;
  const NexxError_AttachmentTooLarge._() : super._();

  BigInt get limit;

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  _$$NexxError_AttachmentTooLargeImplCopyWith<
    _$NexxError_AttachmentTooLargeImpl
  >
  get copyWith => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class _$$NexxError_FolderCycleImplCopyWith<$Res> {
  factory _$$NexxError_FolderCycleImplCopyWith(
    _$NexxError_FolderCycleImpl value,
    $Res Function(_$NexxError_FolderCycleImpl) then,
  ) = __$$NexxError_FolderCycleImplCopyWithImpl<$Res>;
}

/// @nodoc
class __$$NexxError_FolderCycleImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_FolderCycleImpl>
    implements _$$NexxError_FolderCycleImplCopyWith<$Res> {
  __$$NexxError_FolderCycleImplCopyWithImpl(
    _$NexxError_FolderCycleImpl _value,
    $Res Function(_$NexxError_FolderCycleImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc

class _$NexxError_FolderCycleImpl extends NexxError_FolderCycle {
  const _$NexxError_FolderCycleImpl() : super._();

  @override
  String toString() {
    return 'NexxError.folderCycle()';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_FolderCycleImpl);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return folderCycle();
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return folderCycle?.call();
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (folderCycle != null) {
      return folderCycle();
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return folderCycle(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return folderCycle?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (folderCycle != null) {
      return folderCycle(this);
    }
    return orElse();
  }
}

abstract class NexxError_FolderCycle extends NexxError {
  const factory NexxError_FolderCycle() = _$NexxError_FolderCycleImpl;
  const NexxError_FolderCycle._() : super._();
}

/// @nodoc
abstract class _$$NexxError_StorageErrorImplCopyWith<$Res> {
  factory _$$NexxError_StorageErrorImplCopyWith(
    _$NexxError_StorageErrorImpl value,
    $Res Function(_$NexxError_StorageErrorImpl) then,
  ) = __$$NexxError_StorageErrorImplCopyWithImpl<$Res>;
  @useResult
  $Res call({String field0});
}

/// @nodoc
class __$$NexxError_StorageErrorImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_StorageErrorImpl>
    implements _$$NexxError_StorageErrorImplCopyWith<$Res> {
  __$$NexxError_StorageErrorImplCopyWithImpl(
    _$NexxError_StorageErrorImpl _value,
    $Res Function(_$NexxError_StorageErrorImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({Object? field0 = null}) {
    return _then(
      _$NexxError_StorageErrorImpl(
        null == field0
            ? _value.field0
            : field0 // ignore: cast_nullable_to_non_nullable
                  as String,
      ),
    );
  }
}

/// @nodoc

class _$NexxError_StorageErrorImpl extends NexxError_StorageError {
  const _$NexxError_StorageErrorImpl(this.field0) : super._();

  @override
  final String field0;

  @override
  String toString() {
    return 'NexxError.storageError(field0: $field0)';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_StorageErrorImpl &&
            (identical(other.field0, field0) || other.field0 == field0));
  }

  @override
  int get hashCode => Object.hash(runtimeType, field0);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  @pragma('vm:prefer-inline')
  _$$NexxError_StorageErrorImplCopyWith<_$NexxError_StorageErrorImpl>
  get copyWith =>
      __$$NexxError_StorageErrorImplCopyWithImpl<_$NexxError_StorageErrorImpl>(
        this,
        _$identity,
      );

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return storageError(field0);
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return storageError?.call(field0);
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (storageError != null) {
      return storageError(field0);
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return storageError(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return storageError?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (storageError != null) {
      return storageError(this);
    }
    return orElse();
  }
}

abstract class NexxError_StorageError extends NexxError {
  const factory NexxError_StorageError(String field0) =
      _$NexxError_StorageErrorImpl;
  const NexxError_StorageError._() : super._();

  String get field0;

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  _$$NexxError_StorageErrorImplCopyWith<_$NexxError_StorageErrorImpl>
  get copyWith => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class _$$NexxError_CryptoErrorImplCopyWith<$Res> {
  factory _$$NexxError_CryptoErrorImplCopyWith(
    _$NexxError_CryptoErrorImpl value,
    $Res Function(_$NexxError_CryptoErrorImpl) then,
  ) = __$$NexxError_CryptoErrorImplCopyWithImpl<$Res>;
  @useResult
  $Res call({String field0});
}

/// @nodoc
class __$$NexxError_CryptoErrorImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_CryptoErrorImpl>
    implements _$$NexxError_CryptoErrorImplCopyWith<$Res> {
  __$$NexxError_CryptoErrorImplCopyWithImpl(
    _$NexxError_CryptoErrorImpl _value,
    $Res Function(_$NexxError_CryptoErrorImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({Object? field0 = null}) {
    return _then(
      _$NexxError_CryptoErrorImpl(
        null == field0
            ? _value.field0
            : field0 // ignore: cast_nullable_to_non_nullable
                  as String,
      ),
    );
  }
}

/// @nodoc

class _$NexxError_CryptoErrorImpl extends NexxError_CryptoError {
  const _$NexxError_CryptoErrorImpl(this.field0) : super._();

  @override
  final String field0;

  @override
  String toString() {
    return 'NexxError.cryptoError(field0: $field0)';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_CryptoErrorImpl &&
            (identical(other.field0, field0) || other.field0 == field0));
  }

  @override
  int get hashCode => Object.hash(runtimeType, field0);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  @pragma('vm:prefer-inline')
  _$$NexxError_CryptoErrorImplCopyWith<_$NexxError_CryptoErrorImpl>
  get copyWith =>
      __$$NexxError_CryptoErrorImplCopyWithImpl<_$NexxError_CryptoErrorImpl>(
        this,
        _$identity,
      );

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return cryptoError(field0);
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return cryptoError?.call(field0);
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (cryptoError != null) {
      return cryptoError(field0);
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return cryptoError(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return cryptoError?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (cryptoError != null) {
      return cryptoError(this);
    }
    return orElse();
  }
}

abstract class NexxError_CryptoError extends NexxError {
  const factory NexxError_CryptoError(String field0) =
      _$NexxError_CryptoErrorImpl;
  const NexxError_CryptoError._() : super._();

  String get field0;

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  _$$NexxError_CryptoErrorImplCopyWith<_$NexxError_CryptoErrorImpl>
  get copyWith => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class _$$NexxError_UnsupportedFormatVersionImplCopyWith<$Res> {
  factory _$$NexxError_UnsupportedFormatVersionImplCopyWith(
    _$NexxError_UnsupportedFormatVersionImpl value,
    $Res Function(_$NexxError_UnsupportedFormatVersionImpl) then,
  ) = __$$NexxError_UnsupportedFormatVersionImplCopyWithImpl<$Res>;
  @useResult
  $Res call({int found, int supported});
}

/// @nodoc
class __$$NexxError_UnsupportedFormatVersionImplCopyWithImpl<$Res>
    extends
        _$NexxErrorCopyWithImpl<$Res, _$NexxError_UnsupportedFormatVersionImpl>
    implements _$$NexxError_UnsupportedFormatVersionImplCopyWith<$Res> {
  __$$NexxError_UnsupportedFormatVersionImplCopyWithImpl(
    _$NexxError_UnsupportedFormatVersionImpl _value,
    $Res Function(_$NexxError_UnsupportedFormatVersionImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({Object? found = null, Object? supported = null}) {
    return _then(
      _$NexxError_UnsupportedFormatVersionImpl(
        found: null == found
            ? _value.found
            : found // ignore: cast_nullable_to_non_nullable
                  as int,
        supported: null == supported
            ? _value.supported
            : supported // ignore: cast_nullable_to_non_nullable
                  as int,
      ),
    );
  }
}

/// @nodoc

class _$NexxError_UnsupportedFormatVersionImpl
    extends NexxError_UnsupportedFormatVersion {
  const _$NexxError_UnsupportedFormatVersionImpl({
    required this.found,
    required this.supported,
  }) : super._();

  @override
  final int found;
  @override
  final int supported;

  @override
  String toString() {
    return 'NexxError.unsupportedFormatVersion(found: $found, supported: $supported)';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_UnsupportedFormatVersionImpl &&
            (identical(other.found, found) || other.found == found) &&
            (identical(other.supported, supported) ||
                other.supported == supported));
  }

  @override
  int get hashCode => Object.hash(runtimeType, found, supported);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  @pragma('vm:prefer-inline')
  _$$NexxError_UnsupportedFormatVersionImplCopyWith<
    _$NexxError_UnsupportedFormatVersionImpl
  >
  get copyWith =>
      __$$NexxError_UnsupportedFormatVersionImplCopyWithImpl<
        _$NexxError_UnsupportedFormatVersionImpl
      >(this, _$identity);

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return unsupportedFormatVersion(found, supported);
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return unsupportedFormatVersion?.call(found, supported);
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (unsupportedFormatVersion != null) {
      return unsupportedFormatVersion(found, supported);
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return unsupportedFormatVersion(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return unsupportedFormatVersion?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (unsupportedFormatVersion != null) {
      return unsupportedFormatVersion(this);
    }
    return orElse();
  }
}

abstract class NexxError_UnsupportedFormatVersion extends NexxError {
  const factory NexxError_UnsupportedFormatVersion({
    required int found,
    required int supported,
  }) = _$NexxError_UnsupportedFormatVersionImpl;
  const NexxError_UnsupportedFormatVersion._() : super._();

  int get found;
  int get supported;

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  _$$NexxError_UnsupportedFormatVersionImplCopyWith<
    _$NexxError_UnsupportedFormatVersionImpl
  >
  get copyWith => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class _$$NexxError_UnsupportedCryptoProfileImplCopyWith<$Res> {
  factory _$$NexxError_UnsupportedCryptoProfileImplCopyWith(
    _$NexxError_UnsupportedCryptoProfileImpl value,
    $Res Function(_$NexxError_UnsupportedCryptoProfileImpl) then,
  ) = __$$NexxError_UnsupportedCryptoProfileImplCopyWithImpl<$Res>;
  @useResult
  $Res call({int found});
}

/// @nodoc
class __$$NexxError_UnsupportedCryptoProfileImplCopyWithImpl<$Res>
    extends
        _$NexxErrorCopyWithImpl<$Res, _$NexxError_UnsupportedCryptoProfileImpl>
    implements _$$NexxError_UnsupportedCryptoProfileImplCopyWith<$Res> {
  __$$NexxError_UnsupportedCryptoProfileImplCopyWithImpl(
    _$NexxError_UnsupportedCryptoProfileImpl _value,
    $Res Function(_$NexxError_UnsupportedCryptoProfileImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({Object? found = null}) {
    return _then(
      _$NexxError_UnsupportedCryptoProfileImpl(
        found: null == found
            ? _value.found
            : found // ignore: cast_nullable_to_non_nullable
                  as int,
      ),
    );
  }
}

/// @nodoc

class _$NexxError_UnsupportedCryptoProfileImpl
    extends NexxError_UnsupportedCryptoProfile {
  const _$NexxError_UnsupportedCryptoProfileImpl({required this.found})
    : super._();

  @override
  final int found;

  @override
  String toString() {
    return 'NexxError.unsupportedCryptoProfile(found: $found)';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_UnsupportedCryptoProfileImpl &&
            (identical(other.found, found) || other.found == found));
  }

  @override
  int get hashCode => Object.hash(runtimeType, found);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  @pragma('vm:prefer-inline')
  _$$NexxError_UnsupportedCryptoProfileImplCopyWith<
    _$NexxError_UnsupportedCryptoProfileImpl
  >
  get copyWith =>
      __$$NexxError_UnsupportedCryptoProfileImplCopyWithImpl<
        _$NexxError_UnsupportedCryptoProfileImpl
      >(this, _$identity);

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return unsupportedCryptoProfile(found);
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return unsupportedCryptoProfile?.call(found);
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (unsupportedCryptoProfile != null) {
      return unsupportedCryptoProfile(found);
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return unsupportedCryptoProfile(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return unsupportedCryptoProfile?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (unsupportedCryptoProfile != null) {
      return unsupportedCryptoProfile(this);
    }
    return orElse();
  }
}

abstract class NexxError_UnsupportedCryptoProfile extends NexxError {
  const factory NexxError_UnsupportedCryptoProfile({required int found}) =
      _$NexxError_UnsupportedCryptoProfileImpl;
  const NexxError_UnsupportedCryptoProfile._() : super._();

  int get found;

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  _$$NexxError_UnsupportedCryptoProfileImplCopyWith<
    _$NexxError_UnsupportedCryptoProfileImpl
  >
  get copyWith => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class _$$NexxError_UnlockThrottledImplCopyWith<$Res> {
  factory _$$NexxError_UnlockThrottledImplCopyWith(
    _$NexxError_UnlockThrottledImpl value,
    $Res Function(_$NexxError_UnlockThrottledImpl) then,
  ) = __$$NexxError_UnlockThrottledImplCopyWithImpl<$Res>;
  @useResult
  $Res call({BigInt retryAfterSecs});
}

/// @nodoc
class __$$NexxError_UnlockThrottledImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_UnlockThrottledImpl>
    implements _$$NexxError_UnlockThrottledImplCopyWith<$Res> {
  __$$NexxError_UnlockThrottledImplCopyWithImpl(
    _$NexxError_UnlockThrottledImpl _value,
    $Res Function(_$NexxError_UnlockThrottledImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({Object? retryAfterSecs = null}) {
    return _then(
      _$NexxError_UnlockThrottledImpl(
        retryAfterSecs: null == retryAfterSecs
            ? _value.retryAfterSecs
            : retryAfterSecs // ignore: cast_nullable_to_non_nullable
                  as BigInt,
      ),
    );
  }
}

/// @nodoc

class _$NexxError_UnlockThrottledImpl extends NexxError_UnlockThrottled {
  const _$NexxError_UnlockThrottledImpl({required this.retryAfterSecs})
    : super._();

  @override
  final BigInt retryAfterSecs;

  @override
  String toString() {
    return 'NexxError.unlockThrottled(retryAfterSecs: $retryAfterSecs)';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_UnlockThrottledImpl &&
            (identical(other.retryAfterSecs, retryAfterSecs) ||
                other.retryAfterSecs == retryAfterSecs));
  }

  @override
  int get hashCode => Object.hash(runtimeType, retryAfterSecs);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  @pragma('vm:prefer-inline')
  _$$NexxError_UnlockThrottledImplCopyWith<_$NexxError_UnlockThrottledImpl>
  get copyWith =>
      __$$NexxError_UnlockThrottledImplCopyWithImpl<
        _$NexxError_UnlockThrottledImpl
      >(this, _$identity);

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return unlockThrottled(retryAfterSecs);
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return unlockThrottled?.call(retryAfterSecs);
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (unlockThrottled != null) {
      return unlockThrottled(retryAfterSecs);
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return unlockThrottled(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return unlockThrottled?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (unlockThrottled != null) {
      return unlockThrottled(this);
    }
    return orElse();
  }
}

abstract class NexxError_UnlockThrottled extends NexxError {
  const factory NexxError_UnlockThrottled({required BigInt retryAfterSecs}) =
      _$NexxError_UnlockThrottledImpl;
  const NexxError_UnlockThrottled._() : super._();

  BigInt get retryAfterSecs;

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  _$$NexxError_UnlockThrottledImplCopyWith<_$NexxError_UnlockThrottledImpl>
  get copyWith => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class _$$NexxError_DeviceKeyMissingImplCopyWith<$Res> {
  factory _$$NexxError_DeviceKeyMissingImplCopyWith(
    _$NexxError_DeviceKeyMissingImpl value,
    $Res Function(_$NexxError_DeviceKeyMissingImpl) then,
  ) = __$$NexxError_DeviceKeyMissingImplCopyWithImpl<$Res>;
}

/// @nodoc
class __$$NexxError_DeviceKeyMissingImplCopyWithImpl<$Res>
    extends _$NexxErrorCopyWithImpl<$Res, _$NexxError_DeviceKeyMissingImpl>
    implements _$$NexxError_DeviceKeyMissingImplCopyWith<$Res> {
  __$$NexxError_DeviceKeyMissingImplCopyWithImpl(
    _$NexxError_DeviceKeyMissingImpl _value,
    $Res Function(_$NexxError_DeviceKeyMissingImpl) _then,
  ) : super(_value, _then);

  /// Create a copy of NexxError
  /// with the given fields replaced by the non-null parameter values.
}

/// @nodoc

class _$NexxError_DeviceKeyMissingImpl extends NexxError_DeviceKeyMissing {
  const _$NexxError_DeviceKeyMissingImpl() : super._();

  @override
  String toString() {
    return 'NexxError.deviceKeyMissing()';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$NexxError_DeviceKeyMissingImpl);
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  @optionalTypeArgs
  TResult when<TResult extends Object?>({
    required TResult Function() vaultNotFound,
    required TResult Function() vaultAlreadyExists,
    required TResult Function() invalidMasterPassword,
    required TResult Function() vaultLocked,
    required TResult Function(IntegrityFailureKind kind) vaultIntegrityError,
    required TResult Function() recordNotFound,
    required TResult Function() folderNotFound,
    required TResult Function() attachmentNotFound,
    required TResult Function(String field0) invalidRecord,
    required TResult Function(BigInt limit) attachmentTooLarge,
    required TResult Function() folderCycle,
    required TResult Function(String field0) storageError,
    required TResult Function(String field0) cryptoError,
    required TResult Function(int found, int supported)
    unsupportedFormatVersion,
    required TResult Function(int found) unsupportedCryptoProfile,
    required TResult Function(BigInt retryAfterSecs) unlockThrottled,
    required TResult Function() deviceKeyMissing,
  }) {
    return deviceKeyMissing();
  }

  @override
  @optionalTypeArgs
  TResult? whenOrNull<TResult extends Object?>({
    TResult? Function()? vaultNotFound,
    TResult? Function()? vaultAlreadyExists,
    TResult? Function()? invalidMasterPassword,
    TResult? Function()? vaultLocked,
    TResult? Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult? Function()? recordNotFound,
    TResult? Function()? folderNotFound,
    TResult? Function()? attachmentNotFound,
    TResult? Function(String field0)? invalidRecord,
    TResult? Function(BigInt limit)? attachmentTooLarge,
    TResult? Function()? folderCycle,
    TResult? Function(String field0)? storageError,
    TResult? Function(String field0)? cryptoError,
    TResult? Function(int found, int supported)? unsupportedFormatVersion,
    TResult? Function(int found)? unsupportedCryptoProfile,
    TResult? Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult? Function()? deviceKeyMissing,
  }) {
    return deviceKeyMissing?.call();
  }

  @override
  @optionalTypeArgs
  TResult maybeWhen<TResult extends Object?>({
    TResult Function()? vaultNotFound,
    TResult Function()? vaultAlreadyExists,
    TResult Function()? invalidMasterPassword,
    TResult Function()? vaultLocked,
    TResult Function(IntegrityFailureKind kind)? vaultIntegrityError,
    TResult Function()? recordNotFound,
    TResult Function()? folderNotFound,
    TResult Function()? attachmentNotFound,
    TResult Function(String field0)? invalidRecord,
    TResult Function(BigInt limit)? attachmentTooLarge,
    TResult Function()? folderCycle,
    TResult Function(String field0)? storageError,
    TResult Function(String field0)? cryptoError,
    TResult Function(int found, int supported)? unsupportedFormatVersion,
    TResult Function(int found)? unsupportedCryptoProfile,
    TResult Function(BigInt retryAfterSecs)? unlockThrottled,
    TResult Function()? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (deviceKeyMissing != null) {
      return deviceKeyMissing();
    }
    return orElse();
  }

  @override
  @optionalTypeArgs
  TResult map<TResult extends Object?>({
    required TResult Function(NexxError_VaultNotFound value) vaultNotFound,
    required TResult Function(NexxError_VaultAlreadyExists value)
    vaultAlreadyExists,
    required TResult Function(NexxError_InvalidMasterPassword value)
    invalidMasterPassword,
    required TResult Function(NexxError_VaultLocked value) vaultLocked,
    required TResult Function(NexxError_VaultIntegrityError value)
    vaultIntegrityError,
    required TResult Function(NexxError_RecordNotFound value) recordNotFound,
    required TResult Function(NexxError_FolderNotFound value) folderNotFound,
    required TResult Function(NexxError_AttachmentNotFound value)
    attachmentNotFound,
    required TResult Function(NexxError_InvalidRecord value) invalidRecord,
    required TResult Function(NexxError_AttachmentTooLarge value)
    attachmentTooLarge,
    required TResult Function(NexxError_FolderCycle value) folderCycle,
    required TResult Function(NexxError_StorageError value) storageError,
    required TResult Function(NexxError_CryptoError value) cryptoError,
    required TResult Function(NexxError_UnsupportedFormatVersion value)
    unsupportedFormatVersion,
    required TResult Function(NexxError_UnsupportedCryptoProfile value)
    unsupportedCryptoProfile,
    required TResult Function(NexxError_UnlockThrottled value) unlockThrottled,
    required TResult Function(NexxError_DeviceKeyMissing value)
    deviceKeyMissing,
  }) {
    return deviceKeyMissing(this);
  }

  @override
  @optionalTypeArgs
  TResult? mapOrNull<TResult extends Object?>({
    TResult? Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult? Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult? Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult? Function(NexxError_VaultLocked value)? vaultLocked,
    TResult? Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult? Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult? Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult? Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult? Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult? Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult? Function(NexxError_FolderCycle value)? folderCycle,
    TResult? Function(NexxError_StorageError value)? storageError,
    TResult? Function(NexxError_CryptoError value)? cryptoError,
    TResult? Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult? Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult? Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult? Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
  }) {
    return deviceKeyMissing?.call(this);
  }

  @override
  @optionalTypeArgs
  TResult maybeMap<TResult extends Object?>({
    TResult Function(NexxError_VaultNotFound value)? vaultNotFound,
    TResult Function(NexxError_VaultAlreadyExists value)? vaultAlreadyExists,
    TResult Function(NexxError_InvalidMasterPassword value)?
    invalidMasterPassword,
    TResult Function(NexxError_VaultLocked value)? vaultLocked,
    TResult Function(NexxError_VaultIntegrityError value)? vaultIntegrityError,
    TResult Function(NexxError_RecordNotFound value)? recordNotFound,
    TResult Function(NexxError_FolderNotFound value)? folderNotFound,
    TResult Function(NexxError_AttachmentNotFound value)? attachmentNotFound,
    TResult Function(NexxError_InvalidRecord value)? invalidRecord,
    TResult Function(NexxError_AttachmentTooLarge value)? attachmentTooLarge,
    TResult Function(NexxError_FolderCycle value)? folderCycle,
    TResult Function(NexxError_StorageError value)? storageError,
    TResult Function(NexxError_CryptoError value)? cryptoError,
    TResult Function(NexxError_UnsupportedFormatVersion value)?
    unsupportedFormatVersion,
    TResult Function(NexxError_UnsupportedCryptoProfile value)?
    unsupportedCryptoProfile,
    TResult Function(NexxError_UnlockThrottled value)? unlockThrottled,
    TResult Function(NexxError_DeviceKeyMissing value)? deviceKeyMissing,
    required TResult orElse(),
  }) {
    if (deviceKeyMissing != null) {
      return deviceKeyMissing(this);
    }
    return orElse();
  }
}

abstract class NexxError_DeviceKeyMissing extends NexxError {
  const factory NexxError_DeviceKeyMissing() = _$NexxError_DeviceKeyMissingImpl;
  const NexxError_DeviceKeyMissing._() : super._();
}
