part of '../vault_service.dart';

// RustVaultService: mirroring credential identities to macOS AutoFill.

mixin _RustVaultMacAutofill on VaultService, _RustVaultSessionState {
  Timer? _macAutofillDebounceTimer;
  bool _macAutofillSyncRunning = false;
  bool _macAutofillSyncPending = false;

  void _scheduleMacAutofillSync() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    _macAutofillDebounceTimer?.cancel();
    _macAutofillDebounceTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_runCoalescedMacAutofillSync());
    });
  }

  Future<void> _runCoalescedMacAutofillSync() async {
    if (_macAutofillSyncRunning) {
      _macAutofillSyncPending = true;
      return;
    }
    _macAutofillSyncRunning = true;
    try {
      do {
        _macAutofillSyncPending = false;
        await syncMacAutofill();
      } while (_macAutofillSyncPending && _isUnlocked);
    } finally {
      _macAutofillSyncRunning = false;
    }
  }

  bool _followingBlocklist = false;

  @override
  Future<void> syncMacAutofill() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    // A site blocked or unblocked later leaves or rejoins AutoFill at once.
    if (!_followingBlocklist) {
      _followingBlocklist = true;
      SettingsStore.captureBlacklistChanges.addListener(() {
        if (_isUnlocked) _scheduleMacAutofillSync();
      });
    }
    try {
      // Register on-demand single-record password, TOTP & Passkey resolvers (never bulk-decrypted)
      AutofillPlatformService.instance.registerOnDemandPasswordHandler(
        (String uuid) async {
          if (!_isUnlocked) return null;
          List<int>? pwBytes;
          try {
            pwBytes = await fillRecordPassword(uuid);
            return utf8.decode(pwBytes, allowMalformed: true);
          } catch (_) {
            return null;
          } finally {
            if (pwBytes != null) {
              for (var i = 0; i < pwBytes.length; i++) {
                pwBytes[i] = 0;
              }
            }
          }
        },
        totpHandler: (String uuid) async {
          if (!_isUnlocked) return null;
          try {
            final record = await getRecord(uuid);
            final secret = record.totpSecret;
            if (secret == null || secret.trim().isEmpty) return null;
            final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
            final code = await TotpService.instance.generate(secret, nowSec);
            return code.code;
          } catch (_) {
            return null;
          }
        },
        totpBatchHandler: (List<String> uuids) async {
          if (!_isUnlocked) return null;
          final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          final out = <String, dynamic>{};
          for (final uuid in uuids) {
            try {
              final record = await getRecord(uuid);
              final secret = record.totpSecret;
              if (secret == null || secret.trim().isEmpty) continue;
              final code = await TotpService.instance.generate(secret, nowSec);
              if (!code.valid) continue;
              out[uuid] = {
                'code': code.code,
                'period': code.period <= 0 ? 30 : code.period,
                'remaining': code.remaining,
              };
            } catch (_) {}
          }
          return out;
        },
        createRecordHandler: (Map<String, dynamic> args) async {
          if (!_isUnlocked) {
            return {'ok': false, 'error': 'Vault is locked'};
          }
          try {
            final typeStr = (args['recordType'] as String?) ?? 'login';
            final title = ((args['title'] as String?) ?? '').trim();
            final username = ((args['username'] as String?) ?? '').trim();
            final password = (args['password'] as String?) ?? '';
            final urlRaw = ((args['url'] as String?) ?? '').trim();
            final notesRaw = ((args['notes'] as String?) ?? '').trim();
            final folders = await listFolders();
            final folderUuid = folders.isNotEmpty ? folders.first.uuid : null;

            final url = urlRaw.isEmpty
                ? null
                : (urlRaw.contains('://') ? urlRaw : 'https://$urlRaw');
            final uris = url == null
                ? const <rust.RecordUri>[]
                : [rust.RecordUri(uri: url, matchMode: 'domain', pattern: '')];

            final rust.RecordType recordType;
            rust.LoginData? loginData;
            rust.CardData? cardData;
            rust.SecureNoteData? noteData;
            String effectiveTitle = title;
            String effectiveUsername = username;
            String effectivePassword = password;

            switch (typeStr) {
              case 'card':
                recordType = rust.RecordType.card;
                effectiveTitle = title.isEmpty ? 'Payment Card' : title;
                cardData = rust.CardData(
                  cardholderName: username,
                  number: password,
                  code: '',
                );
                effectiveUsername = username;
                effectivePassword = '';
                break;
              case 'secure_note':
                recordType = rust.RecordType.secureNote;
                effectiveTitle = title.isEmpty ? 'Secure Note' : title;
                noteData = rust.SecureNoteData(
                  body: notesRaw.isEmpty ? password : notesRaw,
                  format: 'plaintext',
                );
                effectiveUsername = '';
                effectivePassword = '';
                break;
              default:
                recordType = rust.RecordType.login;
                effectiveTitle = title.isEmpty
                    ? (urlRaw.isNotEmpty ? urlRaw : 'Login')
                    : title;
                loginData = rust.LoginData(
                  username: username,
                  password: password,
                  uris: uris,
                );
            }

            final uuid = await addRecord(
              rust.NewRecord(
                title: effectiveTitle,
                username: effectiveUsername,
                password: effectivePassword,
                url: url,
                uris: uris,
                notes: notesRaw.isEmpty ? null : notesRaw,
                recordType: recordType,
                login: loginData,
                card: cardData,
                secureNote: noteData,
                folderUuid: folderUuid,
              ),
            );
            return {'ok': true, 'uuid': uuid};
          } catch (e) {
            return {'ok': false, 'error': e.toString()};
          }
        },
        passkeyRegisterHandler:
            ({
              required String rpId,
              required String userName,
              required String userHandleB64u,
              required String clientDataHashB64u,
              String? recordUuid,
            }) async {
              if (!_isUnlocked) return null;
              try {
                final cleanRpId = _extractCleanHost(rpId, fallbackTitle: rpId);
                if (cleanRpId.isEmpty) return null;
                final effectiveUserHandle = userHandleB64u.isNotEmpty
                    ? userHandleB64u
                    : base64Url
                          .encode(utf8.encode(userName))
                          .replaceAll('=', '');
                final creationOptions = jsonEncode({
                  'rp': {'id': cleanRpId, 'name': cleanRpId},
                  'user': {
                    'id': effectiveUserHandle,
                    'name': userName,
                    'displayName': userName,
                  },
                  'challenge': clientDataHashB64u,
                  'pubKeyCredParams': [
                    {'type': 'public-key', 'alg': -7},
                  ],
                  'authenticatorSelection': {
                    'residentKey': 'required',
                    'userVerification': 'preferred',
                  },
                  'userVerified': true,
                });
                final result = await registerPasskey(
                  origin: 'https://$cleanRpId',
                  creationOptionsJson: creationOptions,
                  recordUuid: (recordUuid != null && recordUuid.isNotEmpty)
                      ? recordUuid
                      : null,
                );
                unawaited(syncMacAutofill());
                return result.responseJson;
              } catch (e) {
                debugPrint(
                  '[VaultService] macOS passkey registration error: $e',
                );
                return null;
              }
            },
        passkeyAssertionHandler:
            ({
              required String rpId,
              required String credentialIdB64u,
              required String clientDataHashB64u,
            }) async {
              if (!_isUnlocked) return null;
              try {
                final cleanRpId = _extractCleanHost(rpId, fallbackTitle: rpId);
                if (cleanRpId.isEmpty || credentialIdB64u.isEmpty) return null;
                final paddedHash = clientDataHashB64u.padRight(
                  (clientDataHashB64u.length + 3) & ~3,
                  '=',
                );
                final clientDataHashBytes = Uint8List.fromList(
                  base64Url.decode(paddedHash),
                );
                final assertionOptions = jsonEncode({
                  'rpId': cleanRpId,
                  'challenge': clientDataHashB64u,
                  'allowCredentials': [
                    {'type': 'public-key', 'id': credentialIdB64u},
                  ],
                  'userVerification': 'preferred',
                  'userVerified': true,
                });
                final result = await authenticatePasskey(
                  origin: 'https://$cleanRpId',
                  assertionOptionsJson: assertionOptions,
                  credentialId: credentialIdB64u,
                  clientDataHash: clientDataHashBytes,
                );
                return result.responseJson;
              } catch (e) {
                debugPrint('[VaultService] macOS passkey assertion error: $e');
                return null;
              }
            },
      );

      // O(1) FFI projection: read non-sensitive summary metadata only
      final records = await listRecords();
      final syncList = <Map<String, dynamic>>[];
      final candidateDomains = <String>{};
      final favByUuid = <String, bool>{};

      for (final rec in records) {
        if (rec.archived) continue;
        favByUuid[rec.uuid] = rec.favorite;
        final cleanHost = _extractCleanHost(
          rec.primaryUri,
          fallbackTitle: rec.title,
        );
        if (cleanHost.isNotEmpty) {
          candidateDomains.add(cleanHost);
        }
        final isMenuBarType =
            rec.recordType == 'login' ||
            rec.recordType == 'authenticator' ||
            rec.recordType == 'passkey' ||
            rec.recordType == 'card';
        if (!isMenuBarType) continue;

        syncList.add({
          'uuid': rec.uuid,
          'title': formatRecordTitle(rec.title),
          'username': rec.recordType == 'card'
              ? (rec.cardBrand ?? 'Payment card')
              : rec.username,
          'domain': cleanHost,
          // Blocked sites stay in the menu bar but are kept out of AutoFill.
          'autofill': !SettingsStore.isDomainBlacklisted(cleanHost),
          'favorite': rec.favorite,
          'hasTotp': rec.hasTotp || rec.recordType == 'authenticator',
          'isPasskey': rec.recordType == 'passkey',
          'hasPasskey':
              rec.recordType == 'passkey' || rec.tags.contains('passkey'),
          'recordType': rec.recordType,
          'cardBrand': rec.cardBrand ?? '',
        });
      }

      // Discover non-sensitive passkey projections (private keys never leave Rust)
      final seenPasskeyIds = <String>{};
      final domainList = candidateDomains.toList(growable: false);
      const batchSize = 16;
      for (var i = 0; i < domainList.length; i += batchSize) {
        final batch = domainList.sublist(
          i,
          (i + batchSize) > domainList.length
              ? domainList.length
              : i + batchSize,
        );
        final results = await Future.wait(
          batch.map((domain) async {
            try {
              return await discoverPasskeys(domain);
            } catch (_) {
              return const <rust.PasskeyDescriptor>[];
            }
          }),
        );
        for (final passkeys in results) {
          for (final pk in passkeys) {
            if (!seenPasskeyIds.add(pk.credentialId)) continue;
            final displayUser =
                (pk.userName != null && pk.userName!.trim().isNotEmpty)
                ? pk.userName!.trim()
                : ((pk.userDisplayName != null &&
                          pk.userDisplayName!.trim().isNotEmpty)
                      ? pk.userDisplayName!.trim()
                      : pk.title);
            final userHandleB64u = base64Url
                .encode(
                  utf8.encode(
                    displayUser.isNotEmpty ? displayUser : pk.recordUuid,
                  ),
                )
                .replaceAll('=', '');
            syncList.add({
              'uuid': pk.recordUuid,
              'title': pk.title,
              'username': displayUser,
              'domain': pk.rpId.toLowerCase(),
              'autofill': !SettingsStore.isDomainBlacklisted(pk.rpId),
              'favorite': favByUuid[pk.recordUuid] ?? false,
              'hasTotp': false,
              'isPasskey': true,
              'credentialId': pk.credentialId,
              'rpId': pk.rpId.toLowerCase(),
              'userHandleB64u': userHandleB64u,
            });
          }
        }
      }

      await AutofillPlatformService.instance.syncCredentialIdentities(syncList);
    } catch (e) {
      debugPrint('[VaultService] macOS AutoFill sync error: $e');
    }
  }
}

/// Extracts a normalized hostname from a URL or domain string without scheme/port.
String _extractCleanHost(String? rawUrl, {required String fallbackTitle}) {
  final candidate = (rawUrl != null && rawUrl.trim().isNotEmpty)
      ? rawUrl.trim()
      : fallbackTitle.trim();
  if (candidate.isEmpty) return '';

  final withScheme = candidate.contains('://')
      ? candidate
      : 'https://$candidate';
  final parsed = Uri.tryParse(withScheme);
  var host = (parsed?.host.isNotEmpty == true ? parsed!.host : candidate)
      .trim()
      .toLowerCase();
  if (host.startsWith('www.') && host.length > 4) {
    host = host.substring(4);
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  // Reject fallback titles that contain spaces or aren't valid hostnames
  if (host.contains(' ') || !host.contains('.')) {
    return '';
  }
  return host;
}
