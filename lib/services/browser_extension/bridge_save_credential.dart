part of '../browser_extension_bridge.dart';

// Browser extension bridge: saving a captured login, generating a password
// and vault metadata.

Future<Map<String, dynamic>> _handleSaveCredential(
  String id,
  Map<String, dynamic> params,
) async {
  if (!VaultService.instance.isUnlocked()) {
    return _err(id, 'VAULT_LOCKED', 'Vault is locked.');
  }

  final existingId = (params['existingId'] as String?)?.trim();
  final requestedFolderUuid = (params['folderUuid'] as String?)?.trim();
  final editedTitle = params['editedTitle'] == true;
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
      recordTypeStr == 'authenticator' && username.isEmpty && password.isEmpty;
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
      title: (editedTitle && title != null && title.isNotEmpty)
          ? title
          : existing.title,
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
      environment: existing.environment,
      passkey: existing.passkey,
      customFields: mergedCustomFields,
      securityQuestions: existing.securityQuestions,
      passwordHistory: existing.passwordHistory,
      linkedRecords: existing.linkedRecords,
      favorite: existing.favorite,
      archived: existing.archived,
      attachments: existing.attachments,
      folderUuid:
          (requestedFolderUuid != null && requestedFolderUuid.isNotEmpty)
          ? requestedFolderUuid
          : existing.folderUuid,
      trashedAt: existing.trashedAt,
    );

    await VaultService.instance.updateRecord(updated);
    await BrowserExtensionBridge.syncMenuBarItems();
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
    folderUuid: (requestedFolderUuid != null && requestedFolderUuid.isNotEmpty)
        ? requestedFolderUuid
        : null,
  );

  final newUuid = await VaultService.instance.addRecord(record);
  await BrowserExtensionBridge.syncMenuBarItems();
  return _ok(id, {'id': newUuid, 'updated': false});
}

Future<Map<String, dynamic>> _handleGeneratePassword(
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

Future<Map<String, dynamic>> _handleGetVaultMetadata(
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

  final folders = await VaultService.instance.listFolders();
  final projectedFolders = folders
      .map((f) => {'uuid': f.uuid, 'name': f.name})
      .toList();

  return _ok(id, {'credentials': filtered, 'folders': projectedFolders});
}
