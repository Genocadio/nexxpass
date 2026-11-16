import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/rust/api/core.dart' as rust;
import '../features/biometric/biometric_unlock_service.dart';
import 'platform_service.dart';
import 'totp_service.dart';
import 'vault_service.dart';

/// Bridges native messaging requests from the browser extension
/// (`onBrowserExtensionRequest` on `com.nexxserve.nexxpass/platform`)
/// to [VaultService] and [TotpService].
class BrowserExtensionBridge {
  BrowserExtensionBridge._();

  static String? _sessionKey;
  static bool _initialized = false;
  static VoidCallback? _onUnlocked;
  static final Map<String, int> _seenNonces = <String, int>{};
  static const int _replayWindowMs = 5 * 60 * 1000;
  static const MethodChannel _autofillHostChannel = MethodChannel(
    'com.nexxserve.nexxpass/autofill_host',
  );

  static const Set<String> _publicActions = {
    'ping',
    'getVaultStatus',
    'unlockVault',
  };

  /// Clears the active encrypted browser extension session key and replay cache.
  static void revokeSession() {
    _sessionKey = null;
    _seenNonces.clear();
  }

  /// Registers the platform channel handlers on macOS. Idempotent.
  static void init({VoidCallback? onUnlocked}) {
    if (onUnlocked != null) {
      _onUnlocked = onUnlocked;
    }
    if (_initialized || kIsWeb || !Platform.isMacOS) return;
    _initialized = true;
    PlatformService.setBrowserExtensionRequestHandler(handleRequest);
    PlatformService.setMenuBarUnlockHandler(handleMenuBarUnlock);
    PlatformService.setRevokeBrowserExtensionSessionHandler(revokeSession);
  }

  /// Syncs login credentials into the macOS Menu Bar agent and AutoFill store.
  static Future<void> syncMenuBarItems() async {
    if (kIsWeb || !Platform.isMacOS || !VaultService.instance.isUnlocked()) {
      return;
    }
    try {
      final items = await VaultService.instance.listRecords();
      final records = items
          .where((item) => !item.archived && item.recordType == 'login')
          .map((item) => {
                'uuid': item.uuid,
                'title': item.title,
                'username': item.username,
                'domain': _extractHost(item.primaryUri ?? item.url) ?? '',
                'favorite': item.favorite,
                'hasTotp': item.hasTotp,
                'isPasskey': false,
              })
          .toList();
      await _autofillHostChannel.invokeMethod<bool>(
        'syncCredentialIdentities',
        {'records': records},
      );
    } catch (_) {
      // Best-effort menu bar sync.
    }
  }

  /// Handles password or Touch ID unlock triggered directly from the macOS Menu Bar popover.
  static Future<Map<String, dynamic>> handleMenuBarUnlock(
    Map<String, dynamic> args,
  ) async {
    final mode = (args['mode'] as String?) ?? 'password';
    try {
      if (mode == 'biometric') {
        final ok = await _tryBiometricUnlock();
        if (!ok) {
          return {
            'unlocked': false,
            'error': 'Touch ID is not enrolled or was cancelled.',
          };
        }
      } else {
        final password = (args['password'] as String?) ?? '';
        if (password.isEmpty) {
          return {'unlocked': false, 'error': 'Enter your master password.'};
        }
        await VaultService.instance.unlockVault(
          encodeMasterPassword(password),
          fallbackPassword: encodeLegacyMasterPassword(password),
        );
      }
      _onUnlocked?.call();
      await PlatformService.setVaultUnlocked(true);
      await syncMenuBarItems();
      return {'unlocked': true};
    } catch (e) {
      return {
        'unlocked': false,
        'error': mode == 'biometric'
            ? 'Touch ID unlock failed.'
            : 'Incorrect master password.',
      };
    }
  }

  static Future<bool> _tryBiometricUnlock() async {
    const biometric = ChannelBiometricUnlockService();
    final enrolled = await biometric.isEnrolled();
    if (!enrolled) return false;
    final meta = await VaultService.instance.loadBiometricMeta();
    if (meta == null) return false;

    final secret = await biometric.unlock(
      iv: meta.gcmIv,
      wrappedSecret: meta.wrappedSecret,
    );
    try {
      await VaultService.instance.unlockWithBiometricSecret(secret);
    } finally {
      try {
        secret.fillRange(0, secret.length, 0);
      } catch (_) {}
    }
    return VaultService.instance.isUnlocked();
  }

