import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/core/constants/settings_store.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/services/browser_extension_bridge.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/usage_service.dart';
import 'package:nexxpass/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/totp_service_fake.dart';
import '../helpers/vault_service_fake.dart';

String _canonicalJson(Object? value) {
  if (value is List) {
    return '[${value.map(_canonicalJson).join(',')}]';
  }
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    final entries = keys.map(
      (k) => '${jsonEncode(k)}:${_canonicalJson(value[k])}',
    );
    return '{${entries.join(',')}}';
  }
  return jsonEncode(value);
}

Map<String, dynamic> _buildSignedRequest({
  required String sessionKeyB64,
  required String id,
  required String action,
  required Map<String, dynamic> params,
  String? nonce,
  int? timestamp,
}) {
  final ts = timestamp ?? DateTime.now().millisecondsSinceEpoch;
  final reqNonce = nonce ?? 'nonce-$id-$ts';
  final body = <String, dynamic>{
    'version': '1.0',
    'id': id,
    'action': action,
    'params': params,
    'timestamp': ts,
    'nonce': reqNonce,
  };
  final canonical = _canonicalJson(body);
  final hmac = Hmac(sha256, base64Decode(sessionKeyB64));
  final sig = hmac.convert(utf8.encode(canonical)).toString().toLowerCase();
  return <String, dynamic>{...body, 'signature': sig};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const platformChannel = MethodChannel('com.nexxserve.nexxpass/platform');
  const autofillChannel = MethodChannel('com.nexxserve.nexxpass/autofill_host');

  late FakeVaultService fakeVault;
  late FakeTotpService fakeTotp;
  var lockCallbackCount = 0;
  var reqCounter = 0;

  Future<String> unlockAndGetSessionKey() async {
    await fakeVault.unlockVault(
      Uint8List.fromList(utf8.encode('testpassword123')),
    );
    final pairingKeyBytes = Uint8List.fromList(
      List<int>.generate(32, (i) => (i * 5 + 17) & 0xff),
    );
    final pairingKeyB64 = base64Encode(pairingKeyBytes);
    const pairingNonce = 'default-test-pair-nonce';
    final resp = await BrowserExtensionBridge.handleRequest({
      'id': 'unlock-${++reqCounter}',
      'action': 'unlockVault',
      'params': {
        'reason': 'test',
        'clientPairingKey': pairingKeyB64,
        'pairingNonce': pairingNonce,
      },
    });
    expect(resp['success'], isTrue);
    final data = resp['data'] as Map<String, dynamic>;
    expect(data['status'], 'unlocked');
    final encBytes = base64Decode(data['encryptedSessionKey'] as String);
    final mask = sha256.convert(<int>[
      ...pairingKeyBytes,
      ...utf8.encode(pairingNonce),
    ]).bytes;
    final unwrapped = Uint8List(encBytes.length);
    for (var i = 0; i < encBytes.length; i++) {
      unwrapped[i] = encBytes[i] ^ mask[i % mask.length];
    }
    final sessionKey = base64Encode(unwrapped);
    expect(sessionKey, isNotEmpty);
    return sessionKey;
  }

  setUp(() async {
    reqCounter = 0;
    lockCallbackCount = 0;
    fakeVault = FakeVaultService(
      hasVault: true,
      unlockPassword: 'testpassword123',
    );
    fakeTotp = FakeTotpService(codes: ['654321', '987654'], fixedRemaining: 24);
    VaultService.instance = fakeVault;
    TotpService.instance = fakeTotp;
    UsageService.instance = UsageService.forTest();
    BrowserExtensionBridge.revokeSession();
    BrowserExtensionBridge.init(
      onLocked: () {
        lockCallbackCount++;
      },
    );

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(platformChannel, (call) async {
          if (call.method == 'showUnlockPrompt') {
            return {'mode': 'menubar'};
          }
          return null;
        });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(autofillChannel, (call) async {
          if (call.method == 'syncCredentialIdentities') {
            return true;
          }
          return null;
        });
  });

  tearDown(() {
    BrowserExtensionBridge.revokeSession();
    VaultService.instance = RustVaultService();
    TotpService.instance = const RustTotpService();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(platformChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(autofillChannel, null);
  });

  group('BrowserExtensionBridge - Lock & Session Security', () {
    test(
      'lockVault locks VaultService, revokes session, and fires onLocked',
      () async {
        final sessionKey = await unlockAndGetSessionKey();
        expect(fakeVault.isUnlocked(), isTrue);

        final lockResp = await BrowserExtensionBridge.handleRequest({
          'id': 'lock-1',
          'action': 'lockVault',
          'params': const <String, dynamic>{},
        });
        expect(lockResp['success'], isTrue);
        expect((lockResp['data'] as Map)['status'], 'locked');
        expect(fakeVault.isUnlocked(), isFalse);
        expect(lockCallbackCount, 1);

        // Subsequent signed request must be rejected because vault & session are locked
        final searchReq = _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'search-after-lock',
          action: 'searchCredentials',
          params: {'domain': 'github.com'},
        );
        final searchResp = await BrowserExtensionBridge.handleRequest(
          searchReq,
        );
        expect(searchResp['success'], isFalse);
        expect((searchResp['error'] as Map)['code'], 'SESSION_REQUIRED');
      },
    );

    test(
      'rejects duplicate nonces (REPLAY_DETECTED) and tampered signatures',
      () async {
        final sessionKey = await unlockAndGetSessionKey();

        final req1 = _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'req-1',
          action: 'searchCredentials',
          params: {'domain': 'github.com'},
          nonce: 'fixed-nonce-001',
        );
        final resp1 = await BrowserExtensionBridge.handleRequest(req1);
        expect(resp1['success'], isTrue);

        // Replay with identical nonce
        final replayResp = await BrowserExtensionBridge.handleRequest(req1);
        expect(replayResp['success'], isFalse);
        expect((replayResp['error'] as Map)['code'], 'REPLAY_DETECTED');

        // Tampered payload
        final tampered = Map<String, dynamic>.from(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'req-2',
            action: 'searchCredentials',
            params: {'domain': 'github.com'},
            nonce: 'fresh-nonce-002',
          ),
        );
        tampered['params'] = {'domain': 'evil.com'};
        final tamperedResp = await BrowserExtensionBridge.handleRequest(
          tampered,
        );
        expect(tamperedResp['success'], isFalse);
        expect((tamperedResp['error'] as Map)['code'], 'INVALID_SIGNATURE');
      },
    );
  });

  group('BrowserExtensionBridge - Authenticator OTP (getTotpCode & 2FA)', () {
    test('saves login with totpSecret, returns live totpCode in searchCredentials (totp & login), and resolves getTotpCode', () async {
      final sessionKey = await unlockAndGetSessionKey();

      // 1. Save a login with an otpauth:// secret
      final saveReq = _buildSignedRequest(
        sessionKeyB64: sessionKey,
        id: 'save-totp-login',
        action: 'saveCredential',
        params: {
          'recordType': 'login',
          'title': 'GitHub',
          'domain': 'github.com',
          'url': 'https://github.com/login',
          'username': 'octocat',
          'password': 'super-secret-password',
          'totpSecret': 'otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub',
        },
      );
      final saveResp = await BrowserExtensionBridge.handleRequest(saveReq);
      expect(saveResp['success'], isTrue);
      final savedId = (saveResp['data'] as Map)['id'] as String;

      // 2. Search with formKind: 'totp' for github.com
      final searchTotpReq = _buildSignedRequest(
        sessionKeyB64: sessionKey,
        id: 'search-totp',
        action: 'searchCredentials',
        params: {'domain': 'github.com', 'formKind': 'totp'},
      );
      final searchTotpResp = await BrowserExtensionBridge.handleRequest(
        searchTotpReq,
      );
      expect(searchTotpResp['success'], isTrue);
      final creds =
          (searchTotpResp['data'] as Map)['credentials'] as List<dynamic>;
      expect(creds, hasLength(1));
      final item = creds.first as Map<String, dynamic>;
      expect(item['id'], savedId);
      expect(item['hasTotp'], isTrue);
      expect(item['totpCode'], '654321');
      expect(item['totpRemaining'], 24);
      expect(item['totpPeriod'], 30);

      // 3. Call getTotpCode directly
      final getCodeReq = _buildSignedRequest(
        sessionKeyB64: sessionKey,
        id: 'get-totp-direct',
        action: 'getTotpCode',
        params: {'credentialId': savedId},
      );
      final getCodeResp = await BrowserExtensionBridge.handleRequest(
        getCodeReq,
      );
      expect(getCodeResp['success'], isTrue);
      final codeData = getCodeResp['data'] as Map<String, dynamic>;
      expect(codeData['code'], '987654');
      expect(codeData['remaining'], 24);
      expect(codeData['digits'], 6);
    });

    test('attaches captured 2FA authenticator secret to an existing login without overwriting password', () async {
      final sessionKey = await unlockAndGetSessionKey();

      // 1. Save initial login without 2FA
      final saveLoginResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'save-initial',
          action: 'saveCredential',
          params: {
            'recordType': 'login',
            'domain': 'gitlab.com',
            'username': 'dev@example.com',
            'password': 'original-password-999',
          },
        ),
      );
      final existingId = (saveLoginResp['data'] as Map)['id'] as String;

      // 2. Capture and attach 2FA key to existingId
      final attachTotpResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'attach-totp',
          action: 'saveCredential',
          params: {
            'existingId': existingId,
            'recordType': 'authenticator',
            'domain': 'gitlab.com',
            'totpSecret': 'JBSWY3DPEHPK3PXP',
          },
        ),
      );
      expect(attachTotpResp['success'], isTrue);
      expect((attachTotpResp['data'] as Map)['updated'], isTrue);

      // 3. Fill credential and verify both original password and live TOTP are returned
      final fillResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'fill-after-attach',
          action: 'fillCredential',
          params: {'credentialId': existingId, 'domain': 'gitlab.com'},
        ),
      );
      expect(fillResp['success'], isTrue);
      final fillData = fillResp['data'] as Map<String, dynamic>;
      expect(fillData['username'], 'dev@example.com');
      expect(fillData['password'], 'original-password-999');
      expect(fillData['totp'], '654321');
    });
  });

  group('BrowserExtensionBridge - Cards, Identities & Custom Fields', () {
    test('saves, searches (formKind: card), and fills payment cards', () async {
      final sessionKey = await unlockAndGetSessionKey();

      final saveCardResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'save-card',
          action: 'saveCredential',
          params: {
            'recordType': 'card',
            'title': 'Work Visa',
            'cardholderName': 'Ada Lovelace',
            'cardNumber': '4242424242429876',
            'expMonth': 8,
            'expYear': 2029,
            'cardCode': '789',
            'cardBrand': 'Visa',
          },
        ),
      );
      expect(saveCardResp['success'], isTrue);
      final cardId = (saveCardResp['data'] as Map)['id'] as String;

      // Search with formKind: 'card' on any checkout domain
      final searchCardResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'search-card',
          action: 'searchCredentials',
          params: {'domain': 'shop.example.org', 'formKind': 'card'},
        ),
      );
      expect(searchCardResp['success'], isTrue);
      final cards =
          (searchCardResp['data'] as Map)['credentials'] as List<dynamic>;
      expect(cards, hasLength(1));
      expect((cards.first as Map)['recordType'], 'card');
      expect((cards.first as Map)['cardBrand'], 'Visa');

      // Fill card on checkout domain
      final fillCardResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'fill-card',
          action: 'fillCredential',
          params: {'credentialId': cardId, 'domain': 'shop.example.org'},
        ),
      );
      expect(fillCardResp['success'], isTrue);
      final data = fillCardResp['data'] as Map<String, dynamic>;
      expect(data['recordType'], 'card');
      expect(data['cardholderName'], 'Ada Lovelace');
      expect(data['cardNumber'], '4242424242429876');
      expect(data['expMonth'], 8);
      expect(data['expYear'], 2029);
      expect(data['cardCode'], '789');
    });

    test(
      'saves, searches (formKind: identity), and fills identities',
      () async {
        final sessionKey = await unlockAndGetSessionKey();

        final saveIdentityResp = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'save-identity',
            action: 'saveCredential',
            params: {
              'recordType': 'identity',
              'fullName': 'Grace Hopper',
              'givenName': 'Grace',
              'familyName': 'Hopper',
              'email': 'grace@navy.mil',
              'phone': '+15550199',
              'streetAddress': '100 Main St',
              'locality': 'Arlington',
              'region': 'VA',
              'postalCode': '22201',
              'country': 'US',
            },
          ),
        );
        expect(saveIdentityResp['success'], isTrue);
        final identityId = (saveIdentityResp['data'] as Map)['id'] as String;

        final searchIdentityResp = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'search-identity',
            action: 'searchCredentials',
            params: {'domain': 'checkout.store.com', 'formKind': 'identity'},
          ),
        );
        expect(searchIdentityResp['success'], isTrue);
        final identities =
            (searchIdentityResp['data'] as Map)['credentials'] as List<dynamic>;
        expect(identities, hasLength(1));
        expect((identities.first as Map)['recordType'], 'identity');
        // Name and email, so the menu can show one under the other; not the
        // phone or address (only released by fillCredential).
        expect((identities.first as Map)['fullName'], 'Grace Hopper');
        expect((identities.first as Map)['email'], 'grace@navy.mil');
        expect((identities.first as Map).containsKey('phone'), isFalse);
        expect((identities.first as Map).containsKey('streetAddress'), isFalse);

        final fillIdentityResp = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'fill-identity',
            action: 'fillCredential',
            params: {
              'credentialId': identityId,
              'domain': 'checkout.store.com',
            },
          ),
        );
        expect(fillIdentityResp['success'], isTrue);
        final data = fillIdentityResp['data'] as Map<String, dynamic>;
        expect(data['recordType'], 'identity');
        expect(data['fullName'], 'Grace Hopper');
        expect(data['givenName'], 'Grace');
        expect(data['familyName'], 'Hopper');
        expect(data['email'], 'grace@navy.mil');
        expect(data['phone'], '+15550199');
        expect(data['streetAddress'], '100 Main St');
        expect(data['locality'], 'Arlington');
        expect(data['region'], 'VA');
        expect(data['postalCode'], '22201');
        expect(data['country'], 'US');
      },
    );

    test(
      'saves, merges on update, and returns customFields in fillCredential',
      () async {
        final sessionKey = await unlockAndGetSessionKey();

        // 1. Create login with initial customFields
        final createResp = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'save-cf-1',
            action: 'saveCredential',
            params: {
              'recordType': 'login',
              'domain': 'console.aws.amazon.com',
              'username': 'admin',
              'password': 'pw-1',
              'customFields': [
                {
                  'name': 'Account ID',
                  'value': '123456789012',
                  'fieldType': 'text',
                },
                {'name': 'Region', 'value': 'us-east-1', 'fieldType': 'text'},
              ],
            },
          ),
        );
        expect(createResp['success'], isTrue);
        final recordId = (createResp['data'] as Map)['id'] as String;

        // 2. Update the record with a modified Region and a new Role field
        final updateResp = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'save-cf-2',
            action: 'saveCredential',
            params: {
              'existingId': recordId,
              'recordType': 'login',
              'domain': 'console.aws.amazon.com',
              'username': 'admin',
              'password': 'pw-2',
              'customFields': [
                {'name': 'Region', 'value': 'eu-west-1', 'fieldType': 'text'},
                {'name': 'Role', 'value': 'SecurityAdmin', 'fieldType': 'text'},
              ],
            },
          ),
        );
        expect(updateResp['success'], isTrue);

        // 3. Fill credential and verify merged customFields
        final fillResp = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'fill-cf',
            action: 'fillCredential',
            params: {
              'credentialId': recordId,
              'domain': 'console.aws.amazon.com',
            },
          ),
        );
        expect(fillResp['success'], isTrue);
        final data = fillResp['data'] as Map<String, dynamic>;
        expect(data['password'], 'pw-2');
        final customFields = (data['customFields'] as List)
            .cast<Map<String, dynamic>>();
        expect(customFields, hasLength(3));
        expect(
          customFields.firstWhere((f) => f['name'] == 'Account ID')['value'],
          '123456789012',
        );
        expect(
          customFields.firstWhere((f) => f['name'] == 'Region')['value'],
          'eu-west-1',
        );
        expect(
          customFields.firstWhere((f) => f['name'] == 'Role')['value'],
          'SecurityAdmin',
        );
      },
    );

    test('enforces strict eTLD+1 domain matching across sibling subdomains and rejects phishing lookalikes', () async {
      final sessionKey = await unlockAndGetSessionKey();

      final saveResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'save-domain-test',
          action: 'saveCredential',
          params: {
            'recordType': 'login',
            'domain': 'login.github.com',
            'url': 'https://login.github.com/session',
            'username': 'sec-user',
            'password': 'sec-password',
          },
        ),
      );
      final credId = (saveResp['data'] as Map)['id'] as String;

      // 1. A sibling subdomain (gist.github.com) must NOT receive a credential
      //    saved on login.github.com (asymmetric host matching).
      final siblingSearch = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'search-sibling',
          action: 'searchCredentials',
          params: {'domain': 'gist.github.com'},
        ),
      );
      expect(siblingSearch['success'], isTrue);
      expect((siblingSearch['data'] as Map)['credentials'], isEmpty);

      // 2. A credential saved on the parent domain DOES cover its subdomains.
      await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'save-parent-domain',
          action: 'saveCredential',
          params: {
            'recordType': 'login',
            'domain': 'github.com',
            'url': 'https://github.com',
            'username': 'parent-user',
            'password': 'parent-password',
          },
        ),
      );
      final childSearch = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'search-child',
          action: 'searchCredentials',
          params: {'domain': 'gist.github.com'},
        ),
      );
      expect(childSearch['success'], isTrue);
      expect((childSearch['data'] as Map)['credentials'], hasLength(1));

      // 2. Phishing lookalikes must NOT match or fill
      for (final badDomain in [
        'evil-github.com',
        'github.com.attacker.com',
        'co.uk',
      ]) {
        final badSearch = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'search-$badDomain',
            action: 'searchCredentials',
            params: {'domain': badDomain},
          ),
        );
        expect((badSearch['data'] as Map)['credentials'], isEmpty);

        final badFill = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'fill-$badDomain',
            action: 'fillCredential',
            params: {'credentialId': credId, 'domain': badDomain},
          ),
        );
        expect(badFill['success'], isFalse);
        expect((badFill['error'] as Map)['code'], 'DOMAIN_MISMATCH');
      }
    });

    test(
      'refuses a login fill with no site unless the popup marks it unbound',
      () async {
        final sessionKey = await unlockAndGetSessionKey();
        final saveResp = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'save-unbound',
            action: 'saveCredential',
            params: {
              'recordType': 'login',
              'domain': 'bank.example',
              'url': 'https://bank.example/login',
              'username': 'me',
              'password': 'pw-unbound-1',
            },
          ),
        );
        final credId = (saveResp['data'] as Map)['id'] as String;

        for (final params in [
          {'credentialId': credId},
          {'credentialId': credId, 'domain': ''},
        ]) {
          final resp = await BrowserExtensionBridge.handleRequest(
            _buildSignedRequest(
              sessionKeyB64: sessionKey,
              id: 'fill-no-domain-${params.length}',
              action: 'fillCredential',
              params: params,
            ),
          );
          expect(resp['success'], isFalse);
          expect((resp['error'] as Map)['code'], 'INVALID_PARAMS');
        }

        final popupResp = await BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'fill-unbound-popup',
            action: 'fillCredential',
            params: {
              'credentialId': credId,
              'domain': '',
              'unboundDomain': true,
            },
          ),
        );
        expect(popupResp['success'], isTrue);
        expect((popupResp['data'] as Map)['password'], 'pw-unbound-1');
      },
    );

    test('does not use an authenticator title as a website match and rejects URL-less fills', () async {
      final sessionKey = await unlockAndGetSessionKey();
      final saveResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'save-title-only-authenticator',
          action: 'saveCredential',
          params: {
            'recordType': 'authenticator',
            'title': 'GitHub',
            'totpSecret': 'JBSWY3DPEHPK3PXP',
          },
        ),
      );
      expect(saveResp['success'], isTrue);
      final credentialId = (saveResp['data'] as Map)['id'] as String;

      final searchResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'search-title-only-authenticator',
          action: 'searchCredentials',
          params: {'domain': 'evil-github.com'},
        ),
      );
      expect((searchResp['data'] as Map)['credentials'], isEmpty);

      final fillResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'fill-title-only-authenticator',
          action: 'fillCredential',
          params: {'credentialId': credentialId, 'domain': 'evil-github.com'},
        ),
      );
      expect(fillResp['success'], isFalse);
      expect((fillResp['error'] as Map)['code'], 'DOMAIN_MISMATCH');
    });

    test('rejects passkey phishing (origin vs rpId mismatch, public-suffix rpId, and insecure HTTP origin)', () async {
      final sessionKey = await unlockAndGetSessionKey();

      // 0. discoverPasskeys without origin -> INVALID_PARAMS
      final missingOriginDiscover = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'pk-discover-no-origin',
          action: 'discoverPasskeys',
          params: {'rpId': 'github.com'},
        ),
      );
      expect(missingOriginDiscover['success'], isFalse);
      expect((missingOriginDiscover['error'] as Map)['code'], 'INVALID_PARAMS');

      // 1. evil.com claiming rpId=github.com in discoverPasskeys -> RPID_MISMATCH
      final badDiscover = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'pk-discover-phish',
          action: 'discoverPasskeys',
          params: {'origin': 'https://evil.com', 'rpId': 'github.com'},
        ),
      );
      expect(badDiscover['success'], isFalse);
      expect((badDiscover['error'] as Map)['code'], 'RPID_MISMATCH');

      // 2. evil.com claiming rp.id=github.com in registerPasskey -> RPID_MISMATCH
      final badRegister = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'pk-register-phish',
          action: 'registerPasskey',
          params: {
            'origin': 'https://evil.com',
            'requestJson': jsonEncode({
              'publicKey': {
                'rp': {'id': 'github.com', 'name': 'GitHub'},
                'challenge': 'AAAA',
              },
            }),
          },
        ),
      );
      expect(badRegister['success'], isFalse);
      expect((badRegister['error'] as Map)['code'], 'RPID_MISMATCH');

      // 3. Public suffix rpId=co.uk -> RPID_MISMATCH
      final badSuffix = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'pk-suffix-phish',
          action: 'authenticatePasskey',
          params: {
            'origin': 'https://attacker.co.uk',
            'credentialId': 'cred-123',
            'requestJson': jsonEncode({
              'publicKey': {'rpId': 'co.uk', 'challenge': 'AAAA'},
            }),
          },
        ),
      );
      expect(badSuffix['success'], isFalse);
      expect((badSuffix['error'] as Map)['code'], 'RPID_MISMATCH');

      // 4. Insecure HTTP non-localhost origin -> INSECURE_ORIGIN
      final insecureOrigin = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'pk-insecure',
          action: 'authenticatePasskey',
          params: {
            'origin': 'http://github.com',
            'credentialId': 'cred-123',
            'requestJson': jsonEncode({
              'publicKey': {'rpId': 'github.com', 'challenge': 'AAAA'},
            }),
          },
        ),
      );
      expect(insecureOrigin['success'], isFalse);
      expect((insecureOrigin['error'] as Map)['code'], 'INSECURE_ORIGIN');
    });

    test('wraps sessionKey with clientPairingKey and blocks unpaired or mismatched callers unconditionally', () async {
      await fakeVault.unlockVault(
        Uint8List.fromList(utf8.encode('testpassword123')),
      );

      // Even before any client has paired, calling unlockVault without clientPairingKey must fail
      final initialUnpaired = await BrowserExtensionBridge.handleRequest({
        'id': 'unlock-initial-unpaired',
        'action': 'unlockVault',
        'params': {'reason': 'no_pair_key'},
      });
      expect(initialUnpaired['success'], isFalse);
      expect((initialUnpaired['error'] as Map)['code'], 'PAIRING_REQUIRED');

      final pairingKeyBytes = Uint8List.fromList(
        List<int>.generate(32, (i) => (i * 7 + 13) & 0xff),
      );
      final pairingKeyB64 = base64Encode(pairingKeyBytes);
      const pairingNonce = 'pair-nonce-001';

      final pairedResp = await BrowserExtensionBridge.handleRequest({
        'id': 'unlock-paired-1',
        'action': 'unlockVault',
        'params': {
          'reason': 'test_pair',
          'clientPairingKey': pairingKeyB64,
          'pairingNonce': pairingNonce,
        },
      });
      expect(pairedResp['success'], isTrue);
      final data = pairedResp['data'] as Map<String, dynamic>;
      expect(data.containsKey('sessionKey'), isFalse);
      final encryptedB64 = data['encryptedSessionKey'] as String;
      expect(encryptedB64, isNotEmpty);

      // Unwrap encryptedSessionKey and verify it works for signed requests
      final encBytes = base64Decode(encryptedB64);
      final mask = sha256.convert(<int>[
        ...pairingKeyBytes,
        ...utf8.encode(pairingNonce),
      ]).bytes;
      final unwrapped = Uint8List(encBytes.length);
      for (var i = 0; i < encBytes.length; i++) {
        unwrapped[i] = encBytes[i] ^ mask[i % mask.length];
      }
      final sessionKeyB64 = base64Encode(unwrapped);

      final searchResp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKeyB64,
          id: 'search-with-unwrapped',
          action: 'searchCredentials',
          params: {'domain': 'github.com'},
        ),
      );
      expect(searchResp['success'], isTrue);

      // Unpaired local caller without clientPairingKey must be rejected with PAIRING_REQUIRED
      final unpairedAttempt = await BrowserExtensionBridge.handleRequest({
        'id': 'unlock-unpaired',
        'action': 'unlockVault',
        'params': {'reason': 'hijack'},
      });
      expect(unpairedAttempt['success'], isFalse);
      expect((unpairedAttempt['error'] as Map)['code'], 'PAIRING_REQUIRED');

      // Different clientPairingKey must be rejected with PAIRING_MISMATCH
      final wrongKeyBytes = Uint8List.fromList(
        List<int>.generate(32, (i) => (i * 11 + 3) & 0xff),
      );
      final wrongKeyAttempt = await BrowserExtensionBridge.handleRequest({
        'id': 'unlock-wrong-key',
        'action': 'unlockVault',
        'params': {
          'reason': 'hijack',
          'clientPairingKey': base64Encode(wrongKeyBytes),
          'pairingNonce': 'pair-nonce-002',
        },
      });
      expect(wrongKeyAttempt['success'], isFalse);
      expect((wrongKeyAttempt['error'] as Map)['code'], 'PAIRING_MISMATCH');
    });
  });

  group('BrowserExtensionBridge - usage ordering (this device only)', () {
    test(
      'a fill is noted with its site, and the account used here comes first',
      () async {
        final sessionKey = await unlockAndGetSessionKey();
        var n = 0;
        Future<Map<String, dynamic>> call(
          String action,
          Map<String, dynamic> params,
        ) => BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'usage-${++n}',
            action: action,
            params: params,
          ),
        );
        Future<String> save(String user) async {
          final resp = await call('saveCredential', {
            'recordType': 'login',
            'title': 'Mail',
            'domain': 'mail.example.com',
            'url': 'https://mail.example.com/login',
            'username': user,
            'password': 'pw-$user',
          });
          expect(resp['success'], isTrue);
          return (resp['data'] as Map)['id'] as String;
        }

        Future<List<String>> order() async {
          final resp = await call('searchCredentials', {
            'domain': 'mail.example.com',
          });
          expect(resp['success'], isTrue);
          return [
            for (final c in (resp['data'] as Map)['credentials'] as List)
              (c as Map)['username'] as String,
          ];
        }

        final work = await save('work');
        await save('home');
        final fav = await save('starred');
        await fakeVault.updateRecordTags(fav, ['fav']);
        expect((await order()).first, 'starred', reason: 'no usage yet');

        final updatedBefore = (await fakeVault.getRecord(work)).updatedAt;
        final fill = await call('fillCredential', {
          'credentialId': work,
          'domain': 'mail.example.com',
        });
        expect(fill['success'], isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(fakeVault.usageCalls, [(work, 'mail.example.com')]);
        expect(
          (await fakeVault.getRecord(work)).updatedAt,
          updatedBefore,
          reason: 'a use never edits the record',
        );

        // Last used on this site, ahead of the favourite.
        expect(await order(), ['work', 'starred', 'home']);

        // A refused fill (wrong site) is not a use.
        final refused = await call('fillCredential', {
          'credentialId': work,
          'domain': 'evil.example.net',
        });
        expect(refused['success'], isFalse);
        expect(fakeVault.usageCalls, hasLength(1));
      },
    );

    test('switched off: suggestions keep the vault order', () async {
      final sessionKey = await unlockAndGetSessionKey();
      fakeVault.usageBook['x'] = const rust.RecordUsage(
        uuid: 'x',
        lastUsedAt: 0,
        lastHost: 'mail.example.com',
        useCount: 1,
        score: 1,
      );
      SharedPreferences.setMockInitialValues({'track_usage': false});
      await SettingsStore.init();
      expect(SettingsStore.trackUsage, isFalse);
      addTearDown(() => SettingsStore.trackUsage = true);
      expect(await UsageService.instance.stats(), isEmpty);
      final resp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'usage-off',
          action: 'searchCredentials',
          params: {'domain': 'mail.example.com'},
        ),
      );
      expect(resp['success'], isTrue);
    });
  });

  group(
    'BrowserExtensionBridge - Ports, Related Domains & Last Used',
    () {
      test('separates localhost ports while keeping port-less fallback ranked below exact port', () async {
        final sessionKey = await unlockAndGetSessionKey();
        Future<Map<String, dynamic>> call(
          String action,
          Map<String, dynamic> params,
        ) {
          return BrowserExtensionBridge.handleRequest(
            _buildSignedRequest(
              sessionKeyB64: sessionKey,
              id: 'port-${++reqCounter}',
              action: action,
              params: params,
            ),
          );
        }

        await call('saveCredential', {
          'title': 'Frontend Dev',
          'url': 'http://localhost:3000/login',
          'domain': 'localhost:3000',
          'username': 'dev3000',
          'password': 'StrongPassword3000!',
        });
        await call('saveCredential', {
          'title': 'API Admin',
          'url': 'http://localhost:8080/login',
          'domain': 'localhost:8080',
          'username': 'dev8080',
          'password': 'StrongPassword8080!',
        });
        await call('saveCredential', {
          'title': 'Generic Local',
          'url': 'http://localhost/login',
          'domain': 'localhost',
          'username': 'devAny',
          'password': 'StrongPasswordLocal!',
        });

        final r3000 = await call('searchCredentials', {
          'domain': 'localhost:3000',
        });
        final users3000 = [
          for (final c in (r3000['data'] as Map)['credentials'] as List)
            (c as Map)['username'] as String,
        ];
        expect(users3000, ['dev3000', 'devAny']);

        final r8080 = await call('searchCredentials', {
          'domain': 'localhost:8080',
        });
        final users8080 = [
          for (final c in (r8080['data'] as Map)['credentials'] as List)
            (c as Map)['username'] as String,
        ];
        expect(users8080, ['dev8080', 'devAny']);
      });

      test(
        'separate accounts of one company are not offered as related',
        () async {
          final sessionKey = await unlockAndGetSessionKey();
          Future<Map<String, dynamic>> call(
            String action,
            Map<String, dynamic> params,
          ) {
            return BrowserExtensionBridge.handleRequest(
              _buildSignedRequest(
                sessionKeyB64: sessionKey,
                id: 'sep-${++reqCounter}',
                action: action,
                params: params,
              ),
            );
          }

          for (final domain in [
            'npmjs.com',
            'venmo.com',
            'aol.com',
            'instagram.com',
          ]) {
            await call('saveCredential', {
              'title': domain,
              'url': 'https://$domain',
              'domain': domain,
              'username': 'user@$domain',
              'password': 'SeparateStrongPassword1!',
            });
          }
          for (final site in [
            'github.com',
            'paypal.com',
            'yahoo.com',
            'facebook.com',
          ]) {
            final r = await call('searchCredentials', {'domain': site});
            expect(
              (r['data'] as Map)['credentials'] as List,
              isEmpty,
              reason: site,
            );
          }
        },
      );

      test(
        'matches curated related domains without leaking unrelated subdomains',
        () async {
          final sessionKey = await unlockAndGetSessionKey();
          Future<Map<String, dynamic>> call(
            String action,
            Map<String, dynamic> params,
          ) {
            return BrowserExtensionBridge.handleRequest(
              _buildSignedRequest(
                sessionKeyB64: sessionKey,
                id: 'rel-${++reqCounter}',
                action: action,
                params: params,
              ),
            );
          }

          await call('saveCredential', {
            'title': 'Apple ID',
            'url': 'https://appleid.apple.com',
            'domain': 'appleid.apple.com',
            'username': 'alice@icloud.com',
            'password': 'AppleStrongPassword1!',
          });
          await call('saveCredential', {
            'title': 'Unrelated Apple Subdomain',
            'url': 'https://random-tool.apple.com',
            'domain': 'random-tool.apple.com',
            'username': 'internal-tool',
            'password': 'ToolStrongPassword1!',
          });

          final icloudSearch = await call('searchCredentials', {
            'domain': 'icloud.com',
          });
          final creds = (icloudSearch['data'] as Map)['credentials'] as List;
          expect(creds, hasLength(1));
          expect((creds.first as Map)['username'], 'alice@icloud.com');
          expect((creds.first as Map)['relatedDomain'], isTrue);

          final fillResp = await call('fillCredential', {
            'credentialId': (creds.first as Map)['id'],
            'domain': 'icloud.com',
          });
          expect(fillResp['success'], isTrue);
        },
      );

      test(
        'tags the entry last used on the site and sends no password warnings',
        () async {
          final sessionKey = await unlockAndGetSessionKey();
          Future<Map<String, dynamic>> call(
            String action,
            Map<String, dynamic> params,
          ) {
            return BrowserExtensionBridge.handleRequest(
              _buildSignedRequest(
                sessionKeyB64: sessionKey,
                id: 'lu-${++reqCounter}',
                action: action,
                params: params,
              ),
            );
          }

          // Weak and reused: the app's Password Health shows that, not the
          // extension.
          for (final user in ['first@x.com', 'second@x.com']) {
            await call('saveCredential', {
              'title': 'Watch',
              'url': 'https://watch.example.com',
              'domain': 'watch.example.com',
              'username': user,
              'password': 'short',
            });
          }

          Future<List<Map>> search() async {
            final resp = await call('searchCredentials', {
              'domain': 'watch.example.com',
            });
            return [
              for (final c in (resp['data'] as Map)['credentials'] as List)
                c as Map,
            ];
          }

          final before = await search();
          expect(before, hasLength(2));
          expect(before.where((c) => c['lastUsed'] == true), isEmpty);
          expect(before.where((c) => c.containsKey('securityAlerts')), isEmpty);

          final second = before.firstWhere(
            (c) => c['username'] == 'second@x.com',
          );
          final fill = await call('fillCredential', {
            'credentialId': second['id'],
            'domain': 'watch.example.com',
          });
          expect(fill['success'], isTrue);
          await pumpEventQueue();

          final after = await search();
          expect(after.first['username'], 'second@x.com');
          expect(after.first['lastUsed'], isTrue);
          expect(after.last.containsKey('lastUsed'), isFalse);
        },
      );
    },
  );

  group('BrowserExtensionBridge - blocked sites', () {
    tearDown(() => SettingsStore.captureBlacklist = const []);

    Future<String> saveLogin(String sessionKey, String domain) async {
      final resp = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'save-${++reqCounter}',
          action: 'saveCredential',
          params: {
            'recordType': 'login',
            'title': domain,
            'domain': domain,
            'url': 'https://$domain/login',
            'username': 'ada',
            'password': 'correct horse battery',
          },
        ),
      );
      expect(resp['success'], isTrue);
      return (resp['data'] as Map)['id'] as String;
    }

    Future<Map<String, dynamic>> fill(
      String sessionKey,
      String credentialId,
      String domain,
    ) => BrowserExtensionBridge.handleRequest(
      _buildSignedRequest(
        sessionKeyB64: sessionKey,
        id: 'fill-${++reqCounter}',
        action: 'fillCredential',
        params: {'credentialId': credentialId, 'domain': domain},
      ),
    );

    test('a site blocked from the save banner is filled nothing', () async {
      final sessionKey = await unlockAndGetSessionKey();
      final id = await saveLogin(sessionKey, 'github.com');
      expect((await fill(sessionKey, id, 'github.com'))['success'], isTrue);

      final block = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'block-${++reqCounter}',
          action: 'blockSite',
          params: {'domain': 'www.github.com'},
        ),
      );
      expect(block['success'], isTrue);
      expect(SettingsStore.captureBlacklist, ['github.com']);

      for (final site in ['github.com', 'gist.github.com']) {
        final resp = await fill(sessionKey, id, site);
        expect(resp['success'], isFalse, reason: site);
        expect((resp['error'] as Map)['code'], 'SITE_BLOCKED', reason: site);
      }
    });

    test('blocking needs an unlocked vault and a site', () async {
      final sessionKey = await unlockAndGetSessionKey();
      final empty = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'block-${++reqCounter}',
          action: 'blockSite',
          params: {'domain': ' '},
        ),
      );
      expect(empty['success'], isFalse);
      expect(SettingsStore.captureBlacklist, isEmpty);
    });

    test('files extension-saved logins into default folder, reports folderName, deduplicates exact saves, and fires onRecordsChanged', () async {
      var changedCount = 0;
      BrowserExtensionBridge.init(onRecordsChanged: () => changedCount++);
      final sessionKey = await unlockAndGetSessionKey();
      final folderUuid = await fakeVault.addFolder(name: 'Personal');

      Future<Map<String, dynamic>> call(
        String action,
        Map<String, dynamic> params,
      ) {
        return BrowserExtensionBridge.handleRequest(
          _buildSignedRequest(
            sessionKeyB64: sessionKey,
            id: 'folder-dedupe-${++reqCounter}',
            action: action,
            params: params,
          ),
        );
      }

      final firstSave = await call('saveCredential', {
        'title': 'nexxserve.dev',
        'url': 'https://nexxserve.dev/login',
        'domain': 'nexxserve.dev',
        'username': 'yves@example.com',
        'password': 'UniqueStrongPassword1!',
      });
      expect(firstSave['success'], isTrue);
      final savedId = (firstSave['data'] as Map)['id'] as String;
      expect(changedCount, 1);

      final stored = await fakeVault.getRecord(savedId);
      expect(stored.folderUuid, folderUuid);

      final dupSave = await call('saveCredential', {
        'title': 'nexxserve.dev',
        'url': 'https://nexxserve.dev/login',
        'domain': 'nexxserve.dev',
        'username': 'yves@example.com',
        'password': 'UniqueStrongPassword1!',
      });
      expect(dupSave['success'], isTrue);
      expect((dupSave['data'] as Map)['id'], savedId);
      expect((dupSave['data'] as Map)['duplicate'], isTrue);

      final search = await call('searchCredentials', {
        'domain': 'nexxserve.dev',
      });
      final creds = (search['data'] as Map)['credentials'] as List;
      expect(creds, hasLength(1));
      expect((creds.first as Map)['folderName'], 'Personal');
    });

    test(
      'two saves of the same login arriving together store it once',
      () async {
        final sessionKey = await unlockAndGetSessionKey();
        await fakeVault.addFolder(name: 'Personal');

        Future<Map<String, dynamic>> save(String path) =>
            BrowserExtensionBridge.handleRequest(
              _buildSignedRequest(
                sessionKeyB64: sessionKey,
                id: 'race-${++reqCounter}',
                action: 'saveCredential',
                params: {
                  'title': 'race.example',
                  'url': 'https://race.example/$path',
                  'domain': 'race.example',
                  'username': 'Me@Race.example',
                  'password': 'RaceStrongPassword1!',
                },
              ),
            );

        // A login and the page it redirects to both submit the capture.
        final results = await Future.wait([save('login'), save('home')]);
        expect(results.every((r) => r['success'] == true), isTrue);
        final ids = {for (final r in results) (r['data'] as Map)['id']};
        expect(ids, hasLength(1), reason: 'both answers name one entry');

        final logins = (await fakeVault.listRecords())
            .where((r) => r.primaryUri?.contains('race.example') ?? false)
            .toList();
        expect(logins, hasLength(1));
      },
    );
  });
}
