import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexxpass/services/browser_extension_bridge.dart';
import 'package:nexxpass/services/totp_service.dart';
import 'package:nexxpass/services/vault_service.dart';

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
  return <String, dynamic>{
    ...body,
    'signature': sig,
  };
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
    final resp = await BrowserExtensionBridge.handleRequest({
      'id': 'unlock-${++reqCounter}',
      'action': 'unlockVault',
      'params': {'reason': 'test'},
    });
    expect(resp['success'], isTrue);
    final data = resp['data'] as Map<String, dynamic>;
    expect(data['status'], 'unlocked');
    final sessionKey = data['sessionKey'] as String;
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
    fakeTotp = FakeTotpService(
      codes: ['654321', '987654'],
      fixedRemaining: 24,
    );
    VaultService.instance = fakeVault;
    TotpService.instance = fakeTotp;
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
    test('lockVault locks VaultService, revokes session, and fires onLocked',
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
      final searchResp = await BrowserExtensionBridge.handleRequest(searchReq);
      expect(searchResp['success'], isFalse);
      expect((searchResp['error'] as Map)['code'], 'SESSION_REQUIRED');
    });

    test('rejects duplicate nonces (REPLAY_DETECTED) and tampered signatures',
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
      final tamperedResp = await BrowserExtensionBridge.handleRequest(tampered);
      expect(tamperedResp['success'], isFalse);
      expect((tamperedResp['error'] as Map)['code'], 'INVALID_SIGNATURE');
    });
  });

  group('BrowserExtensionBridge - Authenticator OTP (getTotpCode & 2FA)', () {
    test(
        'saves login with totpSecret, returns live totpCode in searchCredentials (totp & login), and resolves getTotpCode',
        () async {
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
          'totpSecret':
              'otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub',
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
        params: {
          'domain': 'github.com',
          'formKind': 'totp',
        },
      );
      final searchTotpResp =
          await BrowserExtensionBridge.handleRequest(searchTotpReq);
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
      final getCodeResp =
          await BrowserExtensionBridge.handleRequest(getCodeReq);
      expect(getCodeResp['success'], isTrue);
      final codeData = getCodeResp['data'] as Map<String, dynamic>;
      expect(codeData['code'], '987654');
      expect(codeData['remaining'], 24);
      expect(codeData['digits'], 6);
    });

    test(
        'attaches captured 2FA authenticator secret to an existing login without overwriting password',
        () async {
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
          params: {
            'credentialId': existingId,
            'domain': 'gitlab.com',
          },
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
          params: {
            'domain': 'shop.example.org',
            'formKind': 'card',
          },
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
          params: {
            'credentialId': cardId,
            'domain': 'shop.example.org',
          },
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

    test('saves, searches (formKind: identity), and fills identities',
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
          params: {
            'domain': 'checkout.store.com',
            'formKind': 'identity',
          },
        ),
      );
      expect(searchIdentityResp['success'], isTrue);
      final identities =
          (searchIdentityResp['data'] as Map)['credentials'] as List<dynamic>;
      expect(identities, hasLength(1));
      expect((identities.first as Map)['recordType'], 'identity');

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
    });

    test('saves, merges on update, and returns customFields in fillCredential',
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
              {
                'name': 'Region',
                'value': 'us-east-1',
                'fieldType': 'text',
              },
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
              {
                'name': 'Region',
                'value': 'eu-west-1',
                'fieldType': 'text',
              },
              {
                'name': 'Role',
                'value': 'SecurityAdmin',
                'fieldType': 'text',
              },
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
      final customFields =
          (data['customFields'] as List).cast<Map<String, dynamic>>();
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
    });

    test(
        'enforces strict eTLD+1 domain matching across sibling subdomains and rejects phishing lookalikes',
        () async {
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

      // 1. Sibling subdomain (gist.github.com) shares eTLD+1 (github.com) -> matches
      final siblingSearch = await BrowserExtensionBridge.handleRequest(
        _buildSignedRequest(
          sessionKeyB64: sessionKey,
          id: 'search-sibling',
          action: 'searchCredentials',
          params: {'domain': 'gist.github.com'},
        ),
      );
      expect(siblingSearch['success'], isTrue);
      expect((siblingSearch['data'] as Map)['credentials'], hasLength(1));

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
  });
}
