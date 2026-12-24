import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/features/passkey/passkey_ceremony.dart';
import 'package:nexxpass/features/passkey/passkey_platform_service.dart';
import 'package:nexxpass/services/vault_service.dart';

import '../../helpers/biometric_unlock_service_fake.dart';
import '../../helpers/passkey_platform_service_fake.dart';
import '../../helpers/vault_service_fake.dart';

/// Builds the request map Kotlin sends on `onPasskeyRequest`.
Map<String, Object?> _request({
  String flow = 'create',
  String requestJson = '{"rp":{"id":"example.com"}}',
  String origin = 'https://example.com',
  String rpId = 'example.com',
  String? credentialId,
}) {
  return {
    'flow': flow,
    'requestJson': requestJson,
    'origin': origin,
    'rpId': rpId,
    'credentialId': ?credentialId,
  };
}

void main() {
  late FakeVaultService fakeVault;
  late FakePasskeyPlatformService fakePlatform;
  late FakeBiometricUnlockService fakeBiometric;
  late PasskeyCeremonyController controller;
  late int unlockedCallbacks;

  setUp(() async {
    fakeVault = FakeVaultService();
    // The vault always holds a folder in practice (created with the vault);
    // seed one so the create flow has a destination.
    await fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
    await fakeVault.addFolder(name: 'Personal');
    await fakeVault.lockVault();

    fakePlatform = FakePasskeyPlatformService();
    fakeBiometric = FakeBiometricUnlockService(available: true);
    controller = PasskeyCeremonyController(
      platform: fakePlatform,
      biometric: fakeBiometric,
    );
    PasskeyCeremonyController.instance = controller;
    unlockedCallbacks = 0;
    controller.onUnlocked = () => unlockedCallbacks++;

    VaultService.instance = fakeVault;
  });

  tearDown(() {
    VaultService.instance = RustVaultService();
    PasskeyCeremonyController.instance = PasskeyCeremonyController();
  });

  group('request validation', () {
    test('missing required fields cancels without entering a state', () async {
      await controller.handleRequest(const {'flow': 'create'});

      expect(fakePlatform.cancelCount, 1);
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });

    test('unknown flow cancels', () async {
      await controller.handleRequest(_request(flow: 'nonsense'));

      expect(fakePlatform.cancelCount, 1);
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });

    test('get_assertion without a credentialId cancels', () async {
      await controller.handleRequest(_request(flow: 'get_assertion'));

      expect(fakePlatform.cancelCount, 1);
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });

    test('malformed request JSON cancels', () async {
      fakeVault.failParseOptions = true;

      await controller.handleRequest(_request());

      expect(fakePlatform.cancelCount, 1);
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });
  });

  group('locked vault', () {
    test('create shows the unlock form with parsed display fields', () async {
      await controller.handleRequest(_request());

      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);
      expect(controller.state.flow, 'create');
      expect(controller.state.rpName, 'Example');
      expect(controller.state.userName, 'User');
      expect(controller.state.userVerification, 'preferred');
      expect(fakePlatform.cancelCount, 0);
    });

    test('a wrong password returns to the form with an error', () async {
      await controller.handleRequest(_request());
      await controller.submitPassword('wrong');

      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);
      expect(controller.state.errorMessage, 'Incorrect master password');
      expect(fakePlatform.lastCreate, isNull);
      expect(unlockedCallbacks, 0);
    });

    test('an empty password is rejected before unlocking', () async {
      await controller.handleRequest(_request());
      await controller.submitPassword('');

      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);
      expect(controller.state.errorMessage, 'Enter your master password');
      expect(fakeVault.isUnlocked(), isFalse);
    });

    test('the correct password completes the create ceremony', () async {
      await controller.handleRequest(_request());
      await controller.submitPassword('testpassword123');

      expect(fakePlatform.lastCreate, FakeVaultService.fakeResponseJson);
      expect(fakeVault.lastRegisteredOrigin, 'https://example.com');
      // A relying-party-triggered create always mints a standalone record.
      expect(fakeVault.lastRegisteredRecordUuid, isNull);
      // …filed in the vault's default folder (the seeded "Personal").
      expect(fakeVault.lastRegisteredFolderUuid, 'folder-1');
      expect(unlockedCallbacks, 1);
      // The success card auto-dismisses back to idle.
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });

    test('a superseding request cancels the in-flight ceremony', () async {
      await controller.handleRequest(_request());
      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);

      await controller.handleRequest(_request(flow: 'unlock_relay'));

      expect(fakePlatform.cancelCount, 1);
      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);
      expect(controller.state.flow, 'unlock_relay');
    });

    test('cancel reports to the relying party and returns to idle', () async {
      await controller.handleRequest(_request());
      await controller.cancel();

      expect(fakePlatform.cancelCount, 1);
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });

    test('biometric unlock continues the ceremony', () async {
      await fakeVault.saveBiometricMeta(
        keyAlias: 'test-key',
        gcmIv: Uint8List.fromList(List.filled(12, 0)),
        wrappedSecret: Uint8List.fromList(List.filled(32, 1)),
        enrolledAt: 0,
        backing: 'software',
      );
      await fakeBiometric.enroll(
        secret: Uint8List.fromList(List.filled(32, 7)),
        allowDeviceCredential: false,
      );

      await controller.handleRequest(_request());
      await controller.submitBiometric();

      expect(fakeVault.isUnlocked(), isTrue);
      expect(fakePlatform.lastCreate, FakeVaultService.fakeResponseJson);
      expect(unlockedCallbacks, 1);
    });

    test('biometric unlock failure returns to the form', () async {
      await fakeVault.saveBiometricMeta(
        keyAlias: 'test-key',
        gcmIv: Uint8List.fromList(List.filled(12, 0)),
        wrappedSecret: Uint8List.fromList(List.filled(32, 1)),
        enrolledAt: 0,
        backing: 'software',
      );
      // No sealed secret seeded: unlock throws BiometricDeniedException.

      await controller.handleRequest(_request());
      await controller.submitBiometric();

      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);
      expect(
        controller.state.errorMessage,
        'Biometric unlock failed. Try your master password.',
      );
      expect(fakePlatform.lastCreate, isNull);
    });
  });

  group('unlocked vault', () {
    setUp(() async {
      await fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
    });

    test('create completes without showing the unlock form', () async {
      await controller.handleRequest(_request());

      expect(fakePlatform.lastCreate, FakeVaultService.fakeResponseJson);
      expect(fakeVault.lastRegisteredFolderUuid, 'folder-1');
      expect(fakeVault.lastRegisteredRecordUuid, isNull);
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });

    test('assertion completes with the credential the RP named', () async {
      fakeVault.passkeys.add(
        const rust.PasskeyDescriptor(
          recordUuid: 'r1',
          credentialId: 'cred-1',
          rpId: 'example.com',
          userName: 'alice@example.com',
          title: 'Example',
        ),
      );

      await controller.handleRequest(
        _request(flow: 'get_assertion', credentialId: 'cred-1'),
      );

      expect(fakePlatform.lastAssertion, FakeVaultService.fakeResponseJson);
      expect(fakeVault.lastAuthenticatedOrigin, 'https://example.com');
      expect(fakeVault.lastAuthenticatedCredentialId, 'cred-1');
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });

    test(
      'assertion forwards clientDataHash to vault service when provided',
      () async {
        fakeVault.passkeys.add(
          const rust.PasskeyDescriptor(
            recordUuid: 'r1',
            credentialId: 'cred-1',
            rpId: 'example.com',
            userName: 'alice@example.com',
            title: 'Example',
          ),
        );
        final hash = Uint8List.fromList(List<int>.filled(32, 7));

        await controller.handleRequest({
          ..._request(flow: 'get_assertion', credentialId: 'cred-1'),
          'clientDataHash': hash,
        });

        expect(fakePlatform.lastAssertion, FakeVaultService.fakeResponseJson);
        expect(fakeVault.lastAuthenticatedClientDataHash, hash);
      },
    );

    test('a locked-out assertion surfaces as an error card', () async {
      fakeVault.failCeremony = true;

      await controller.handleRequest(
        _request(flow: 'get_assertion', credentialId: 'cred-1'),
      );

      expect(controller.state.status, PasskeyCeremonyStatus.error);
      expect(fakePlatform.cancelCount, 1);
      expect(fakePlatform.lastAssertion, isNull);
    });

    test(
      'unlock relay answers the begin-get with discovered entries',
      () async {
        fakeVault.passkeys
          ..add(
            const rust.PasskeyDescriptor(
              recordUuid: 'r1',
              credentialId: 'cred-1',
              rpId: 'example.com',
              userName: 'alice@example.com',
              title: 'Example',
            ),
          )
          ..add(
            const rust.PasskeyDescriptor(
              recordUuid: 'r2',
              credentialId: 'cred-2',
              rpId: 'example.com',
              title: 'Example',
            ),
          )
          ..add(
            const rust.PasskeyDescriptor(
              recordUuid: 'r3',
              credentialId: 'cred-3',
              rpId: 'other.com',
              userName: 'bob@other.com',
              title: 'Other',
            ),
          );

        await controller.handleRequest(_request(flow: 'unlock_relay'));

        final entries = fakePlatform.lastEntries!;
        // Only this RP's credentials, not other.com's.
        expect(entries, hasLength(2));
        expect(entries[0], {
          'credentialId': 'cred-1',
          'title': 'Example',
          'username': 'alice@example.com',
        });
        // No userName: falls back to userDisplayName, then the title.
        expect(entries[1], {
          'credentialId': 'cred-2',
          'title': 'Example',
          'username': 'Example',
        });
        expect(controller.state.status, PasskeyCeremonyStatus.idle);
      },
    );
  });

  group('user verification', () {
    setUp(() async {
      await fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
      await fakeVault.saveBiometricMeta(
        keyAlias: 'test-key',
        gcmIv: Uint8List.fromList(List.filled(12, 0)),
        wrappedSecret: Uint8List.fromList(List.filled(32, 1)),
        enrolledAt: 0,
        backing: 'software',
      );
    });

    test('UV preferred with a dismissed prompt still completes', () async {
      fakeBiometric.failVerify = true; // available but dismissed

      await controller.handleRequest(_request());

      expect(fakeBiometric.verifyCalls, 1);
      expect(fakePlatform.lastCreate, FakeVaultService.fakeResponseJson);
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });

    test('UV required with a dismissed prompt cancels', () async {
      fakeVault.creationUserVerification = 'required';
      fakeBiometric.failVerify = true;

      await controller.handleRequest(_request());

      expect(fakeBiometric.verifyCalls, 1);
      expect(controller.state.status, PasskeyCeremonyStatus.error);
      expect(
        controller.state.errorMessage,
        'Verification was required but not completed.',
      );
      expect(fakePlatform.cancelCount, 1);
      expect(fakePlatform.lastCreate, isNull);
    });

    test(
      'without biometric hardware UV required prompts for master password',
      () async {
        fakeVault.creationUserVerification = 'required';
        fakeBiometric.available = false;

        await controller.handleRequest(_request());

        expect(fakeBiometric.verifyCalls, 0);
        expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);
        expect(fakePlatform.lastCreate, isNull);

        await controller.submitPassword('testpassword123');

        expect(fakePlatform.lastCreate, FakeVaultService.fakeResponseJson);
        expect(controller.state.status, PasskeyCeremonyStatus.idle);
      },
    );

    test('UV required still prompts system verifier when quick-unlock is not enrolled', () async {
      await fakeVault.clearBiometricMeta();
      fakeVault.creationUserVerification = 'required';
      fakeBiometric.available = true;
      fakeBiometric.failVerify = true;

      await controller.handleRequest(_request());

      expect(fakeBiometric.verifyCalls, 1);
      expect(controller.state.status, PasskeyCeremonyStatus.error);
      expect(fakePlatform.lastCreate, isNull);
    });

    test('unlock relay never prompts for user verification', () async {
      fakeVault.passkeys.add(
        const rust.PasskeyDescriptor(
          recordUuid: 'r1',
          credentialId: 'cred-1',
          rpId: 'example.com',
          title: 'Example',
        ),
      );

      await controller.handleRequest(_request(flow: 'unlock_relay'));

      expect(fakeBiometric.verifyCalls, 0);
      expect(fakePlatform.lastEntries, hasLength(1));
    });

    test('unlocking during ceremony satisfies UV without a second biometric prompt', () async {
      fakeVault.creationUserVerification = 'required';
      await fakeBiometric.enroll(
        secret: Uint8List.fromList(List.filled(32, 7)),
        allowDeviceCredential: false,
      );
      await fakeVault.lockVault();

      await controller.handleRequest(_request());
      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);

      await controller.submitBiometric();

      expect(fakeVault.isUnlocked(), isTrue);
      // Biometric unlock already verified the user; verify() must not be called a second time.
      expect(fakeBiometric.verifyCalls, 0);
      expect(fakePlatform.lastCreate, FakeVaultService.fakeResponseJson);
    });
  });

  group('channel handler', () {
    test('answers null immediately and starts the ceremony', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      registerPasskeyChannelHandler();

      ByteData? reply;
      final data = kPasskeyChannel.codec.encodeMethodCall(
        MethodCall('onPasskeyRequest', _request()),
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(kPasskeyChannel.name, data, (r) => reply = r);

      // The handler is fire-and-forget: Kotlin's retry loop stops on the
      // immediate null while the ceremony runs headless.
      expect(reply, isNotNull);
      expect(kPasskeyChannel.codec.decodeEnvelope(reply!), isNull);
      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);
    });
  });

  group('attach picker', () {
    /// Seeds a login the request's site (example.com) matches, and leaves the
    /// vault open so the ceremony runs straight through to the picker.
    Future<String> seedLoginForRp() async {
      await fakeVault.unlockVault(encodeMasterPassword('testpassword123'));
      return fakeVault.addRecord(
        rust.NewRecord(
          title: 'Example',
          username: 'ada@example.com',
          password: 'hunter2',
          url: 'https://example.com',
          tags: const [],
          recordType: rust.RecordType.login,
          uris: const [],
        ),
      );
    }

    test('a matching login pauses the ceremony on the picker', () async {
      final loginUuid = await seedLoginForRp();

      await controller.handleRequest(_request());

      expect(controller.state.status, PasskeyCeremonyStatus.chooseTarget);
      expect(controller.state.attachCandidates, hasLength(1));
      expect(controller.state.attachCandidates.single.uuid, loginUuid);
      expect(controller.state.attachCandidates.single.title, 'Example');
      expect(
        controller.state.attachCandidates.single.username,
        'ada@example.com',
      );
      // Nothing registered yet — the ceremony waits on the choice.
      expect(fakeVault.lastRegisteredRecordUuid, isNull);
      expect(fakePlatform.lastCreate, isNull);
    });

    test('picking the login attaches the credential to it', () async {
      final loginUuid = await seedLoginForRp();
      await controller.handleRequest(_request());

      await controller.chooseTarget(loginUuid);

      expect(fakePlatform.lastCreate, FakeVaultService.fakeResponseJson);
      expect(fakeVault.lastRegisteredRecordUuid, loginUuid);
      final saved = await fakeVault.getRecord(loginUuid);
      expect(saved.passkey, isNotNull);
      expect(saved.passkey!.rpId, 'example.com');
      expect(saved.recordType, rust.RecordType.login);
      // The attach changes only the credential field.
      expect(saved.username, 'ada@example.com');
      expect(saved.password, 'hunter2');
      expect(saved.title, 'Example');
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });

    test('the standalone option still mints a new record', () async {
      await seedLoginForRp();

      await controller.handleRequest(_request());
      await controller.chooseTarget(null);

      expect(fakeVault.lastRegisteredRecordUuid, isNull);
      expect(fakePlatform.lastCreate, FakeVaultService.fakeResponseJson);
      // The seeded login plus the new standalone passkey.
      expect(await fakeVault.listRecords(), hasLength(2));
    });

    test('a login that already holds a passkey is not offered', () async {
      final loginUuid = await seedLoginForRp();
      await fakeVault.registerPasskey(
        origin: 'https://example.com',
        creationOptionsJson: '{}',
        recordUuid: loginUuid,
      );

      await controller.handleRequest(_request());

      expect(controller.state.status, PasskeyCeremonyStatus.idle);
      expect(controller.state.attachCandidates, isEmpty);
      // No picker → straight to a standalone record.
      expect(fakeVault.lastRegisteredRecordUuid, isNull);
      expect(fakePlatform.lastCreate, FakeVaultService.fakeResponseJson);
    });

    test('the locked vault shows the picker after unlocking', () async {
      final loginUuid = await seedLoginForRp();
      await fakeVault.lockVault();

      await controller.handleRequest(_request());
      expect(controller.state.status, PasskeyCeremonyStatus.needsUnlock);

      await controller.submitPassword('testpassword123');

      expect(controller.state.status, PasskeyCeremonyStatus.chooseTarget);
      expect(controller.state.attachCandidates.single.uuid, loginUuid);
      expect(unlockedCallbacks, 1);
      expect(fakeVault.lastRegisteredRecordUuid, isNull);
    });

    test('cancel from the picker cancels the ceremony', () async {
      await seedLoginForRp();
      await controller.handleRequest(_request());
      expect(controller.state.status, PasskeyCeremonyStatus.chooseTarget);

      await controller.cancel();

      expect(fakePlatform.cancelCount, 1);
      expect(controller.state.status, PasskeyCeremonyStatus.idle);
    });
  });
}
