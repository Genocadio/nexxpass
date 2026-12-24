import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypt;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/constants/settings_store.dart';
import '../core/rust/api/core.dart' as rust;
import '../features/biometric/biometric_unlock_service.dart';
import '../features/vault/providers/vault_provider.dart' show formatRecordTitle;
import 'platform_service.dart';
import 'totp_service.dart';
import 'usage_service.dart';
import 'vault_service.dart';

/// Per-browser isolated session state so Chrome, Firefox, Brave, etc.
/// can operate concurrently without pairing-key or nonce collisions.
class _BrowserSession {
  String? sessionKey;
  String? pairedClientKeyHash;
  crypt.SecretKey? ipcAesKey;
  final Map<String, int> seenNonces = <String, int>{};
}

/// Bridges native messaging requests from the browser extension
/// (`onBrowserExtensionRequest` on `com.nexxserve.nexxpass/platform`)
/// to [VaultService] and [TotpService].
class BrowserExtensionBridge {
  BrowserExtensionBridge._();

  static final Map<String, _BrowserSession> _sessions =
      <String, _BrowserSession>{};
  static bool _initialized = false;
  static VoidCallback? _onUnlocked;
  static VoidCallback? _onLocked;
  static const int _replayWindowMs = 5 * 60 * 1000;
  static const MethodChannel _autofillHostChannel = MethodChannel(
    'com.nexxserve.nexxpass/autofill_host',
  );
  static final crypt.X25519 _ecdh = crypt.X25519();
  static final crypt.Hkdf _hkdf = crypt.Hkdf(
    hmac: crypt.Hmac.sha256(),
    outputLength: 32,
  );
  static final crypt.AesGcm _aesGcm = crypt.AesGcm.with256bits();
  static final List<int> _ipcHkdfInfo = utf8.encode('nexxpass-ipc-v2');

  static const Set<String> _publicActions = {
    'ping',
    'handshake',
    'getVaultStatus',
    'unlockVault',
    'lockVault',
  };

  static _BrowserSession _sessionFor(String browserKey) {
    return _sessions.putIfAbsent(browserKey, _BrowserSession.new);
  }

