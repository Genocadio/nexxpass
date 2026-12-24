import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/autofill_platform_service_fake.dart';
import '../../helpers/totp_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

void main() {
  group('macOS AutoFill Security & On-Demand Resolution Tests (P0 A-D)', () {
    late FakeVaultService fakeVault;
    late FakeAutofillPlatformService fakeAutofill;

    setUp(() {
      fakeVault = FakeVaultService(hasVault: true);
      fakeAutofill = FakeAutofillPlatformService();
      VaultService.instance = fakeVault;
      AutofillPlatformService.instance = fakeAutofill;
    });

    tearDown(() {
      VaultService.instance = RustVaultService();
      AutofillPlatformService.instance = const ChannelAutofillPlatformService();
    });

    test(
      'syncMacAutofill never includes plaintext passwords in synced identities',
      () async {
        await fakeVault.unlockVault(
          Uint8List.fromList('testpassword123'.codeUnits),
        );

        final uuid1 = await fakeVault.addRecord(
          const rust.NewRecord(
            title: 'GitHub',
            username: 'alice@example.com',
            password: 'super-secret-password-1',
            url: 'https://www.github.com/login',
            tags: ['fav'],
            recordType: rust.RecordType.login,
            favorite: true,
            uris: <rust.RecordUri>[],
          ),
        );

        await fakeVault.addRecord(
          const rust.NewRecord(
            title: 'Untrusted Note Without Domain',
            username: 'bob',
            password: 'super-secret-password-2',
            url: null,
            tags: [],
            recordType: rust.RecordType.login,
            favorite: false,
            uris: <rust.RecordUri>[],
          ),
        );

        await fakeVault.syncMacAutofill();

        expect(fakeAutofill.syncedIdentities.length, 1);
        final identity = fakeAutofill.syncedIdentities.first;
        expect(identity['uuid'], uuid1);
        expect(identity['title'], 'GitHub');
        expect(identity['username'], 'alice@example.com');
        expect(identity['domain'], 'github.com');
        expect(identity['favorite'], isTrue);
        // Critical P0-A check: password key must NEVER be present in synced identities
        expect(identity.containsKey('password'), isFalse);
      },
    );

    test('onDemandPasswordHandler resolves single record password only while unlocked', () async {
      await fakeVault.unlockVault(
        Uint8List.fromList('testpassword123'.codeUnits),
      );

      final uuid = await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'GitHub',
          username: 'alice@example.com',
          password: 'on-demand-secret-999',
          url: 'https://github.com',
          tags: [],
          recordType: rust.RecordType.login,
          favorite: false,
          uris: <rust.RecordUri>[],
        ),
      );

      await fakeVault.syncMacAutofill();
      expect(fakeAutofill.onDemandPasswordHandler, isNotNull);

      // Unlocked: resolves single requested UUID on demand
      final resolved = await fakeAutofill.onDemandPasswordHandler!(uuid);
      expect(resolved, 'on-demand-secret-999');

      // Unknown UUID: returns null
      final unknown = await fakeAutofill.onDemandPasswordHandler!(
        'non-existent',
      );
      expect(unknown, isNull);

      // Locked: fails closed and returns null
      await fakeVault.lockVault();
      final afterLock = await fakeAutofill.onDemandPasswordHandler!(uuid);
      expect(afterLock, isNull);
    });

    test('Menu Bar Agent onDemandTotpHandler resolves 2FA code only while unlocked', () async {
      final fakeTotp = FakeTotpService(codes: ['654321']);
      TotpService.instance = fakeTotp;
      addTearDown(() => TotpService.instance = const RustTotpService());

      await fakeVault.unlockVault(
        Uint8List.fromList('testpassword123'.codeUnits),
      );

      final uuid = await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'GitHub 2FA',
          username: 'alice@example.com',
          password: 'secret-pw',
          url: 'https://github.com',
          totpSecret: 'JBSWY3DPEHPK3PXP',
          tags: [],
          recordType: rust.RecordType.login,
          favorite: false,
          uris: <rust.RecordUri>[],
        ),
      );

      await fakeVault.syncMacAutofill();
      expect(fakeAutofill.syncedIdentities.first['hasTotp'], isTrue);
      expect(fakeAutofill.onDemandTotpHandler, isNotNull);

      final code = await fakeAutofill.onDemandTotpHandler!(uuid);
      expect(code, '654321');

      await fakeVault.lockVault();
      final afterLock = await fakeAutofill.onDemandTotpHandler!(uuid);
      expect(afterLock, isNull);
    });

    test('Passkey Registration & Assertion handlers execute WebAuthn ceremonies and sync ASPasskeyCredentialIdentity metadata', () async {
      await fakeVault.unlockVault(
        Uint8List.fromList('testpassword123'.codeUnits),
      );
      final recUuid = await fakeVault.addRecord(
        const rust.NewRecord(
          title: 'example.com',
          username: 'alice@example.com',
          password: 'pw',
          url: 'https://example.com',
          tags: [],
          recordType: rust.RecordType.login,
          favorite: true,
          uris: <rust.RecordUri>[],
        ),
      );
      fakeVault.passkeys.add(
        rust.PasskeyDescriptor(
          recordUuid: recUuid,
          credentialId: 'cred-b64u-123',
          rpId: 'example.com',
          rpName: 'Example',
          userName: 'alice@example.com',
          userDisplayName: 'Alice',
          title: 'Example Passkey',
        ),
      );

      await fakeVault.syncMacAutofill();

      expect(fakeAutofill.onDemandPasskeyRegisterHandler, isNotNull);
      expect(fakeAutofill.onDemandPasskeyAssertionHandler, isNotNull);

      // Verify passkey identity was synced to ASCredentialIdentityStore without private key material
      final passkeyIdentity = fakeAutofill.syncedIdentities.firstWhere(
        (item) => item['isPasskey'] == true,
      );
      expect(passkeyIdentity['rpId'], 'example.com');
      expect(passkeyIdentity['username'], 'alice@example.com');
      expect(passkeyIdentity['credentialId'], 'cred-b64u-123');
      expect(passkeyIdentity['userHandleB64u'], isNotEmpty);
      expect(passkeyIdentity.containsKey('privateKey'), isFalse);

      // 1. Register a passkey via the Credential Provider extension callback
      final regResponseJson =
          await fakeAutofill.onDemandPasskeyRegisterHandler!(
            rpId: 'example.com',
            userName: 'alice@example.com',
            userHandleB64u: 'YWxpY2UtaGFuZGxl',
            clientDataHashB64u: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
          );

      expect(regResponseJson, isNotNull);
      final regResponse = jsonDecode(regResponseJson!) as Map<String, dynamic>;
      expect(regResponse['id'], 'fake-credential');
      expect(fakeVault.lastRegisteredOrigin, 'https://example.com');

      // 2. Assert (sign in with) the registered passkey
      final assertResponseJson =
          await fakeAutofill.onDemandPasskeyAssertionHandler!(
            rpId: 'example.com',
            credentialIdB64u: 'cred-b64u-123',
            clientDataHashB64u: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
          );

      expect(assertResponseJson, isNotNull);
      final assertResponse =
          jsonDecode(assertResponseJson!) as Map<String, dynamic>;
      expect(assertResponse['id'], 'fake-credential');
      expect(fakeVault.lastAuthenticatedOrigin, 'https://example.com');
      expect(fakeVault.lastAuthenticatedCredentialId, 'cred-b64u-123');
      expect(fakeVault.lastAuthenticatedClientDataHash, hasLength(32));

      // 3. Verify both ceremonies fail closed when the vault is locked
      await fakeVault.lockVault();
      final regLocked = await fakeAutofill.onDemandPasskeyRegisterHandler!(
        rpId: 'example.com',
        userName: 'alice@example.com',
        userHandleB64u: 'YWxpY2UtaGFuZGxl',
        clientDataHashB64u: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      );
      final assertLocked = await fakeAutofill.onDemandPasskeyAssertionHandler!(
        rpId: 'example.com',
        credentialIdB64u: 'cred-b64u-123',
        clientDataHashB64u: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      );
      expect(regLocked, isNull);
      expect(assertLocked, isNull);
    });
  });
}
