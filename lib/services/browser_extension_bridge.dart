import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/constants/settings_store.dart';
import '../core/rust/api/core.dart' as rust;
import '../features/biometric/biometric_unlock_service.dart';
import '../features/vault/providers/vault_provider.dart' show formatRecordTitle;
import 'platform_service.dart';
import 'totp_service.dart';
import 'vault_service.dart';

/// Bridges native messaging requests from the browser extension
/// (`onBrowserExtensionRequest` on `com.nexxserve.nexxpass/platform`)
/// to [VaultService] and [TotpService].
class BrowserExtensionBridge {
  BrowserExtensionBridge._();

  static String? _sessionKey;
  static String? _pairedClientKeyHash;
  static bool _initialized = false;
  static VoidCallback? _onUnlocked;
  static VoidCallback? _onLocked;
  static final Map<String, int> _seenNonces = <String, int>{};
  static const int _replayWindowMs = 5 * 60 * 1000;
  static const MethodChannel _autofillHostChannel = MethodChannel(
    'com.nexxserve.nexxpass/autofill_host',
  );

  static const Set<String> _publicActions = {
    'ping',
    'getVaultStatus',
    'unlockVault',
    'lockVault',
  };

  /// Clears the active encrypted browser extension session key and replay cache.
  static void revokeSession() {
    _sessionKey = null;
    _pairedClientKeyHash = null;
    _seenNonces.clear();
  }

