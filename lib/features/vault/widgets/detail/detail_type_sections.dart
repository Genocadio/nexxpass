part of '../../screens/record_detail_screen.dart';

// Record detail: field tiles for each record type (passkey, secure note,
// Wi-Fi, SSH key, database, API credential) and extra fields.

extension _RecordDetailTypeSections on _RecordDetailScreenState {
  /// The credential facts every record that holds a passkey shows, plus the
  /// action that fits its shape: a login may shed its credential (the login
  /// itself stays), while a standalone passkey *is* its credential — there
  /// removing it would leave an empty shell, so the entry explains that
  /// deleting the record is the way to remove it.
  List<Widget> _passkeyTiles(rust.Record rec) {
    final pk = rec.passkey;
    if (pk == null) return const [];
    final rpLabel = (pk.rpName ?? '').isNotEmpty
        ? '${pk.rpName} (${pk.rpId})'
        : pk.rpId;
    final user = (pk.userName ?? '').isNotEmpty
        ? pk.userName!
        : (pk.userDisplayName ?? '');
    final standalone = rec.recordType == rust.RecordType.passkey;
    return [
      _FieldTile(
        label: 'Passkey for',
        value: rpLabel,
        onCopy: () => _copyToClipboard('Relying party', rpLabel),
      ),
      if (user.isNotEmpty)
        _FieldTile(
          label: 'Passkey user',
          value: user,
          onCopy: () => _copyToClipboard('Passkey user', user),
        ),
      _FieldTile(
        label: 'Credential ID',
        value: pk.credentialId,
        onCopy: () => _copyToClipboard('Credential ID', pk.credentialId),
      ),
      _frostedCard(
        context: context,
        margin: const EdgeInsets.symmetric(vertical: 6),
        child: standalone
            ? ListTile(
                leading: Icon(
                  Icons.key,
                  color: Theme.of(context).colorScheme.primary,
                ),
                title: const Text('This entry is a passkey'),
                subtitle: const Text(
                  'Deleting the entry removes the credential.',
                ),
              )
            : ListTile(
                leading: Icon(
                  Icons.remove_circle_outline,
                  color: Theme.of(context).colorScheme.error,
                ),
                title: const Text('Remove passkey'),
                subtitle: Text('Sign-in on ${pk.rpId} will stop working here.'),
                onTap: () => _removePasskey(rec),
              ),
      ),
    ];
  }

  // ── Read views for the non-login record kinds ─────────────────────────────
  //
  // These kinds used to fall through to the login layout, so a Wi-Fi PSK or an
  // SSH private key was editable but never *readable*: the screen showed an
  // empty Username and Password pair instead. Each builder below shows what the
  // record actually holds, masked where the value is a secret.

