import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/biometric/biometric_unlock_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.nexxserve.nexxpass/biometric');
  const service = ChannelBiometricUnlockService();

  group('macOS Biometric MethodChannel contract', () {
    final log = <MethodCall>[];
    bool isAvailableValue = true;
    bool isEnrolledValue = false;
    Uint8List? mockStoredKey;

    setUp(() {
      log.clear();
      isAvailableValue = true;
      isEnrolledValue = false;
      mockStoredKey = null;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            log.add(call);
            switch (call.method) {
              case 'isAvailable':
                return isAvailableValue;
              case 'isEnrolled':
                return isEnrolledValue;
              case 'enroll':
                final secret = call.arguments['secret'] as Uint8List;
                final _ = call.arguments['allowDeviceCredential'] as bool;
                mockStoredKey = Uint8List.fromList([1, 2, 3, 4]);
                isEnrolledValue = true;
                return {
                  'keyAlias': 'macos_touch_id_key',
                  'iv': Uint8List.fromList(List.generate(12, (i) => i)),
                  'wrappedSecret': Uint8List.fromList(
                    secret.map((b) => b ^ 0xAA).toList(),
                  ),
                  'backing': 'secure_enclave',
                  'enrolledAt': 1700000000000,
                };
              case 'unlock':
                if (!isEnrolledValue || mockStoredKey == null) {
                  throw PlatformException(
                    code: 'invalidated',
                    message: 'No biometric key stored',
                  );
                }
                final wrapped = call.arguments['wrappedSecret'] as Uint8List;
                // Unwrap by XOR 0xAA
                return Uint8List.fromList(
                  wrapped.map((b) => b ^ 0xAA).toList(),
                );
              case 'verify':
                return true;
              case 'destroy':
                isEnrolledValue = false;
                mockStoredKey = null;
                return null;
              default:
                return null;
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('isAvailable checks hardware and Touch ID availability', () async {
      expect(await service.isAvailable(), isTrue);
      expect(log.last.method, 'isAvailable');

      isAvailableValue = false;
      expect(await service.isAvailable(), isFalse);
    });

    test('isEnrolled reports whether Touch ID key is present', () async {
      expect(await service.isEnrolled(), isFalse);
      expect(log.last.method, 'isEnrolled');

      isEnrolledValue = true;
      expect(await service.isEnrolled(), isTrue);
    });

    test('enroll seals 32-byte secret and returns BiometricSeal', () async {
      final secret = Uint8List.fromList(List.generate(32, (i) => 0x20 + i));
      final seal = await service.enroll(
        secret: secret,
        allowDeviceCredential: true,
      );

      expect(seal.keyAlias, 'macos_touch_id_key');
      expect(seal.backing, 'secure_enclave');
      expect(seal.iv.length, 12);
      expect(seal.wrappedSecret.length, 32);
      expect(seal.enrolledAt, 1700000000000);
      expect(await service.isEnrolled(), isTrue);
    });

    test('unlock retrieves and decrypts the secret after Touch ID', () async {
      final secret = Uint8List.fromList(List.generate(32, (i) => 0x42));
      final seal = await service.enroll(
        secret: secret,
        allowDeviceCredential: false,
      );

      final unlockedSecret = await service.unlock(
        iv: seal.iv,
        wrappedSecret: seal.wrappedSecret,
      );

      expect(unlockedSecret, equals(secret));
    });

    test('destroy deletes the biometric key from Keychain', () async {
      final secret = Uint8List.fromList(List.generate(32, (i) => 0x01));
      await service.enroll(secret: secret, allowDeviceCredential: false);
      expect(await service.isEnrolled(), isTrue);

      await service.destroy();
      expect(await service.isEnrolled(), isFalse);
    });

    test('verify validates user presence via Touch ID', () async {
      final verified = await service.verify();
      expect(verified, isTrue);
      expect(log.last.method, 'verify');
    });

    test('unlock maps cancellation and lockout error codes', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'unlock') {
              throw PlatformException(
                code: 'cancelled',
                message: 'User dismissed prompt',
              );
            }
            return null;
          });

      expect(
        () => service.unlock(iv: Uint8List(12), wrappedSecret: Uint8List(32)),
        throwsA(isA<BiometricCancelledException>()),
      );
    });
  });
}
