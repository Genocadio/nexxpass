import 'dart:typed_data';

import 'package:nexxpass/features/biometric/biometric_unlock_service.dart';

/// A fake biometric prompt surface for widget tests.
///
/// Simulates availability/enrolment, sealing, and unsealing without the
/// Android channel. The sealed "secret" is stored in memory so the unlock
/// path can be exercised end-to-end (Dart side only).
class FakeBiometricUnlockService implements BiometricUnlockService {
  FakeBiometricUnlockService({this.available = true, this.enrolled = false});

  bool available;
  bool enrolled;

  Uint8List? _sealedSecret;

  int enrollCalls = 0;
  int unlockCalls = 0;
  int destroyCalls = 0;

  /// When true, [unlock] throws [BiometricInvalidatedException] (simulating a
  /// dead Keystore key) and drops the enrolment.
  bool failUnlockWithInvalidated = false;

  /// When true, [enroll] throws [BiometricCancelledException].
  bool failEnrollWithCancelled = false;

  /// When true, [verify] returns false (user dismissed the prompt).
  bool failVerify = false;

  /// Number of [verify] calls, for assertions.
  int verifyCalls = 0;

  bool get hasSealedSecret => _sealedSecret != null;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<bool> isEnrolled() async => enrolled;

  /// What [isWatchAvailable] answers.
  bool watchAvailable = false;

  /// The `allowWatch` of the last [enroll].
  bool? lastAllowWatch;

  @override
  Future<bool> isWatchAvailable() async => watchAvailable;

  @override
  Future<BiometricSeal> enroll({
    required Uint8List secret,
    required bool allowDeviceCredential,
    bool allowWatch = false,
  }) async {
    enrollCalls++;
    lastAllowWatch = allowWatch;
    if (failEnrollWithCancelled) {
      throw const BiometricCancelledException('Prompt cancelled');
    }
    _sealedSecret = Uint8List.fromList(secret);
    enrolled = true;
    return BiometricSeal(
      keyAlias: 'fake-biometric-key',
      iv: Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
      wrappedSecret: Uint8List.fromList(secret),
      backing: 'software',
      enrolledAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
  }

  @override
  Future<Uint8List> unlock({
    required Uint8List iv,
    required Uint8List wrappedSecret,
  }) async {
    unlockCalls++;
    if (failUnlockWithInvalidated) {
      enrolled = false;
      _sealedSecret = null;
      throw const BiometricInvalidatedException(
        'Key was invalidated; re-enrol to continue.',
      );
    }
    final sealed = _sealedSecret;
    if (sealed == null) {
      throw const BiometricDeniedException('No enrolment to unlock');
    }
    return Uint8List.fromList(sealed);
  }

  @override
  Future<bool> verify() async {
    verifyCalls++;
    return available && !failVerify;
  }

  @override
  Future<void> destroy() async {
    destroyCalls++;
    enrolled = false;
    _sealedSecret = null;
  }
}
