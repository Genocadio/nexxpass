import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypt;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/constants/settings_store.dart';
import '../core/rust_api.dart' as rust;
import '../features/biometric/biometric_unlock_service.dart';
import '../features/vault/providers/vault_provider.dart'
    show defaultFolderUuid, formatRecordTitle;
import 'platform_service.dart';
import 'totp_service.dart';
import 'usage_service.dart';
import 'vault_service.dart';

part 'browser_extension/bridge_ipc_crypto.dart';
part 'browser_extension/bridge_matching.dart';
part 'browser_extension/bridge_credentials.dart';
part 'browser_extension/bridge_save_credential.dart';
part 'browser_extension/bridge_passkeys.dart';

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

  static VoidCallback? _onRecordsChanged;

  static const MethodChannel _autofillHostChannel = MethodChannel(
    'com.nexxserve.nexxpass/autofill_host',
  );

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
  static void init({
    VoidCallback? onUnlocked,
    VoidCallback? onLocked,
    VoidCallback? onRecordsChanged,
  }) {
    if (onUnlocked != null) {
      _onUnlocked = onUnlocked;
    }
    if (onLocked != null) {
      _onLocked = onLocked;
    }
    if (onRecordsChanged != null) {
      _onRecordsChanged = onRecordsChanged;
    }
    if (_initialized || kIsWeb || !Platform.isMacOS) return;
    _initialized = true;
    PlatformService.setBrowserExtensionRequestHandler(handleRequest);
    PlatformService.setMenuBarUnlockHandler(handleMenuBarUnlock);
    PlatformService.setRevokeBrowserExtensionSessionHandler(revokeSession);
  }

  /// Notifies the open Flutter UI that a record was added or updated from the
  /// browser extension or menu bar so lists refresh immediately.
  static void notifyRecordsChanged() {
    _onRecordsChanged?.call();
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

        case 'blockSite':
          return await finalize(await _handleBlockSite(id, params));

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
}
