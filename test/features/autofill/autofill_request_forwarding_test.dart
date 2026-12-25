import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_bridge.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/vault_service_fake.dart';

/// The bridge hands the service's request to Rust as sent: the matching
/// rules (form kind, https-on-http) live in vault/autofill_match.rs. This
/// pins the regression where an identity form reached Rust as "login" and
/// was offered nothing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeVaultService vault;

  Future<Map<Object?, Object?>> fill(Map<String, Object?> args) async {
    const codec = StandardMethodCodec();
    final reply = await TestDefaultBinaryMessengerBinding
        .instance
        .defaultBinaryMessenger
        .handlePlatformMessage(
          kAutofillBridgeChannel.name,
          codec.encodeMethodCall(MethodCall('fillForPackage', args)),
          (_) {},
        );
    return codec.decodeEnvelope(reply!) as Map<Object?, Object?>;
  }

  setUp(() async {
    vault = FakeVaultService(hasVault: true);
    VaultService.instance = vault;
    await vault.unlockVault(Uint8List.fromList(utf8.encode('testpassword123')));
    registerAutofillBridgeHandler();
  });

  test('an identity form is sent to Rust as an identity form', () async {
    await vault.addRecord(
      const rust.NewRecord(
        title: 'Home',
        username: '',
        password: '',
        tags: [],
        uris: [],
        recordType: rust.RecordType.identity,
        identity: rust.IdentityData(
          prefix: '',
          givenName: 'Ada',
          middleName: '',
          familyName: 'Lovelace',
          fullName: 'Ada Lovelace',
          email: 'ada@example.com',
          phone: '',
          company: '',
          fullAddress: '',
          streetAddress: '',
          extendedAddress: '',
          locality: '',
          region: '',
          postalCode: '',
          country: '',
          ssn: '',
          passportNumber: '',
          licenseNumber: '',
          emails: ['ada@example.com'],
          phones: [],
        ),
      ),
    );
    final out = await fill({
      'domain': 'shop.example',
      'package': 'com.brave.browser',
      'formKind': 'identity',
    });
    // What Rust then offers is pinned by docs/vectors/autofill-match.json
    // ("an identity form sees identities only").
    expect(vault.lastFillRequest?.formKind, 'identity');
    expect(out['unlocked'], isTrue);
  });

  test('the page scheme reaches Rust unchanged', () async {
    await fill({
      'domain': 'bank.example',
      'package': 'com.brave.browser',
      'formKind': 'login',
      'scheme': 'http',
    });
    expect(vault.lastFillRequest?.scheme, 'http');
    expect(vault.lastFillRequest?.domain, 'bank.example');
  });
}