  /// Handles a single JSON request forwarded by `BrowserExtensionManager.swift`.
  static Future<Map<String, dynamic>> handleRequest(
    Map<String, dynamic> request,
  ) async {
    final id = (request['id'] as String?) ?? '';
    final action = (request['action'] as String?) ?? '';
    final params = (request['params'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};

    try {
      if (!VaultService.instance.isUnlocked()) {
        _sessionKey = null;
        _seenNonces.clear();
      }

      final requiresAuth = !_publicActions.contains(action) &&
          !(action == 'generatePassword' && _sessionKey == null);
      if (requiresAuth) {
        final authError = _verifyRequest(id, request);
        if (authError != null) {
          return authError;
        }
      }

      switch (action) {
        case 'ping':
          final unlocked = VaultService.instance.isUnlocked();
          return _ok(id, {
            'status': 'ready',
            'vaultStatus': unlocked ? 'unlocked' : 'locked',
          });

        case 'getVaultStatus':
          final unlocked = VaultService.instance.isUnlocked();
          return _ok(id, {
            'status': unlocked ? 'unlocked' : 'locked',
          });

        case 'unlockVault':
          if (!VaultService.instance.isUnlocked()) {
            // Try Touch ID prompt first if enrolled; otherwise drop down the
            // macOS Menu Bar popover (or open main window if disabled).
            var biometricOk = false;
            try {
              biometricOk = await _tryBiometricUnlock();
            } catch (_) {
              biometricOk = false;
            }
            if (biometricOk) {
              _onUnlocked?.call();
              await PlatformService.setVaultUnlocked(true);
              await syncMenuBarItems();
            } else {
              final promptMode = await PlatformService.showUnlockPrompt();
              return _err(
                id,
                'VAULT_LOCKED',
                promptMode == 'menubar'
                    ? 'Enter your master password in the NexxPass menu bar.'
                    : 'Unlock NexxPass desktop app to access your vault.',
              );
            }
          }
          _sessionKey ??= _generateSessionKey();
          return _ok(id, {
            'status': 'unlocked',
            'sessionKey': _sessionKey,
          });

        case 'searchCredentials':
          return await _handleSearchCredentials(id, params);

        case 'fillCredential':
          return await _handleFillCredential(id, params);

        case 'saveCredential':
          return await _handleSaveCredential(id, params);

        case 'generatePassword':
          return await _handleGeneratePassword(id, params);

        case 'getVaultMetadata':
          return await _handleGetVaultMetadata(id, params);

        case 'discoverPasskeys':
          return await _handleDiscoverPasskeys(id, params);

        case 'registerPasskey':
          return await _handleRegisterPasskey(id, params);

        case 'authenticatePasskey':
          return await _handleAuthenticatePasskey(id, params);

        default:
          return _err(id, 'UNKNOWN_ACTION', 'Unsupported action: $action');
      }
    } catch (e) {
      return _err(id, 'INTERNAL_ERROR', e.toString());
    }
  }

  static Future<Map<String, dynamic>> _handleSearchCredentials(
    String id,
    Map<String, dynamic> params,
  ) async {
    if (!VaultService.instance.isUnlocked()) {
      return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
    }

    final domain = (params['domain'] as String?)?.trim().toLowerCase();
    final query = (params['query'] as String?)?.trim().toLowerCase();
    final limit = (params['limit'] as num?)?.toInt() ?? 10;

    final items = await VaultService.instance.listRecords();
    final matches = items.where((item) {
      if (item.archived || item.recordType != 'login') return false;

      if (domain != null && domain.isNotEmpty) {
        final itemHost = _extractHost(item.primaryUri ?? item.url);
        if (itemHost == null || !_hostsMatch(domain, itemHost)) {
          return false;
        }
      }

      if (query != null && query.isNotEmpty) {
        final haystacks = [
          item.title,
          item.username,
          item.primaryUri ?? '',
          ...item.tags,
        ];
        final matched = haystacks.any((h) => h.toLowerCase().contains(query));
        if (!matched) return false;
      }

      return true;
    }).toList();

    matches.sort((a, b) {
      if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });

    final capped = matches.take(limit.clamp(1, 100)).map(_projectItem).toList();
    return _ok(id, {'credentials': capped});
  }

  static Future<Map<String, dynamic>> _handleFillCredential(
    String id,
    Map<String, dynamic> params,
  ) async {
    if (!VaultService.instance.isUnlocked()) {
      return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
    }

    final credentialId = (params['credentialId'] as String?)?.trim() ?? '';
    final domain = (params['domain'] as String?)?.trim().toLowerCase();
    if (credentialId.isEmpty) {
      return _err(id, 'INVALID_PARAMS', 'Missing credentialId.');
    }

    final record = await VaultService.instance.getRecord(credentialId);

    if (domain != null && domain.isNotEmpty) {
      final candidateUris = <String>[
        if (record.url != null && record.url!.isNotEmpty) record.url!,
        ...record.uris.map((u) => u.uri),
      ];
      if (candidateUris.isNotEmpty) {
        final allowed = candidateUris.any((raw) {
          final host = _extractHost(raw);
          return host != null && _hostsMatch(domain, host);
        });
        if (!allowed) {
          return _err(
            id,
            'DOMAIN_MISMATCH',
            'Credential does not match domain $domain.',
          );
        }
      }
    }

    String? totpCode;
    final totpSecret = record.totpSecret ?? record.login?.totp;
    if (totpSecret != null && totpSecret.isNotEmpty) {
      try {
        final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final generated = await TotpService.instance.generate(
          totpSecret,
          nowSeconds,
        );
        totpCode = generated.code;
      } catch (_) {
        // Non-fatal: return username/password even if TOTP generation fails.
      }
    }

    return _ok(id, {
      'id': record.uuid,
      'title': record.title,
      'username': record.login?.username ?? record.username,
      'password': record.login?.password ?? record.password,
      'totp': ?totpCode,
    });
  }

  static Future<Map<String, dynamic>> _handleSaveCredential(
    String id,
    Map<String, dynamic> params,
  ) async {
    if (!VaultService.instance.isUnlocked()) {
      return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
    }

    final existingId = (params['existingId'] as String?)?.trim();
    final recordTypeStr =
        ((params['recordType'] as String?) ?? 'login').trim().toLowerCase();
    final title = (params['title'] as String?)?.trim();
    final username = (params['username'] as String?) ?? '';
    final password = (params['password'] as String?) ?? '';
    final url = (params['url'] as String?)?.trim();
    final domain = (params['domain'] as String?)?.trim();
    final effectiveUrl = (url != null && url.isNotEmpty)
        ? url
        : (domain != null && domain.isNotEmpty ? 'https://$domain' : null);

    final isCard = recordTypeStr == 'card';
    final isIdentity = recordTypeStr == 'identity';
    final recordType = isCard
        ? rust.RecordType.card
        : (isIdentity ? rust.RecordType.identity : rust.RecordType.login);

    final cardNumber = (params['cardNumber'] as String?)?.trim() ?? '';
    final cardData = isCard
        ? rust.CardData(
            cardholderName: (params['cardholderName'] as String?)?.trim() ?? '',
            number: cardNumber,
            expMonth: (params['expMonth'] as num?)?.toInt(),
            expYear: (params['expYear'] as num?)?.toInt(),
            code: (params['cardCode'] as String?)?.trim() ?? '',
            brand: (params['cardBrand'] as String?)?.trim(),
          )
        : null;

    final identityEmail = (params['email'] as String?)?.trim() ?? '';
    final identityPhone = (params['phone'] as String?)?.trim() ?? '';
    final identityData = isIdentity
        ? rust.IdentityData(
            email: identityEmail,
            emails: identityEmail.isNotEmpty ? [identityEmail] : const [],
            prefix: _trimmedOrEmpty(params['prefix'] as String?),
            fullName: _trimmedOrEmpty(params['fullName'] as String?),
            givenName: _trimmedOrEmpty(params['givenName'] as String?),
            middleName: _trimmedOrEmpty(params['middleName'] as String?),
            familyName: _trimmedOrEmpty(params['familyName'] as String?),
            streetAddress: _trimmedOrEmpty(params['streetAddress'] as String?),
            extendedAddress:
                _trimmedOrEmpty(params['extendedAddress'] as String?),
            fullAddress: _trimmedOrEmpty(params['fullAddress'] as String?),
            locality: _trimmedOrEmpty(params['locality'] as String?),
            region: _trimmedOrEmpty(params['region'] as String?),
            country: _trimmedOrEmpty(params['country'] as String?),
            postalCode: _trimmedOrEmpty(params['postalCode'] as String?),
            phone: identityPhone,
            phones: identityPhone.isNotEmpty ? [identityPhone] : const [],
            company: _trimmedOrEmpty(params['company'] as String?),
            ssn: '',
            passportNumber: '',
            licenseNumber: '',
          )
        : null;

    final uris = effectiveUrl != null
        ? [
            rust.RecordUri(
              uri: effectiveUrl,
              matchMode: 'domain',
              pattern: effectiveUrl,
            ),
          ]
        : const <rust.RecordUri>[];

    if (existingId != null && existingId.isNotEmpty) {
      final existing = await VaultService.instance.getRecord(existingId);
      final updatedLogin = (!isCard && !isIdentity)
          ? rust.LoginData(
              username: username.isNotEmpty
                  ? username
                  : (existing.login?.username ?? existing.username),
              password: password.isNotEmpty
                  ? password
                  : (existing.login?.password ?? existing.password),
              totp: existing.login?.totp ?? existing.totpSecret,
              uris: existing.login?.uris.isNotEmpty == true
                  ? existing.login!.uris
                  : uris,
              secondPassword: existing.login?.secondPassword,
            )
          : existing.login;

      final updated = rust.Record(
        uuid: existing.uuid,
        title: existing.title,
        username: (!isCard && !isIdentity && username.isNotEmpty)
            ? username
            : existing.username,
        password: (!isCard && !isIdentity && password.isNotEmpty)
            ? password
            : existing.password,
        url: existing.url ?? effectiveUrl,
        notes: existing.notes,
        totpSecret: existing.totpSecret,
        tags: existing.tags,
        createdAt: existing.createdAt,
        updatedAt: existing.updatedAt,
        recordType: existing.recordType,
        card: cardData ?? existing.card,
        identity: identityData ?? existing.identity,
        uris: existing.uris.isNotEmpty ? existing.uris : uris,
        login: updatedLogin,
        secureNote: existing.secureNote,
        sshKey: existing.sshKey,
        wifi: existing.wifi,
        database: existing.database,
        apiCredential: existing.apiCredential,
        passkey: existing.passkey,
        customFields: existing.customFields,
        securityQuestions: existing.securityQuestions,
        passwordHistory: existing.passwordHistory,
        linkedRecords: existing.linkedRecords,
        favorite: existing.favorite,
        archived: existing.archived,
        attachments: existing.attachments,
        folderUuid: existing.folderUuid,
        trashedAt: existing.trashedAt,
      );

      await VaultService.instance.updateRecord(updated);
      await syncMenuBarItems();
      return _ok(id, {'id': existingId, 'updated': true});
    }

    final defaultTitle = isCard
        ? (cardNumber.length >= 4
            ? 'Card •••• ${cardNumber.substring(cardNumber.length - 4)}'
            : 'Saved Card')
        : (isIdentity
            ? (_nonEmptyOrNull(params['fullName'] as String?) ??
                (identityEmail.isNotEmpty ? identityEmail : null) ??
                'Saved Identity')
            : (domain ?? effectiveUrl ?? 'Saved Login'));

    final record = rust.NewRecord(
      title: (title != null && title.isNotEmpty) ? title : defaultTitle,
      username: username,
      password: password,
      url: effectiveUrl,
      uris: uris,
      recordType: recordType,
      card: cardData,
      identity: identityData,
    );

    final newUuid = await VaultService.instance.addRecord(record);
    await syncMenuBarItems();
    return _ok(id, {'id': newUuid, 'updated': false});
  }

  static String? _nonEmptyOrNull(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  static String _trimmedOrEmpty(String? value) => value?.trim() ?? '';

  static Future<Map<String, dynamic>> _handleGeneratePassword(
    String id,
    Map<String, dynamic> params,
  ) async {
    final opts = rust.PasswordGeneratorOptions(
      length: ((params['length'] as num?)?.toInt() ?? 16).clamp(8, 128),
      useUppercase: (params['useUppercase'] as bool?) ?? true,
      useLowercase: (params['useLowercase'] as bool?) ?? true,
      useDigits: (params['useNumbers'] as bool?) ?? true,
      useSymbols: (params['useSymbols'] as bool?) ?? true,
      excludeAmbiguous: (params['excludeAmbiguous'] as bool?) ?? false,
    );

    final password = await VaultService.instance.generatePassword(opts);
    return _ok(id, {'password': password});
  }

  static Future<Map<String, dynamic>> _handleGetVaultMetadata(
    String id,
    Map<String, dynamic> params,
  ) async {
    if (!VaultService.instance.isUnlocked()) {
      return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
    }

    final includeArchived = (params['includeArchived'] as bool?) ?? false;
    final items = await VaultService.instance.listRecords();
    final filtered = items
        .where((item) => item.recordType == 'login' && (includeArchived || !item.archived))
        .map(_projectItem)
        .toList();

    return _ok(id, {'credentials': filtered});
  }

  static Future<Map<String, dynamic>> _handleDiscoverPasskeys(
    String id,
    Map<String, dynamic> params,
  ) async {
    if (!VaultService.instance.isUnlocked()) {
      return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
    }

    final rpId = (params['rpId'] as String?)?.trim() ?? '';
    if (rpId.isEmpty) {
      return _err(id, 'INVALID_PARAMS', 'Missing rpId.');
    }

    final passkeys = await VaultService.instance.discoverPasskeys(rpId);
    final list = passkeys
        .map((p) => {
              'credentialId': p.credentialId,
              'rpId': p.rpId,
              'rpName': p.rpName,
              'userName': p.userName,
              'userDisplayName': p.userDisplayName,
              'recordUuid': p.recordUuid,
            })
        .toList();
    return _ok(id, {'passkeys': list});
  }

  static Future<Map<String, dynamic>> _handleRegisterPasskey(
    String id,
    Map<String, dynamic> params,
  ) async {
    if (!VaultService.instance.isUnlocked()) {
      return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
    }

    final origin = (params['origin'] as String?)?.trim() ?? '';
    final requestJson = (params['requestJson'] as String?) ?? '';
    if (origin.isEmpty || requestJson.isEmpty) {
      return _err(id, 'INVALID_PARAMS', 'Missing origin or requestJson.');
    }

    final folders = await VaultService.instance.listFolders();
    var folderUuid = folders.isNotEmpty ? folders.first.uuid : null;
    folderUuid ??= await VaultService.instance.addFolder(name: 'Personal');

    var effectiveRequestJson = requestJson;
    try {
      final decoded = jsonDecode(effectiveRequestJson);
      if (decoded is Map<String, dynamic>) {
        decoded['userVerified'] = true;
        if (decoded['publicKey'] is Map<String, dynamic>) {
          (decoded['publicKey'] as Map<String, dynamic>)['userVerified'] = true;
        }
        effectiveRequestJson = jsonEncode(decoded);
      }
    } catch (_) {}

    final result = await VaultService.instance.registerPasskey(
      origin: origin,
      creationOptionsJson: effectiveRequestJson,
      folderUuid: folderUuid,
    );
    await syncMenuBarItems();
    return _ok(id, {
      'recordUuid': result.recordUuid,
      'registrationResponseJson': result.responseJson,
    });
  }

  static Future<Map<String, dynamic>> _handleAuthenticatePasskey(
    String id,
    Map<String, dynamic> params,
  ) async {
    if (!VaultService.instance.isUnlocked()) {
      return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
    }

    final origin = (params['origin'] as String?)?.trim() ?? '';
    final requestJson = (params['requestJson'] as String?) ?? '';
    final credentialId = (params['credentialId'] as String?)?.trim() ?? '';
    if (origin.isEmpty || requestJson.isEmpty || credentialId.isEmpty) {
      return _err(id, 'INVALID_PARAMS', 'Missing passkey assertion parameters.');
    }

    var effectiveRequestJson = requestJson;
    try {
      final decoded = jsonDecode(effectiveRequestJson);
      if (decoded is Map<String, dynamic>) {
        decoded['userVerified'] = true;
        if (decoded['publicKey'] is Map<String, dynamic>) {
          (decoded['publicKey'] as Map<String, dynamic>)['userVerified'] = true;
        }
        effectiveRequestJson = jsonEncode(decoded);
      }
    } catch (_) {}

    final result = await VaultService.instance.authenticatePasskey(
      origin: origin,
      assertionOptionsJson: effectiveRequestJson,
      credentialId: credentialId,
    );
    return _ok(id, {
      'recordUuid': result.recordUuid,
      'assertionResponseJson': result.responseJson,
    });
  }

  static Map<String, dynamic> _projectItem(rust.RecordListItem item) {
    return {
      'id': item.uuid,
      'title': item.title,
      'username': item.username,
      'domain': _extractHost(item.primaryUri ?? item.url) ?? '',
      'hasTotp': item.hasTotp,
      'favorite': item.favorite,
    };
  }

  static String? _extractHost(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final trimmed = raw.trim().toLowerCase();
    final parsed = Uri.tryParse(trimmed.contains('://') ? trimmed : 'https://$trimmed');
    final host = parsed?.host;
    if (host == null || host.isEmpty) return null;
    return host;
  }

  static bool _hostsMatch(String requestHost, String recordHost) {
    if (requestHost == recordHost) return true;
    return requestHost.endsWith('.$recordHost') ||
        recordHost.endsWith('.$requestHost');
  }

  static Map<String, dynamic>? _verifyRequest(
    String id,
    Map<String, dynamic> request,
  ) {
    final keyB64 = _sessionKey;
    if (keyB64 == null || keyB64.isEmpty) {
      return _err(
        id,
        'SESSION_REQUIRED',
        'No active extension session. Unlock vault first.',
      );
    }

    final timestamp = (request['timestamp'] as num?)?.toInt();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (timestamp == null || (nowMs - timestamp).abs() > _replayWindowMs) {
      return _err(id, 'TIMESTAMP_EXPIRED', 'Request timestamp outside 5-minute window.');
    }

    final nonce = (request['nonce'] as String?) ?? '';
    if (nonce.isEmpty) {
      return _err(id, 'INVALID_NONCE', 'Missing request nonce.');
    }
    _seenNonces.removeWhere((_, ts) => (nowMs - ts).abs() > _replayWindowMs);
    if (_seenNonces.containsKey(nonce)) {
      return _err(id, 'REPLAY_DETECTED', 'Duplicate request nonce.');
    }

    final signature = ((request['signature'] as String?) ?? '').toLowerCase();
    if (signature.isEmpty) {
      return _err(id, 'MISSING_SIGNATURE', 'Missing HMAC-SHA256 signature.');
    }

    final body = Map<String, dynamic>.from(request)..remove('signature');
    final canonical = _canonicalJson(body);
    final hmac = Hmac(sha256, base64Decode(keyB64));
    final expected = hmac.convert(utf8.encode(canonical)).toString().toLowerCase();

    if (!_constantTimeEquals(signature, expected)) {
      return _err(id, 'INVALID_SIGNATURE', 'Invalid HMAC-SHA256 signature.');
    }

    _seenNonces[nonce] = nowMs;
    return null;
  }

  static String _canonicalJson(Object? value) {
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

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static String _generateSessionKey() {
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    return base64Encode(bytes);
  }

  static Map<String, dynamic> _ok(String id, Map<String, dynamic> data) => {
        'version': '1.0',
        'id': id,
        'success': true,
        'data': data,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      };

  static Map<String, dynamic> _err(String id, String code, String message) => {
        'version': '1.0',
        'id': id,
        'success': false,
        'error': {
          'code': code,
          'message': message,
        },
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      };
}
