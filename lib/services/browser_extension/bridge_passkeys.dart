part of '../browser_extension_bridge.dart';

// Browser extension bridge: passkey origin / RP ID validation and the
// discover, register and authenticate ceremonies.

Map<String, dynamic>? _validatePasskeyOriginAndRpId(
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
    final isLocal = host == 'localhost' || host == '127.0.0.1' || host == '::1';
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
      final matches = host == effectiveRpId || host.endsWith('.$effectiveRpId');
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

Future<Map<String, dynamic>> _handleDiscoverPasskeys(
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

Future<Map<String, dynamic>> _handleRegisterPasskey(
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

  final rawRecordUuid = (params['recordUuid'] as String?)?.trim();
  final recordUuid = (rawRecordUuid != null && rawRecordUuid.isNotEmpty)
      ? rawRecordUuid
      : null;

  String? folderUuid;
  if (recordUuid == null) {
    final folders = await VaultService.instance.listFolders();
    folderUuid = folders.isNotEmpty ? folders.first.uuid : null;
    folderUuid ??= await VaultService.instance.addFolder(name: 'Personal');
  }

  var effectiveRequestJson = requestJson;
  try {
    final decoded = jsonDecode(effectiveRequestJson);
    if (decoded is Map<String, dynamic>) {
      final host =
          Uri.tryParse(origin)?.host
              .toLowerCase()
              .replaceAll(RegExp(r'\.+$'), '') ??
          '';
      final target = decoded['publicKey'] is Map<String, dynamic>
          ? decoded['publicKey'] as Map<String, dynamic>
          : decoded;
      target['userVerified'] = true;
      decoded['userVerified'] = true;
      if (host.isNotEmpty) {
        final rp = target['rp'];
        if (rp is Map<String, dynamic>) {
          final existingId = (rp['id'] as String?)?.trim() ?? '';
          if (existingId.isEmpty) rp['id'] = host;
        } else {
          target['rp'] = <String, dynamic>{'id': host};
        }
      }
      effectiveRequestJson = jsonEncode(decoded);
    }
  } catch (_) {}

  final result = await VaultService.instance.registerPasskey(
    origin: origin,
    creationOptionsJson: effectiveRequestJson,
    recordUuid: recordUuid,
    folderUuid: folderUuid,
  );
  await BrowserExtensionBridge.syncMenuBarItems();
  BrowserExtensionBridge.notifyRecordsChanged();
  return _ok(id, {
    'recordUuid': result.recordUuid,
    'registrationResponseJson': result.responseJson,
  });
}

Future<Map<String, dynamic>> _handleAuthenticatePasskey(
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
      final host =
          Uri.tryParse(origin)?.host
              .toLowerCase()
              .replaceAll(RegExp(r'\.+$'), '') ??
          '';
      final target = decoded['publicKey'] is Map<String, dynamic>
          ? decoded['publicKey'] as Map<String, dynamic>
          : decoded;
      target['userVerified'] = true;
      decoded['userVerified'] = true;
      if (host.isNotEmpty) {
        final existingRpId = (target['rpId'] as String?)?.trim() ?? '';
        if (existingRpId.isEmpty) target['rpId'] = host;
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
