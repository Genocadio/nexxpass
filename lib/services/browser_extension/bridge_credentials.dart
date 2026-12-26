part of '../browser_extension_bridge.dart';

// Browser extension bridge: searching, TOTP and filling credentials.

Future<Map<String, dynamic>> _handleSearchCredentials(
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
    if (item.archived || item.trashedAt != null) return false;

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
      final rawUri = item.primaryUri;
      final itemHost = _extractHost(rawUri);
      final hostMatches =
          rawUri != null && itemHost != null && _hostsMatch(domain, rawUri);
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
  //  1. exact host + exact port (`localhost:3000` before port-less `localhost`);
  //  2. direct site/subdomain match before related-domain sister sites;
  //  3. the one last used on this site (the account you usually pick here);
  //  4. used often and lately (usage score, fades by half each month);
  //  5. favourites, then the most recently changed, then by title.
  // Usage is this device's own (UsageService), never synced.
  final requestHost = domain == null ? null : _extractHost(domain);
  bool exactHostPort(rust.RecordListItem item) =>
      domain != null &&
      domain.isNotEmpty &&
      item.primaryUri != null &&
      _isExactHostAndPort(domain, item.primaryUri!);
  bool directMatch(rust.RecordListItem item) =>
      domain != null &&
      domain.isNotEmpty &&
      item.primaryUri != null &&
      _isDirectHostMatch(domain, item.primaryUri!);
  final usage = await UsageService.instance.stats();
  final now = UsageService.instance.clock();
  String? lastHere;
  if (requestHost != null) {
    DateTime? newest;
    for (final item in matches) {
      final u = usage[item.uuid];
      if (u == null || u.lastHost.isEmpty) continue;
      if (u.lastHost != requestHost && !_hostsMatch(requestHost, u.lastHost)) {
        continue;
      }
      if (newest == null || u.lastUsedAt.isAfter(newest)) {
        newest = u.lastUsedAt;
        lastHere = item.uuid;
      }
    }
  }
  double score(rust.RecordListItem item) => usage[item.uuid]?.scoreOn(now) ?? 0;
  matches.sort((a, b) {
    final ea = exactHostPort(a), eb = exactHostPort(b);
    if (ea != eb) return ea ? -1 : 1;
    final da = directMatch(a), db = directMatch(b);
    if (da != db) return da ? -1 : 1;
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

  // Reuse the macOS app's cached Watchtower / passwordHealth report (zero
  // plaintext password exposure) so the extension can render subtle weak /
  // reused amber hints inline.
  Set<String> weakIds = const <String>{};
  Set<String> reusedIds = const <String>{};
  if (selected.any((i) => i.recordType == 'login')) {
    try {
      final health = await VaultService.instance.passwordHealth();
      weakIds = health.weak.map((w) => w.uuid).toSet();
      reusedIds = health.reused
          .expand((g) => g.items.map((i) => i.uuid))
          .toSet();
    } catch (_) {}
  }

  final folderNamesByUuid = <String, String>{};
  try {
    for (final f in await VaultService.instance.listFolders()) {
      folderNamesByUuid[f.uuid] = f.name;
    }
  } catch (_) {}

  final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final projected = <Map<String, dynamic>>[];

  for (final item in selected) {
    final entry = _projectItem(item);
    final folderName = item.folderUuid == null
        ? null
        : folderNamesByUuid[item.folderUuid!];
    if (folderName != null && folderName.isNotEmpty) {
      entry['folderName'] = folderName;
    }
    if (domain != null &&
        domain.isNotEmpty &&
        item.primaryUri != null &&
        !_isDirectHostMatch(domain, item.primaryUri!)) {
      entry['relatedDomain'] = true;
    }
    if (item.recordType == 'login') {
      final alerts = <String>[
        if (weakIds.contains(item.uuid)) 'weak',
        if (reusedIds.contains(item.uuid)) 'reused',
      ];
      if (alerts.isNotEmpty) {
        entry['securityAlerts'] = alerts;
      }
    }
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

Future<Map<String, dynamic>> _handleGetTotpCode(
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
  final generated = await TotpService.instance.generate(totpSecret, nowSeconds);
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

Future<Map<String, dynamic>> _handleFillCredential(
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
  // A blocked site is filled nothing, whatever the page asks for: search
  // already hides its matches, and this closes the direct request.
  if (SettingsStore.isDomainBlacklisted(domain)) {
    return _err(id, 'SITE_BLOCKED', 'NexxPass is blocked on this site.');
  }

  final record = await VaultService.instance.getRecord(credentialId);
  final isCard =
      record.recordType == rust.RecordType.card || record.card != null;
  final isIdentity =
      record.recordType == rust.RecordType.identity || record.identity != null;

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
      return host != null && _hostsMatch(domain!, raw);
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
        (cf) => {'name': cf.name, 'value': cf.value, 'fieldType': cf.fieldType},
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