  /// Registers the platform channel handlers on macOS. Idempotent.
  static void init({VoidCallback? onUnlocked, VoidCallback? onLocked}) {
    if (onUnlocked != null) {
      _onUnlocked = onUnlocked;
    }
    if (onLocked != null) {
      _onLocked = onLocked;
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
          .where(
            (item) =>
                !item.archived &&
                (item.recordType == 'login' ||
                    item.recordType == 'authenticator' ||
                    item.recordType == 'passkey' ||
                    item.recordType == 'card'),
          )
          .map(
            (item) => {
              'uuid': item.uuid,
              'title': formatRecordTitle(item.title),
              'username': item.recordType == 'card'
                  ? (item.cardBrand ?? 'Payment card')
                  : item.username,
              'domain': _extractHost(item.primaryUri ?? item.url) ?? item.title,
              'favorite': item.favorite,
              'hasTotp': item.hasTotp || item.recordType == 'authenticator',
              'isPasskey': item.recordType == 'passkey',
              'hasPasskey':
                  item.recordType == 'passkey' || item.tags.contains('passkey'),
              'recordType': item.recordType,
              'cardBrand': item.cardBrand ?? '',
            },
          )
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
    final params =
        (request['params'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};

    try {
      if (!VaultService.instance.isUnlocked()) {
        _sessionKey = null;
        _seenNonces.clear();
      }

      final requiresAuth =
          !_publicActions.contains(action) &&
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
          return _ok(id, {'status': unlocked ? 'unlocked' : 'locked'});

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
          final rawPairingKey = (params['clientPairingKey'] as String?)?.trim();
          final pairingNonce =
              (params['pairingNonce'] as String?)?.trim() ??
              (request['nonce'] as String?)?.trim() ??
              'default-nonce';

          if (rawPairingKey == null || rawPairingKey.isEmpty) {
            return _err(
              id,
              'PAIRING_REQUIRED',
              'A paired browser extension key is required to obtain the session key.',
            );
          }

          final Uint8List keyBytes;
          try {
            keyBytes = base64Decode(rawPairingKey);
          } catch (_) {
            return _err(
              id,
              'INVALID_PAIRING_KEY',
              'Malformed clientPairingKey encoding.',
            );
          }
          if (keyBytes.length < 16) {
            return _err(
              id,
              'INVALID_PAIRING_KEY',
              'clientPairingKey must be at least 128 bits.',
            );
          }
          final keyHash = sha256.convert(keyBytes).toString();
          if (_pairedClientKeyHash != null && _pairedClientKeyHash != keyHash) {
            return _err(
              id,
              'PAIRING_MISMATCH',
              'Client pairing key does not match the active paired session.',
            );
          }
          _pairedClientKeyHash = keyHash;
          final sessionBytes = base64Decode(_sessionKey!);
          final mask = sha256.convert(<int>[
            ...keyBytes,
            ...utf8.encode(pairingNonce),
          ]).bytes;
          final wrapped = Uint8List(sessionBytes.length);
          for (var i = 0; i < sessionBytes.length; i++) {
            wrapped[i] = sessionBytes[i] ^ mask[i % mask.length];
          }
          return _ok(id, {
            'status': 'unlocked',
            'encryptedSessionKey': base64Encode(wrapped),
            'pairingNonce': pairingNonce,
          });

        case 'lockVault':
          revokeSession();
          try {
            await VaultService.instance.lockVault();
          } catch (_) {}
          await PlatformService.setVaultUnlocked(false);
          _onLocked?.call();
          return _ok(id, {'status': 'locked'});

        case 'searchCredentials':
          return await _handleSearchCredentials(id, params);

        case 'fillCredential':
          return await _handleFillCredential(id, params);

        case 'getTotpCode':
          return await _handleGetTotpCode(id, params);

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
    final formKind = ((params['formKind'] as String?) ?? 'login')
        .trim()
        .toLowerCase();
    final limit = (params['limit'] as num?)?.toInt() ?? 10;

    if (SettingsStore.isDomainBlacklisted(domain)) {
      return _ok(id, {'credentials': const <Map<String, dynamic>>[]});
    }

    final items = await VaultService.instance.listRecords();
    final matches = items.where((item) {
      if (item.archived) return false;

      if (formKind == 'card') {
        if (item.recordType != 'card') return false;
      } else if (formKind == 'identity') {
        if (item.recordType != 'identity') return false;
      } else if (formKind == 'totp') {
        if (!item.hasTotp) return false;
      } else if (formKind == 'any') {
        if (!const {
          'login',
          'authenticator',
          'card',
          'identity',
        }.contains(item.recordType)) {
          return false;
        }
      } else {
        if (item.recordType != 'login' && item.recordType != 'authenticator') {
          return false;
        }
      }

      if (domain != null &&
          domain.isNotEmpty &&
          formKind != 'card' &&
          formKind != 'identity') {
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
          item.cardBrand ?? '',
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

    final selected = matches.take(limit.clamp(1, 100)).toList();
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final projected = <Map<String, dynamic>>[];

    for (final item in selected) {
      final entry = _projectItem(item);
      if (item.hasTotp) {
        try {
          final full = await VaultService.instance.getRecord(item.uuid);
          final secret = full.totpSecret ?? full.login?.totp;
          if (secret != null && secret.isNotEmpty) {
            final generated = await TotpService.instance.generate(
              secret,
              nowSeconds,
            );
            if (generated.valid && generated.code.isNotEmpty) {
              entry['totpCode'] = generated.code;
              entry['totpRemaining'] = generated.remaining;
              entry['totpPeriod'] = generated.period;
            }
          }
        } catch (_) {}
      }
      projected.add(entry);
    }

    return _ok(id, {'credentials': projected});
  }

  static Future<Map<String, dynamic>> _handleGetTotpCode(
    String id,
    Map<String, dynamic> params,
  ) async {
    if (!VaultService.instance.isUnlocked()) {
      return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
    }

    final credentialId = (params['credentialId'] as String?)?.trim() ?? '';
    if (credentialId.isEmpty) {
      return _err(id, 'INVALID_PARAMS', 'Missing credentialId.');
    }

    final record = await VaultService.instance.getRecord(credentialId);
    final totpSecret = record.totpSecret ?? record.login?.totp;
    if (totpSecret == null || totpSecret.isEmpty) {
      return _err(
        id,
        'NO_TOTP',
        'No authenticator key configured for this item.',
      );
    }

    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final generated = await TotpService.instance.generate(
      totpSecret,
      nowSeconds,
    );
    if (!generated.valid || generated.code.isEmpty) {
      return _err(
        id,
        'INVALID_TOTP',
        generated.error.isNotEmpty ? generated.error : 'Invalid TOTP secret.',
      );
    }

    return _ok(id, {
      'id': record.uuid,
      'title': record.title,
      'username': record.login?.username ?? record.username,
      'code': generated.code,
      'remaining': generated.remaining,
      'period': generated.period,
      'digits': generated.digits,
    });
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
    final isCard =
        record.recordType == rust.RecordType.card || record.card != null;
    final isIdentity =
        record.recordType == rust.RecordType.identity ||
        record.identity != null;

    if (!isCard && !isIdentity && domain != null && domain.isNotEmpty) {
      final candidateUris = <String>[
        if (record.url != null && record.url!.isNotEmpty) record.url!,
        ...record.uris.map((u) => u.uri),
        if (record.login != null) ...record.login!.uris.map((u) => u.uri),
      ];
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

    final customFieldsList = record.customFields
        .map(
          (cf) => {
            'name': cf.name,
            'value': cf.value,
            'fieldType': cf.fieldType,
          },
        )
        .toList();

    if (isCard && record.card != null) {
      final card = record.card!;
      return _ok(id, {
        'id': record.uuid,
        'recordType': 'card',
        'title': record.title,
        'cardholderName': card.cardholderName,
        'cardNumber': card.number,
        'expMonth': card.expMonth,
        'expYear': card.expYear,
        'cardCode': card.code,
        'cardBrand': card.brand ?? '',
        'customFields': customFieldsList,
      });
    }

    if (isIdentity && record.identity != null) {
      final ident = record.identity!;
      return _ok(id, {
        'id': record.uuid,
        'recordType': 'identity',
        'title': record.title,
        'prefix': ident.prefix,
        'fullName': ident.fullName,
        'givenName': ident.givenName,
        'middleName': ident.middleName,
        'familyName': ident.familyName,
        'email': ident.email,
        'phone': ident.phone,
        'streetAddress': ident.streetAddress,
        'extendedAddress': ident.extendedAddress,
        'locality': ident.locality,
        'region': ident.region,
        'postalCode': ident.postalCode,
        'country': ident.country,
        'company': ident.company,
        'customFields': customFieldsList,
      });
    }

    String? totpCode;
    int? totpRemaining;
    int? totpPeriod;
    final totpSecret = record.totpSecret ?? record.login?.totp;
    if (totpSecret != null && totpSecret.isNotEmpty) {
      try {
        final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final generated = await TotpService.instance.generate(
          totpSecret,
          nowSeconds,
        );
        if (generated.valid && generated.code.isNotEmpty) {
          totpCode = generated.code;
          totpRemaining = generated.remaining;
          totpPeriod = generated.period;
        }
      } catch (_) {
        // Non-fatal: return username/password even if TOTP generation fails.
      }
    }

    return _ok(id, {
      'id': record.uuid,
      'recordType': record.recordType == rust.RecordType.authenticator
          ? 'authenticator'
          : 'login',
      'title': record.title,
      'username': record.login?.username ?? record.username,
      'password': record.login?.password ?? record.password,
      'totp': ?totpCode,
      'totpRemaining': ?totpRemaining,
      'totpPeriod': ?totpPeriod,
      'customFields': customFieldsList,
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
    final recordTypeStr = ((params['recordType'] as String?) ?? 'login')
        .trim()
        .toLowerCase();
    final title = (params['title'] as String?)?.trim();
    final username = (params['username'] as String?) ?? '';
    final password = (params['password'] as String?) ?? '';
    final rawTotpInput =
        ((params['totpSecret'] ?? params['totp']) as String?)?.trim() ?? '';
    final url = (params['url'] as String?)?.trim();
    final domain = (params['domain'] as String?)?.trim();
    final effectiveUrl = (url != null && url.isNotEmpty)
        ? url
        : (domain != null && domain.isNotEmpty ? 'https://$domain' : null);

    if (!SettingsStore.isUrlAllowedForCapture(effectiveUrl, domain: domain)) {
      return _err(
        id,
        'CAPTURE_BLOCKED',
        'Capture is blocked by security settings (insecure HTTP or blacklisted domain).',
      );
    }

    String? normalizedTotp;
    String? totpIssuer;
    String? totpAccount;
    if (rawTotpInput.isNotEmpty) {
      try {
        final parsed = await TotpService.instance.parseSetup(rawTotpInput);
        if (parsed.valid && parsed.stored.isNotEmpty) {
          normalizedTotp = parsed.stored;
          if (parsed.issuer.isNotEmpty) totpIssuer = parsed.issuer;
          if (parsed.account.isNotEmpty) totpAccount = parsed.account;
        } else {
          normalizedTotp = rawTotpInput;
        }
      } catch (_) {
        normalizedTotp = rawTotpInput;
      }
    }

    final incomingCustomFields = <rust.CustomField>[];
    final rawCustomList = params['customFields'];
    if (rawCustomList is List) {
      var order = 0;
      for (final entry in rawCustomList) {
        if (entry is Map) {
          final cfName = (entry['name'] as String?)?.trim() ?? '';
          final cfVal = (entry['value'] as String?) ?? '';
          final cfType = (entry['fieldType'] as String?)?.trim() ?? 'text';
          if (cfName.isNotEmpty && cfVal.isNotEmpty) {
            incomingCustomFields.add(
              rust.CustomField(
                name: cfName,
                value: cfVal,
                fieldType: cfType,
                sortOrder: order++,
              ),
            );
          }
        }
      }
    }

    final isCard = recordTypeStr == 'card';
    final isIdentity = recordTypeStr == 'identity';
    final isAuthenticator =
        recordTypeStr == 'authenticator' &&
        username.isEmpty &&
        password.isEmpty;
    final recordType = isCard
        ? rust.RecordType.card
        : (isIdentity
              ? rust.RecordType.identity
              : (isAuthenticator
                    ? rust.RecordType.authenticator
                    : rust.RecordType.login));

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
            extendedAddress: _trimmedOrEmpty(
              params['extendedAddress'] as String?,
            ),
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
      final effectiveTotp =
          normalizedTotp ?? existing.login?.totp ?? existing.totpSecret;
      final updatedLogin = (!isCard && !isIdentity)
          ? rust.LoginData(
              username: username.isNotEmpty
                  ? username
                  : (existing.login?.username ?? existing.username),
              password: password.isNotEmpty
                  ? password
                  : (existing.login?.password ?? existing.password),
              totp: effectiveTotp,
              uris: existing.login?.uris.isNotEmpty == true
                  ? existing.login!.uris
                  : uris,
              secondPassword: existing.login?.secondPassword,
            )
          : existing.login;

      final mergedCustomFields = List<rust.CustomField>.from(
        existing.customFields,
      );
      for (final inc in incomingCustomFields) {
        final idx = mergedCustomFields.indexWhere(
          (e) => e.name.toLowerCase() == inc.name.toLowerCase(),
        );
        if (idx >= 0) {
          mergedCustomFields[idx] = rust.CustomField(
            name: mergedCustomFields[idx].name,
            value: inc.value,
            fieldType: inc.fieldType,
            section: mergedCustomFields[idx].section,
            sortOrder: mergedCustomFields[idx].sortOrder,
          );
        } else {
          mergedCustomFields.add(
            rust.CustomField(
              name: inc.name,
              value: inc.value,
              fieldType: inc.fieldType,
              sortOrder: mergedCustomFields.length,
            ),
          );
        }
      }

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
        totpSecret: effectiveTotp,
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
        customFields: mergedCustomFields,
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

    final effectiveUsername = username.isNotEmpty
        ? username
        : (totpAccount ?? '');
    final defaultTitle = isCard
        ? (cardNumber.length >= 4
              ? 'Card •••• ${cardNumber.substring(cardNumber.length - 4)}'
              : 'Saved Card')
        : (isIdentity
              ? (_nonEmptyOrNull(params['fullName'] as String?) ??
                    (identityEmail.isNotEmpty ? identityEmail : null) ??
                    'Saved Identity')
              : (totpIssuer ?? domain ?? effectiveUrl ?? 'Saved Login'));

    final loginData = (!isCard && !isIdentity)
        ? rust.LoginData(
            username: effectiveUsername,
            password: password,
            totp: normalizedTotp,
            uris: uris,
          )
        : null;

    final record = rust.NewRecord(
      title: (title != null && title.isNotEmpty) ? title : defaultTitle,
      username: effectiveUsername,
      password: password,
      url: effectiveUrl,
      totpSecret: normalizedTotp,
      uris: uris,
      recordType: recordType,
      login: loginData,
      card: cardData,
      identity: identityData,
      customFields: incomingCustomFields,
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
        .where(
          (item) =>
              const {
                'login',
                'authenticator',
                'card',
                'identity',
              }.contains(item.recordType) &&
              (includeArchived || !item.archived),
        )
        .map(_projectItem)
        .toList();

    return _ok(id, {'credentials': filtered});
  }

  static Map<String, dynamic>? _validatePasskeyOriginAndRpId(
    String id, {
    required String? origin,
    String? rpId,
    String? requestJson,
  }) {
    String? effectiveRpId = rpId?.trim().toLowerCase();
    if (effectiveRpId != null && effectiveRpId.endsWith('.')) {
      effectiveRpId = effectiveRpId.replaceAll(RegExp(r'\.+$'), '');
    }

    if (requestJson != null && requestJson.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(requestJson);
        if (decoded is Map) {
          final pk = decoded['publicKey'] is Map
              ? decoded['publicKey'] as Map
              : decoded;
          final rp = pk['rp'];
          final jsonRpId = (rp is Map ? rp['id'] : null) ?? pk['rpId'];
          if (jsonRpId is String && jsonRpId.trim().isNotEmpty) {
            final cleanJsonRp = jsonRpId.trim().toLowerCase().replaceAll(
              RegExp(r'\.+$'),
              '',
            );
            if (effectiveRpId != null &&
                effectiveRpId.isNotEmpty &&
                effectiveRpId != cleanJsonRp) {
              return _err(
                id,
                'RPID_MISMATCH',
                'Mismatched RP ID in passkey request.',
              );
            }
            effectiveRpId = cleanJsonRp;
          }
        }
      } catch (_) {}
    }

    if (effectiveRpId != null && effectiveRpId.isNotEmpty) {
      if (_registrableDomain(effectiveRpId).isEmpty) {
        return _err(
          id,
          'RPID_MISMATCH',
          'RP ID "$effectiveRpId" is a public suffix or invalid domain.',
        );
      }
    }

    if (origin != null && origin.trim().isNotEmpty) {
      final parsed = Uri.tryParse(origin.trim());
      final host = (parsed?.host ?? '').toLowerCase().replaceAll(
        RegExp(r'\.+$'),
        '',
      );
      final isLocal =
          host == 'localhost' || host == '127.0.0.1' || host == '::1';
      if (parsed == null ||
          host.isEmpty ||
          (parsed.scheme != 'https' && !(parsed.scheme == 'http' && isLocal))) {
        return _err(
          id,
          'INSECURE_ORIGIN',
          'Passkey ceremonies require an HTTPS or localhost origin.',
        );
      }
      if (effectiveRpId != null && effectiveRpId.isNotEmpty) {
        final matches =
            host == effectiveRpId || host.endsWith('.$effectiveRpId');
        if (!matches) {
          return _err(
            id,
            'RPID_MISMATCH',
            'Origin "$origin" is not authorized for RP ID "$effectiveRpId".',
          );
        }
      }
    }

    return null;
  }

  static Future<Map<String, dynamic>> _handleDiscoverPasskeys(
    String id,
    Map<String, dynamic> params,
  ) async {
    if (!VaultService.instance.isUnlocked()) {
      return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
    }

    final rpId = (params['rpId'] as String?)?.trim() ?? '';
    final origin = (params['origin'] as String?)?.trim() ?? '';
    if (rpId.isEmpty || origin.isEmpty) {
      return _err(id, 'INVALID_PARAMS', 'Missing rpId or origin.');
    }
    final validationErr = _validatePasskeyOriginAndRpId(
      id,
      origin: origin,
      rpId: rpId,
    );
    if (validationErr != null) return validationErr;

    final includeParentDomains = params['includeParentDomains'] == true;
    final cleanRpId = rpId.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
    final candidateRpIds = <String>[cleanRpId];
    if (includeParentDomains) {
      final regDomain = _registrableDomain(cleanRpId);
      if (regDomain.isNotEmpty) {
        var current = cleanRpId;
        while (current != regDomain) {
          final dot = current.indexOf('.');
          if (dot < 0) break;
          current = current.substring(dot + 1);
          if (_registrableDomain(current).isEmpty) break;
          candidateRpIds.add(current);
        }
      }
    }

    final seenCredentialIds = <String>{};
    final list = <Map<String, dynamic>>[];
    for (final candidate in candidateRpIds) {
      final passkeys = await VaultService.instance.discoverPasskeys(candidate);
      for (final p in passkeys) {
        if (!seenCredentialIds.add(p.credentialId)) continue;
        list.add({
          'credentialId': p.credentialId,
          'rpId': p.rpId,
          'rpName': p.rpName,
          'userName': p.userName,
          'userDisplayName': p.userDisplayName,
          'recordUuid': p.recordUuid,
        });
      }
    }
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
    final validationErr = _validatePasskeyOriginAndRpId(
      id,
      origin: origin,
      requestJson: requestJson,
    );
    if (validationErr != null) return validationErr;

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
      return _err(
        id,
        'INVALID_PARAMS',
        'Missing passkey assertion parameters.',
      );
    }
    final validationErr = _validatePasskeyOriginAndRpId(
      id,
      origin: origin,
      requestJson: requestJson,
    );
    if (validationErr != null) return validationErr;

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
      'recordType': item.recordType,
      'cardBrand': item.cardBrand ?? '',
      'domain': _extractHost(item.primaryUri ?? item.url) ?? '',
      'hasTotp': item.hasTotp,
      'favorite': item.favorite,
    };
  }

  static const Set<String> _multiPartPublicSuffixes = {
    'co.uk',
    'org.uk',
    'ac.uk',
    'gov.uk',
    'me.uk',
    'net.uk',
    'com.au',
    'net.au',
    'org.au',
    'edu.au',
    'gov.au',
    'co.jp',
    'ne.jp',
    'or.jp',
    'ac.jp',
    'go.jp',
    'co.nz',
    'org.nz',
    'net.nz',
    'govt.nz',
    'co.za',
    'org.za',
    'gov.za',
    'com.br',
    'org.br',
    'gov.br',
    'com.sg',
    'edu.sg',
    'gov.sg',
    'co.rw',
    'gov.rw',
    'ac.rw',
    'org.rw',
    'co.ke',
    'or.ke',
    'go.ke',
    'co.in',
    'net.in',
    'org.in',
    'gov.in',
    'com.mx',
    'org.mx',
    'gob.mx',
    'com.cn',
    'net.cn',
    'org.cn',
    'gov.cn',
    'com.hk',
    'org.hk',
    'edu.hk',
    'gov.hk',
    'com.tw',
    'org.tw',
    'edu.tw',
    'gov.tw',
  };

  static String? _extractHost(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final trimmed = raw.trim().toLowerCase();
    final parsed = Uri.tryParse(
      trimmed.contains('://') ? trimmed : 'https://$trimmed',
    );
    var host = parsed?.host ?? '';
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    if (host.startsWith('www.') && host.length > 4) {
      host = host.substring(4);
    }
    if (host.isEmpty) return null;
    return host;
  }

  static bool _isIPv4(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return false;
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return false;
    }
    return true;
  }

  static String _registrableDomain(String normalizedHost) {
    if (normalizedHost.isEmpty) return '';
    if (_isIPv4(normalizedHost) || normalizedHost == 'localhost') {
      return normalizedHost;
    }
    final labels = normalizedHost.split('.');
    if (labels.length < 2) return '';
    final lastTwo = '${labels[labels.length - 2]}.${labels[labels.length - 1]}';
    if (_multiPartPublicSuffixes.contains(lastTwo)) {
      if (labels.length < 3) return '';
      return '${labels[labels.length - 3]}.$lastTwo';
    }
    return lastTwo;
  }

  static bool _hostsMatch(String requestRawHost, String recordRawHost) {
    final reqHost = _extractHost(requestRawHost) ?? '';
    final recHost = _extractHost(recordRawHost) ?? '';
    if (reqHost.isEmpty || recHost.isEmpty) return false;
    if (reqHost == recHost) return true;
    if (_isIPv4(reqHost) || _isIPv4(recHost)) return false;

    final reqEtld1 = _registrableDomain(reqHost);
    final recEtld1 = _registrableDomain(recHost);
    if (reqEtld1.isEmpty || reqEtld1 != recEtld1) return false;

    final reqValid = reqHost == reqEtld1 || reqHost.endsWith('.$reqEtld1');
    final recValid = recHost == recEtld1 || recHost.endsWith('.$recEtld1');
    return reqValid && recValid;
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
      return _err(
        id,
        'TIMESTAMP_EXPIRED',
        'Request timestamp outside 5-minute window.',
      );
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
    final expected = hmac
        .convert(utf8.encode(canonical))
        .toString()
        .toLowerCase();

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
    'error': {'code': code, 'message': message},
    'timestamp': DateTime.now().millisecondsSinceEpoch,
  };
}