  /// Read view for a secure note.
  List<Widget> _secureNoteTiles(rust.Record rec) {
    final note = rec.secureNote;
    final body = note?.body ?? '';
    if (body.trim().isEmpty) return const [];
    return [
      _frostedCard(
        context: context,
        margin: const EdgeInsets.symmetric(vertical: 6),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Note', style: AppText.caption(context)),
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: Text(body)),
                  IconButton(
                    icon: const Icon(Icons.copy_outlined),
                    tooltip: 'Copy note',
                    onPressed: () => _copyToClipboard('Note', body),
                  ),
                ],
              ),
              if ((note?.format ?? '') == 'markdown')
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Markdown source',
                    style: AppText.caption(context),
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }

  /// Read view for a Wi-Fi credential.
  ///
  /// The three certificate slots are shown as a single "attached" line rather
  /// than by their stored id: nothing in the app resolves that id (the editor
  /// does not offer the fields either), so printing it would be noise.
  List<Widget> _wifiTiles(rust.Record rec) {
    final wifi = rec.wifi;
    if (wifi == null) return const [];
    final tiles = <Widget>[];
    void plain(String label, String? value) {
      final v = value?.trim() ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _FieldTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    void secret(String label, String? value) {
      final v = value ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _SecretTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    plain('Network name (SSID)', wifi.ssid);
    plain('Security', wifi.security);
    secret('Wi-Fi password', wifi.password);
    plain('Hidden network', wifi.hidden ? 'Yes' : 'No');
    plain('EAP method', wifi.eapMethod);
    plain('Phase-2 method', wifi.phase2Method);
    plain('Identity', wifi.identity);
    plain('Anonymous identity', wifi.anonymousIdentity);
    final hasCertificates = [
      wifi.caCertificateAttachmentUuid,
      wifi.clientCertificateAttachmentUuid,
      wifi.privateKeyAttachmentUuid,
    ].any((id) => (id ?? '').trim().isNotEmpty);
    if (hasCertificates) plain('Certificates', 'Attached');
    return tiles;
  }

  /// Read view for an SSH key.
  List<Widget> _sshKeyTiles(rust.Record rec) {
    final key = rec.sshKey;
    if (key == null) return const [];
    final tiles = <Widget>[];
    void plain(String label, String? value) {
      final v = value?.trim() ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _FieldTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    void secret(String label, String? value) {
      final v = value ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _SecretTile(
          label: label,
          value: v,
          multiline: true,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    secret('Private key', key.privateKey);
    plain('Key type', key.keyType);
    plain('Fingerprint', key.fingerprint);
    plain('Public key', key.publicKey);
    plain('Comment', key.comment);
    secret('Key passphrase', key.passphrase);
    return tiles;
  }

  /// Read view for a database credential.
  List<Widget> _databaseTiles(rust.Record rec) {
    final db = rec.database;
    if (db == null) return const [];
    final tiles = <Widget>[];
    void plain(String label, String? value) {
      final v = value?.trim() ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _FieldTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    void secret(String label, String? value, {bool multiline = false}) {
      final v = value ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _SecretTile(
          label: label,
          value: v,
          multiline: multiline,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    plain('Engine', db.engine);
    plain('Host', db.host);
    if (db.port != null && db.port! > 0) plain('Port', '${db.port}');
    plain('Database', db.database);
    plain('Username', db.username);
    secret('Password', db.password);
    plain('Socket path', db.socketPath);
    plain('SSL mode', db.sslMode);
    // A connection string usually embeds the password, so it is masked even
    // though the field itself is not labelled a secret.
    secret('Connection string', db.connectionString, multiline: true);
    for (final option in db.options) {
      final label = (option.section ?? '').trim().isEmpty
          ? (option.name.trim().isEmpty ? 'Option' : option.name)
          : '${option.section} · ${option.name}';
      if (option.fieldType == 'secret') {
        secret(label, option.value);
      } else {
        plain(label, option.value);
      }
    }
    return tiles;
  }

  /// Read view for an Environment record: where it belongs, then one tile
  /// per variable (secret values masked), and the whole stage as `.env`.
  List<Widget> _environmentTiles(rust.Record rec) {
    final env = rec.environment;
    if (env == null) return const [];
    final tiles = <Widget>[
      _FieldTile(
        label: 'Project',
        value: env.project,
        onCopy: () => _copyToClipboard('Project', env.project),
      ),
      _FieldTile(
        label: env.protected ? 'Stage (protected)' : 'Stage',
        value: env.stage,
        onCopy: () => _copyToClipboard('Stage', env.stage),
      ),
    ];
    for (final v in env.entries) {
      final label = v.disabled ? '${v.key} (disabled)' : v.key;
      // Nothing to hide in an empty value: dots would suggest a secret.
      tiles.add(
        v.secret && v.value.isNotEmpty
            ? _SecretTile(
                label: label,
                value: v.value,
                onCopy: () => _copyToClipboard(v.key, v.value),
              )
            : _FieldTile(
                label: label,
                value: v.value.isEmpty ? '(empty)' : v.value,
                onCopy: () => _copyToClipboard(v.key, v.value),
              ),
      );
    }
    if (env.entries.isNotEmpty) {
      tiles.add(
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('env-copy-dotenv'),
            onPressed: () => _copyToClipboard(
              '.env',
              rust.envFormatDotenv(entries: env.entries),
            ),
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Copy as .env'),
          ),
        ),
      );
    }
    return tiles;
  }

  /// Read view for an API credential.
  List<Widget> _apiCredentialTiles(rust.Record rec) {
    final api = rec.apiCredential;
    if (api == null) return const [];
    final tiles = <Widget>[];
    void plain(String label, String? value) {
      final v = value?.trim() ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _FieldTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    void secret(String label, String? value) {
      final v = value ?? '';
      if (v.isEmpty) return;
      tiles.add(
        _SecretTile(
          label: label,
          value: v,
          onCopy: () => _copyToClipboard(label, v),
        ),
      );
    }

    plain('Auth type', api.authType);
    plain('Base URL', api.baseUrl);
    plain('Header name', api.headerName);
    plain('Scheme', api.scheme);
    plain('Key name', api.keyName);
    secret('Key value', api.keyValue);
    plain('Username', api.username);
    secret('Password', api.password);
    secret('Token', api.token);
    plain('Client ID', api.clientId);
    secret('Client secret', api.clientSecret);
    secret('Refresh token', api.refreshToken);
    if (api.scopes.isNotEmpty) plain('Scopes', api.scopes.join(', '));
    plain('Audience', api.audience);
    plain('Token URL', api.tokenUrl);
    final expires = api.expiresAt;
    if (expires != null && expires > 0) {
      plain('Expires', _formatDay(expires.toInt()));
    }
    return tiles;
  }

  /// Fields that ride on **every** record type rather than on the payload:
  /// custom fields, security questions and password history.
  ///
  /// They were stored, imported and carried through the editor without ever
  /// being shown anywhere, which made a secret custom field invisible and a
  /// password history unreadable.
  List<Widget> _extraFieldTiles(rust.Record rec) {
    final tiles = <Widget>[];
    for (final field in rec.customFields) {
      final name = field.name.trim().isEmpty ? 'Field' : field.name;
      final label = (field.section ?? '').trim().isEmpty
          ? name
          : '${field.section} · $name';
      if (field.value.isEmpty) continue;
      if (field.fieldType == 'secret') {
        tiles.add(
          _SecretTile(
            label: label,
            value: field.value,
            onCopy: () => _copyToClipboard(label, field.value),
          ),
        );
      } else {
        tiles.add(
          _FieldTile(
            label: label,
            value: field.value,
            onCopy: () => _copyToClipboard(label, field.value),
          ),
        );
      }
    }
    for (final question in rec.securityQuestions) {
      if (question.question.trim().isEmpty && question.answer.isEmpty) continue;
      // An answer is a credential in everything but name: it resets the
      // password it belongs to.
      tiles.add(
        _SecretTile(
          label: question.question.trim().isEmpty
              ? 'Security answer'
              : question.question,
          value: question.answer,
          onCopy: () => _copyToClipboard('Security answer', question.answer),
        ),
      );
    }
    for (final old in rec.passwordHistory) {
      if (old.password.isEmpty) continue;
      final label = 'Previous password · ${_formatDay(old.changedAt.toInt())}';
      tiles.add(
        _SecretTile(
          label: label,
          value: old.password,
          onCopy: () => _copyToClipboard('Previous password', old.password),
        ),
      );
    }
    return tiles;
  }
}

/// `Jan 4, 2030` for a unix timestamp, matching the import dialog's wording.
///
/// Hand-rolled for the same reason it is there: the app does not depend on
/// `intl`.
String _formatDay(int unixSeconds) {
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final d = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000).toLocal();
  return '${months[d.month - 1]} ${d.day}, ${d.year}';
}