  /// Clears active encrypted browser extension session keys and replay caches.
  /// Pass [browserKey] to revoke only that browser, or omit to revoke all.
  static void revokeSession([String? browserKey]) {
    final clean = browserKey?.trim().toLowerCase();
    if (clean != null && clean.isNotEmpty) {
      _sessions.remove(clean);
    } else {
      _sessions.clear();
    }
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
              'domain':
                  _extractHost(item.primaryUri ?? item.primaryUri) ??
                  item.title,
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
    final browserKey = ((request['_callerBrowser'] as String?) ?? 'default')
        .trim()
        .toLowerCase();
    final session = _sessionFor(browserKey.isEmpty ? 'default' : browserKey);
    final rawParams =
        (request['params'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    final encryptedParams = request['encryptedParams'] is Map
        ? (request['encryptedParams'] as Map).cast<String, dynamic>()
        : null;
    final wantsEncryptedResponse = encryptedParams != null;

    try {
      if (!VaultService.instance.isUnlocked()) {
        // Clear vault-unlock session keys across browsers while keeping
        // ephemeral IPC transport keys so encrypted unlockVault works smoothly.
        for (final s in _sessions.values) {
          s.sessionKey = null;
          s.seenNonces.clear();
        }
      }

      final requiresAuth =
          !_publicActions.contains(action) &&
          !(action == 'generatePassword' && session.sessionKey == null);
      if (requiresAuth) {
        final authError = _verifyRequest(id, request, session);
        if (authError != null) {
          return authError;
        }
      }

      Map<String, dynamic> params = rawParams;
      if (encryptedParams != null) {
        final aesKey = session.ipcAesKey;
        if (aesKey == null) {
          return _err(
            id,
            'HANDSHAKE_REQUIRED',
            'Ephemeral IPC encryption key missing. Re-run handshake.',
          );
        }
        try {
          final ts = (request['timestamp'] as num?)?.toInt() ?? 0;
          final nonce = (request['nonce'] as String?) ?? '';
          final aad = utf8.encode('$id|$action|$ts|$nonce');
          params = await _decryptIpcJson(aesKey, encryptedParams, aad);
        } catch (_) {
          session.ipcAesKey = null;
          return _err(
            id,
            'HANDSHAKE_REQUIRED',
            'Failed to decrypt IPC payload. Re-run handshake.',
          );
        }
      }

      Future<Map<String, dynamic>> finalize(Map<String, dynamic> resp) async {
        if (!wantsEncryptedResponse ||
            resp['success'] != true ||
            resp['data'] is! Map ||
            session.ipcAesKey == null) {
          return resp;
        }
        final aad = utf8.encode('$id|$action');
        final encData = await _encryptIpcJson(
          session.ipcAesKey!,
          (resp['data'] as Map).cast<String, dynamic>(),
          aad,
        );
        return {
          'version': resp['version'] ?? '1.0',
          'id': resp['id'] ?? id,
          'success': true,
          'encryptedData': encData,
          'timestamp':
              resp['timestamp'] ?? DateTime.now().millisecondsSinceEpoch,
        };
      }

      switch (action) {
        case 'ping':
          final unlocked = VaultService.instance.isUnlocked();
          return _ok(id, {
            'status': 'ready',
            'vaultStatus': unlocked ? 'unlocked' : 'locked',
          });

        case 'handshake':
          return await _handleHandshake(id, params, session);

        case 'getVaultStatus':
          final unlocked = VaultService.instance.isUnlocked();
          return _ok(id, {'status': unlocked ? 'unlocked' : 'locked'});

        case 'unlockVault':
          if (!VaultService.instance.isUnlocked()) {
            final rawPassword = params['masterPassword'] as String?;
            if (rawPassword != null && rawPassword.isNotEmpty) {
              final passwordBytes = Uint8List.fromList(
                utf8.encode(rawPassword),
              );
              try {
                await VaultService.instance.unlockVault(passwordBytes);
                _onUnlocked?.call();
                await PlatformService.setVaultUnlocked(true);
                await syncMenuBarItems();
              } catch (_) {
                return _err(
                  id,
                  'INVALID_PASSWORD',
                  'Incorrect master password.',
                );
              } finally {
                passwordBytes.fillRange(0, passwordBytes.length, 0);
              }
            } else {
              // Empty password triggers Touch ID first if enrolled; otherwise
              // opens the macOS Menu Bar popover (or main window if disabled).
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
          }
          session.sessionKey ??= _generateSessionKey();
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
          if (session.pairedClientKeyHash != null &&
              session.pairedClientKeyHash != keyHash) {
            return _err(
              id,
              'PAIRING_MISMATCH',
              'Client pairing key does not match the active paired session.',
            );
          }
          session.pairedClientKeyHash = keyHash;
          final sessionBytes = base64Decode(session.sessionKey!);
          final mask = sha256.convert(<int>[
            ...keyBytes,
            ...utf8.encode(pairingNonce),
          ]).bytes;
          final wrapped = Uint8List(sessionBytes.length);
          for (var i = 0; i < sessionBytes.length; i++) {
            wrapped[i] = sessionBytes[i] ^ mask[i % mask.length];
          }
          return await finalize(
            _ok(id, {
              'status': 'unlocked',
              'encryptedSessionKey': base64Encode(wrapped),
              'pairingNonce': pairingNonce,
            }),
          );

        case 'lockVault':
          revokeSession();
          try {
            await VaultService.instance.lockVault();
          } catch (_) {}
          await PlatformService.setVaultUnlocked(false);
          _onLocked?.call();
          return _ok(id, {'status': 'locked'});

        case 'searchCredentials':
          return await finalize(await _handleSearchCredentials(id, params));

        case 'fillCredential':
          return await finalize(await _handleFillCredential(id, params));

        case 'getTotpCode':
          return await finalize(await _handleGetTotpCode(id, params));

        case 'saveCredential':
          return await finalize(await _handleSaveCredential(id, params));

        case 'generatePassword':
          return await finalize(await _handleGeneratePassword(id, params));

        case 'getVaultMetadata':
          return await finalize(await _handleGetVaultMetadata(id, params));

        case 'discoverPasskeys':
          return await finalize(await _handleDiscoverPasskeys(id, params));

        case 'registerPasskey':
          return await finalize(await _handleRegisterPasskey(id, params));

        case 'authenticatePasskey':
          return await finalize(await _handleAuthenticatePasskey(id, params));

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
        // Login suggestions only list real logins. Authenticator-only records
        // are offered on 2FA forms (formKind: 'totp'), not on password forms.
        if (item.recordType != 'login') {
          return false;
        }
      }

      if (domain != null &&
          domain.isNotEmpty &&
          formKind != 'card' &&
          formKind != 'identity') {
        final itemHost = _extractHost(item.primaryUri ?? item.primaryUri);
        final hostMatches = itemHost != null && _hostsMatch(domain, itemHost);
        // Authenticator records added by hand often have no URL. On a 2FA form
        // they can still match by title.
        final titleMatches =
            formKind == 'totp' &&
            itemHost == null &&
            _titleMatchesDomain(item.title, domain);
        if (!hostMatches && !titleMatches) {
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

    // Best match first:
    //  1. an entry saved for this exact site before one for a parent domain;
    //  2. the one last used on this site (the account you usually pick here);
    //  3. used often and lately (usage score, fades by half each month);
    //  4. favourites, then the most recently changed, then by title.
    // Usage is this device's own (UsageService), never synced.
    final requestHost = domain == null ? null : _extractHost(domain);
    bool exactHost(rust.RecordListItem item) =>
        requestHost != null &&
        _extractHost(item.primaryUri ?? item.primaryUri) == requestHost;
    final usage = await UsageService.instance.stats();
    final now = UsageService.instance.clock();
    String? lastHere;
    if (requestHost != null) {
      DateTime? newest;
      for (final item in matches) {
        final u = usage[item.uuid];
        if (u == null || u.lastHost.isEmpty) continue;
        if (u.lastHost != requestHost &&
            !_hostsMatch(requestHost, u.lastHost)) {
          continue;
        }
        if (newest == null || u.lastUsedAt.isAfter(newest)) {
          newest = u.lastUsedAt;
          lastHere = item.uuid;
        }
      }
    }
    double score(rust.RecordListItem item) =>
        usage[item.uuid]?.scoreOn(now) ?? 0;
    matches.sort((a, b) {
      final ea = exactHost(a), eb = exactHost(b);
      if (ea != eb) return ea ? -1 : 1;
      final la = a.uuid == lastHere, lb = b.uuid == lastHere;
      if (la != lb) return la ? -1 : 1;
      final byUse = score(b).compareTo(score(a));
      if (byUse != 0) return byUse;
      if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
      final byRecent = b.updatedAt.compareTo(a.updatedAt);
      if (byRecent != 0) return byRecent;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });

    final selected = matches.take(limit.clamp(1, 100)).toList();
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final projected = <Map<String, dynamic>>[];

    for (final item in selected) {
      final entry = _projectItem(item);
      // An identity's list subtitle is its email, or its name when it has no
      // email. The extension shows one under the other ("ana@x.com · Ana
      // Silva"), so it gets both. Name and email only: phone and address are
      // read when the person picks the identity (fillCredential).
      if (item.recordType == 'identity' &&
          (formKind == 'identity' || formKind == 'any')) {
        try {
          final ident = (await VaultService.instance.getRecord(item.uuid))
              .identity;
          if (ident != null) {
            final parts = [
              ident.givenName,
              ident.familyName,
            ].map((p) => p.trim()).where((p) => p.isNotEmpty);
            final fullName = ident.fullName.trim().isNotEmpty
                ? ident.fullName.trim()
                : parts.join(' ');
            entry['fullName'] = fullName;
            entry['email'] = ident.email.trim();
          }
        } catch (_) {}
      }
      // Live 2FA codes are only attached on 2FA forms. Offering a code on a
      // username/password form is a false suggestion.
      if (item.hasTotp && (formKind == 'totp' || formKind == 'any')) {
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

    // A login is only released for the site asking for it. The extension's
    // background sends `unboundDomain` only for its own popup (copying an
    // entry on a page that has no site, e.g. a browser settings page); page
    // requests always carry the browser-reported site.
    final unboundDomain = params['unboundDomain'] == true;
    if (!isCard && !isIdentity && (domain == null || domain.isEmpty)) {
      if (!unboundDomain) {
        return _err(id, 'INVALID_PARAMS', 'Missing domain.');
      }
    } else if (!isCard && !isIdentity) {
      final candidateUris = <String>[
        if (record.url != null && record.url!.isNotEmpty) record.url!,
        ...record.uris.map((u) => u.uri),
        if (record.login != null) ...record.login!.uris.map((u) => u.uri),
      ];
      final allowed = candidateUris.any((raw) {
        final host = _extractHost(raw);
        return host != null && _hostsMatch(domain!, host);
      });
      if (!allowed) {
        return _err(
          id,
          'DOMAIN_MISMATCH',
          'Credential does not match domain $domain.',
        );
      }
    }

    // Released: this is a use (filled on a page, or copied from the popup).
    // Kept on this device only and never touches the record.
    unawaited(
      UsageService.instance.recordUse(
        record.uuid,
        host: (domain == null || domain.isEmpty) ? null : domain,
      ),
    );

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
      // Attaching a 2FA key must never change the saved account name or password.
      final preserveExistingIdentity = recordTypeStr == 'authenticator';
      final updatedLogin = (!isCard && !isIdentity)
          ? rust.LoginData(
              username: !preserveExistingIdentity && username.isNotEmpty
                  ? username
                  : (existing.login?.username ?? existing.username),
              password: !preserveExistingIdentity && password.isNotEmpty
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
        username:
            (!isCard &&
                !isIdentity &&
                !preserveExistingIdentity &&
                username.isNotEmpty)
            ? username
            : existing.username,
        password:
            (!isCard &&
                !isIdentity &&
                !preserveExistingIdentity &&
                password.isNotEmpty)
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
    unawaited(
      UsageService.instance.recordUse(
        result.recordUuid,
        host: Uri.tryParse(origin)?.host,
      ),
    );
    return _ok(id, {
      'recordUuid': result.recordUuid,
      'assertionResponseJson': result.responseJson,
    });
  }

  static String _schemeOf(String? raw) {
    final value = raw?.trim().toLowerCase() ?? '';
    if (value.startsWith('https://')) return 'https';
    if (value.startsWith('http://')) return 'http';
    return '';
  }

  static Map<String, dynamic> _projectItem(rust.RecordListItem item) {
    return {
      'id': item.uuid,
      'title': item.title,
      'username': item.username,
      'recordType': item.recordType,
      'cardBrand': item.cardBrand ?? '',
      'domain': _extractHost(item.primaryUri ?? item.primaryUri) ?? '',
      // Lets the extension warn before filling an https login into an http page.
      'scheme': _schemeOf(item.primaryUri ?? item.primaryUri),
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
    // Private suffixes where each subdomain is a separate site.
    'github.io',
    'gitlab.io',
    'appspot.com',
    'pages.dev',
    'netlify.app',
    'vercel.app',
    'vercel.sh',
    'now.sh',
    'herokuapp.com',
    'web.app',
    'firebaseapp.com',
    'blogspot.com',
    'azurewebsites.net',
    'cloudfront.net',
    's3.amazonaws.com',
    'wordpress.com',
    'tumblr.com',
    'surge.sh',
    'onrender.com',
    'fly.dev',
    'deno.dev',
    'workers.dev',
    'trycloudflare.com',
    'ngrok.io',
    'ngrok.app',
    'ngrok-free.app',
    'repl.co',
    'replit.app',
    'glitch.me',
    'railway.app',
    'render.com',
    'fly.io',
    'streamlit.app',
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

    // Asymmetric: a credential saved on a parent site covers its subdomains
    // (`example.com` -> `auth.example.com`), but a credential saved on one
    // subdomain never covers the root or a sibling.
    if (reqHost.endsWith('.$recHost')) return true;

    return false;
  }

  /// Title fallback for authenticator records that have no saved URL.
  static bool _titleMatchesDomain(String title, String domain) {
    final cleanTitle = title.trim().toLowerCase();
    if (cleanTitle.isEmpty) return false;
    final host = _extractHost(domain) ?? '';
    if (host.isEmpty) return false;
    final registrable = _registrableDomain(host);
    final label = (registrable.isNotEmpty ? registrable : host)
        .split('.')
        .first;
    if (label.length < 3) return false;
    if (cleanTitle == host || cleanTitle.contains(host)) return true;
    final words = cleanTitle
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.isNotEmpty)
        .toList();
    return words.contains(label);
  }

  /// Ephemeral X25519 ECDH + HKDF-SHA256 handshake for end-to-end AES-256-GCM
  /// encryption of all sensitive IPC payloads (passwords, masterPassword, TOTP).
  static Future<Map<String, dynamic>> _handleHandshake(
    String id,
    Map<String, dynamic> params,
    _BrowserSession session,
  ) async {
    final clientPubB64 = (params['clientPublicKey'] as String?)?.trim() ?? '';
    if (clientPubB64.isEmpty) {
      return _err(id, 'INVALID_PARAMS', 'Missing clientPublicKey.');
    }
    final Uint8List rawClientPub;
    try {
      rawClientPub = base64Decode(clientPubB64);
    } catch (_) {
      return _err(id, 'INVALID_PARAMS', 'Malformed clientPublicKey base64.');
    }
    if (rawClientPub.length != 32) {
      return _err(
        id,
        'INVALID_PARAMS',
        'clientPublicKey must be a 32-byte raw X25519 public key.',
      );
    }

    final clientPublicKey = crypt.SimplePublicKey(
      rawClientPub,
      type: crypt.KeyPairType.x25519,
    );

    final serverKeyPair = await _ecdh.newKeyPair();
    final serverPublicKey = await serverKeyPair.extractPublicKey();
    final sharedSecret = await _ecdh.sharedSecretKey(
      keyPair: serverKeyPair,
      remotePublicKey: clientPublicKey,
    );

    final rng = Random.secure();
    final saltBytes = List<int>.generate(16, (_) => rng.nextInt(256));
    final hkdfSalt = base64Encode(saltBytes);
    final aesKey = await _hkdf.deriveKey(
      secretKey: sharedSecret,
      nonce: saltBytes,
      info: _ipcHkdfInfo,
    );
    session.ipcAesKey = aesKey;

    return _ok(id, {
      'serverPublicKey': base64Encode(serverPublicKey.bytes),
      'hkdfSalt': hkdfSalt,
      'cipher': 'X25519-HKDF-SHA256-AES256GCM',
    });
  }

  static Future<Map<String, dynamic>> _encryptIpcJson(
    crypt.SecretKey key,
    Map<String, dynamic> data,
    List<int> aad,
  ) async {
    final rng = Random.secure();
    final iv = List<int>.generate(12, (_) => rng.nextInt(256));
    final plaintext = utf8.encode(jsonEncode(data));
    final box = await _aesGcm.encrypt(
      plaintext,
      secretKey: key,
      nonce: iv,
      aad: aad,
    );
    return {
      'iv': base64Encode(box.nonce),
      'ct': base64Encode(box.cipherText),
      'tag': base64Encode(box.mac.bytes),
    };
  }

  static Future<Map<String, dynamic>> _decryptIpcJson(
    crypt.SecretKey key,
    Map<String, dynamic> encrypted,
    List<int> aad,
  ) async {
    final iv = base64Decode((encrypted['iv'] as String?) ?? '');
    final ct = base64Decode((encrypted['ct'] as String?) ?? '');
    final tag = base64Decode((encrypted['tag'] as String?) ?? '');
    final box = crypt.SecretBox(ct, nonce: iv, mac: crypt.Mac(tag));
    final plaintext = await _aesGcm.decrypt(box, secretKey: key, aad: aad);
    final decoded = jsonDecode(utf8.decode(plaintext));
    if (decoded is Map) {
      return decoded.cast<String, dynamic>();
    }
    return const <String, dynamic>{};
  }

  static Map<String, dynamic>? _verifyRequest(
    String id,
    Map<String, dynamic> request,
    _BrowserSession session,
  ) {
    final keyB64 = session.sessionKey;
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
    session.seenNonces.removeWhere(
      (_, ts) => (nowMs - ts).abs() > _replayWindowMs,
    );
    if (session.seenNonces.containsKey(nonce)) {
      return _err(id, 'REPLAY_DETECTED', 'Duplicate request nonce.');
    }

    final signature = ((request['signature'] as String?) ?? '').toLowerCase();
    if (signature.isEmpty) {
      return _err(id, 'MISSING_SIGNATURE', 'Missing HMAC-SHA256 signature.');
    }

    final body = Map<String, dynamic>.from(request)
      ..remove('signature')
      ..remove('_callerBrowser');
    final canonical = _canonicalJson(body);
    final hmac = Hmac(sha256, base64Decode(keyB64));
    final expected = hmac
        .convert(utf8.encode(canonical))
        .toString()
        .toLowerCase();

    if (!_constantTimeEquals(signature, expected)) {
      return _err(id, 'INVALID_SIGNATURE', 'Invalid HMAC-SHA256 signature.');
    }

    session.seenNonces[nonce] = nowMs;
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
