import 'package:flutter/services.dart';

/// Errors surfaced from the Android biometric channel.
///
/// Codes map from `BiometricPrompt.AuthenticationResult` / `SecurityException`
/// scenarios surfaced by the Kotlin side:
///   - `not_available`    device lacks biometrics (or they are disabled)
///   - `cancelled`        user dismissed the prompt (or tapped "Use password")
///   - `lockout`          too many attempts; device locked the authenticator
///   - `invalidated`      keystore key became permanently invalid (new biometric
///                        enrollment, app-data cleared, security upgrade)
///   - `denied`           hardware error / unable to process
abstract class BiometricException implements Exception {
  const BiometricException(this.message);
  final String message;
  @override
  String toString() => '$runtimeType: $message';
}

class BiometricNotAvailableException extends BiometricException {
  const BiometricNotAvailableException(super.message);
}

class BiometricCancelledException extends BiometricException {
  const BiometricCancelledException(super.message);
}

class BiometricLockoutException extends BiometricException {
  const BiometricLockoutException(super.message);
}

class BiometricInvalidatedException extends BiometricException {
  const BiometricInvalidatedException(super.message);
}

class BiometricDeniedException extends BiometricException {
  const BiometricDeniedException(super.message);
}

/// The non-secret result of sealing the biometric secret S in the Keystore.
///
/// `iv` and `wrappedSecret` are the AES-GCM cipher components that, together
/// with the (non-exportable) Keystore key, reproduce S. S itself never touches
/// Dart in this object.
class BiometricSeal {
  const BiometricSeal({
    required this.keyAlias,
    required this.iv,
    required this.wrappedSecret,
    required this.backing,
    required this.enrolledAt,
  });

  final String keyAlias;
  final Uint8List iv;
  final Uint8List wrappedSecret;

  /// Where the key lives: on Android `strongbox`, `hardware`, `software` or
  /// `device_credential`; on macOS `keychain` (Release) or `software` (Debug).
  final String backing;
  final int enrolledAt;
}

/// Platform biometric unlock surface.
///
/// The production implementation talks to the Android channel
/// `com.nexxserve.nexxpass/biometric`; tests substitute a fake.
abstract class BiometricUnlockService {
  /// Whether a biometric prompt can show (strong biometric hardware and/or a
  /// device credential exist and are enrolled).
  Future<bool> isAvailable();

  /// Whether a Keystore key for NexxPass exists (previous enrolment).
  Future<bool> isEnrolled();

  /// macOS: whether a paired Apple Watch can approve right now. False on
  /// every other platform.
  Future<bool> isWatchAvailable();

  /// Authenticate, then seal `secret` with a fresh Keystore AES-GCM key.
  ///
  /// `secret` is the 32-byte biometric secret S returned by the Rust core.
  /// [allowWatch] (macOS only) lets a paired Apple Watch open the key too,
  /// for a Mac with its lid closed; it is fixed into the key's access
  /// control, so changing it means enrolling again.
  /// Returns the non-secret [BiometricSeal]. Throws [BiometricException] on
  /// hardware/policy failures and `cancelled` when the user dismisses.
  Future<BiometricSeal> enroll({
    required Uint8List secret,
    required bool allowDeviceCredential,
    bool allowWatch = false,
  });

  /// Authenticate, then unwrap the sealed S from the Keystore.
  ///
  /// Returns the raw 32-byte secret. The caller MUST zero/overwrite the
  /// returned bytes after handing them to the Rust core.
  Future<Uint8List> unlock({
    required Uint8List iv,
    required Uint8List wrappedSecret,
  });

  /// Bare user verification: show a biometric prompt with no crypto object
  /// and report whether the user passed.
  ///
  /// Used by the passkey ceremony for WebAuthn `userVerification`. Unlike
  /// [unlock] this touches no key material — it only proves a human is
  /// present. Returns false when no biometric hardware is available or the
  /// user cancels; throws only for hardware/policy failures the caller
  /// should surface.
  Future<bool> verify();

  /// Delete the Keystore key. Safe to call when none exists.
  Future<void> destroy();
}

/// Channel-backed implementation for Android.
class ChannelBiometricUnlockService implements BiometricUnlockService {
  const ChannelBiometricUnlockService();

  static const MethodChannel _channel = MethodChannel(
    'com.nexxserve.nexxpass/biometric',
  );

  @override
  Future<bool> isAvailable() async =>
      await _invoke<bool>('isAvailable') ?? false;

  @override
  Future<bool> isEnrolled() async => await _invoke<bool>('isEnrolled') ?? false;

  @override
  Future<bool> isWatchAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('isWatchAvailable') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<BiometricSeal> enroll({
    required Uint8List secret,
    required bool allowDeviceCredential,
    bool allowWatch = false,
  }) async {
    final result = await _invoke<Map<dynamic, dynamic>>('enroll', {
      'secret': secret,
      'allowDeviceCredential': allowDeviceCredential,
      if (allowWatch) 'allowWatch': true,
    });
    if (result == null) {
      throw const BiometricDeniedException('Empty enrolment response');
    }
    final iv = result['iv'];
    final wrappedSecret = result['wrappedSecret'];
    return BiometricSeal(
      keyAlias: result['keyAlias'] as String,
      iv: iv is Uint8List ? iv : Uint8List.fromList((iv as List).cast<int>()),
      wrappedSecret: wrappedSecret is Uint8List
          ? wrappedSecret
          : Uint8List.fromList((wrappedSecret as List).cast<int>()),
      backing: result['backing'] as String,
      enrolledAt: result['enrolledAt'] as int,
    );
  }

  @override
  Future<Uint8List> unlock({
    required Uint8List iv,
    required Uint8List wrappedSecret,
  }) async {
    final secret = await _invoke<dynamic>('unlock', {
      'iv': iv,
      'wrappedSecret': wrappedSecret,
    });
    if (secret == null) {
      throw const BiometricDeniedException('Empty unlock response');
    }
    if (secret is Uint8List) {
      return Uint8List.fromList(secret);
    }
    return Uint8List.fromList((secret as List).cast<int>());
  }

  @override
  Future<bool> verify() async {
    try {
      return await _channel.invokeMethod<bool>('verify') ?? false;
    } on PlatformException catch (e) {
      // A user dismissal is a normal outcome for a verification prompt, not
      // an error the ceremony should abort on.
      if (e.code == 'cancelled') return false;
      throw _mapCode(e.code, e.message);
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> destroy() async {
    await _channel.invokeMethod<void>('destroy');
  }

  Future<T?> _invoke<T>(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (e) {
      throw _mapCode(e.code, e.message);
    } on MissingPluginException {
      // No host implementation (e.g. widget tests, unsupported embedder).
      // Treated as "nothing is available / nothing is enrolled".
      throw const BiometricNotAvailableException(
        'Biometric support is unavailable on this platform.',
      );
    }
  }

  BiometricException _mapCode(String code, String? message) {
    final msg = message ?? 'Biometric operation failed ($code)';
    switch (code) {
      case 'not_available':
        return BiometricNotAvailableException(msg);
      case 'cancelled':
        return BiometricCancelledException(msg);
      case 'lockout':
        return BiometricLockoutException(msg);
      case 'invalidated':
        return BiometricInvalidatedException(msg);
      default:
        return BiometricDeniedException(msg);
    }
  }
}
