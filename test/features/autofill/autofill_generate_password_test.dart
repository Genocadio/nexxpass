import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/features/autofill/autofill_bridge.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVaultService fakeVault;

  Future<Object?> sendGenerate(Object? args) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final response = await messenger.handlePlatformMessage(
      kAutofillBridgeChannel.name,
      kAutofillBridgeChannel.codec.encodeMethodCall(
        MethodCall('generatePassword', args),
      ),
      (ByteData? data) {},
    );
    return kAutofillBridgeChannel.codec.decodeEnvelope(response!);
  }

  setUp(() {
    fakeVault = FakeVaultService(hasVault: true);
    VaultService.instance = fakeVault;
    registerAutofillBridgeHandler();
  });

  group('Autofill generate password bridge', () {
    test('passes the requested length through to the generator', () async {
      final decoded = await sendGenerate({'length': 32});
      expect(decoded, 'Generated-pw-32');
    });

    test('defaults to 20 when no length is given', () async {
      expect(await sendGenerate(null), 'Generated-pw-20');
      expect(await sendGenerate(<String, Object?>{}), 'Generated-pw-20');
    });

    test('clamps lengths outside the supported range', () async {
      expect(await sendGenerate({'length': 4}), 'Generated-pw-8');
      expect(await sendGenerate({'length': 500}), 'Generated-pw-128');
    });

    test('answers even when the vault is locked (pure computation)', () async {
      expect(fakeVault.isUnlocked(), isFalse);
      final decoded = await sendGenerate({'length': 20});
      expect(decoded, 'Generated-pw-20');
    });
  });
}
