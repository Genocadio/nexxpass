part of '../../screens/record_edit_screen.dart';

// Record editor: login, authenticator, note, passkey, SSH key, Wi-Fi,
// database and API credential fields.

extension _RecordEditTypeFields on _RecordEditScreenState {
  Widget _buildLoginFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _usernameCtrl,
          decoration: const InputDecoration(labelText: 'Username / Email'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _passwordCtrl,
          obscureText: _obscurePassword,
          decoration: InputDecoration(
            labelText: 'Password',
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: Icon(
                    _obscurePassword ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () =>
                      _setState(() => _obscurePassword = !_obscurePassword),
                ),
                IconButton(
                  icon: const Icon(Icons.auto_fix_high),
                  tooltip: 'Generate password',
                  onPressed: () =>
                      _setState(() => _showGenerator = !_showGenerator),
                ),
              ],
            ),
          ),
        ),
        if (_showGenerator) ...[
          const SizedBox(height: 8),
          _InlinePasswordGenerator(onUse: _useGeneratedPassword),
        ],
        const SizedBox(height: 12),
        _buildTotpSection(),
      ],
    );
  }

  /// An authenticator-only record: a title (above), its key, notes, and
  /// the link section below notes.
  Widget _buildAuthenticatorFields() {
    return _buildTotpSection();
  }

  Widget _recordField(
    String label,
    TextEditingController controller, {
    bool obscure = false,
    int maxLines = 1,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: controller,
        obscureText: obscure,
        maxLines: obscure ? 1 : maxLines,
        decoration: InputDecoration(labelText: label),
      ),
    );
  }

  Widget _buildEnvironmentFields() => EnvironmentFields(
    draft: _env,
    onMessage: (m) => AppToast.show(context, m),
  );

  Widget _buildSecureNoteFields() =>
      _recordField('Secure note', _secureNoteBodyCtrl, maxLines: 12);

  /// Read-only credential facts for a standalone passkey.
  ///
  /// The relying party, user handle and private key are fixed when the
  /// credential is registered — rewriting them would break the credential
  /// against the site — so this section shows them as plain text. Everything
  /// safe to change (title, notes, URIs, folder, files) stays editable in
  /// the fields around this section.
  Widget _buildPasskeyFields() {
    final pk = _existingRecord?.passkey;
    if (pk == null) {
      return Text(
        'This passkey’s credential data could not be read.',
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      );
    }
    final rpLabel = (pk.rpName ?? '').isNotEmpty
        ? '${pk.rpName} (${pk.rpId})'
        : pk.rpId;
    final user = (pk.userName ?? '').isNotEmpty
        ? pk.userName!
        : (pk.userDisplayName ?? '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _passkeyFact('Relying party', rpLabel),
        if (user.isNotEmpty) _passkeyFact('User', user),
        _passkeyFact('Credential ID', pk.credentialId),
        _passkeyFact(
          'Kind',
          pk.discoverable ? 'Discoverable passkey' : 'Non-discoverable passkey',
        ),
        Text(
          'A passkey’s site, user and key are fixed when it is created and '
          'cannot be edited here.',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _passkeyFact(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 2),
        Text(value, style: Theme.of(context).textTheme.bodyMedium),
      ],
    ),
  );

  Widget _buildSshKeyFields() => Column(
    children: [
      _recordField('Private key *', _sshPrivateKeyCtrl, maxLines: 10),
      _recordField('Public key', _sshPublicKeyCtrl, maxLines: 4),
      _recordField('Passphrase', _sshPassphraseCtrl, obscure: true),
      _recordField('Comment', _sshCommentCtrl),
    ],
  );

  Widget _buildWifiFields() => Column(
    children: [
      Row(
        children: [
          Expanded(child: _recordField('Network name (SSID) *', _wifiSsidCtrl)),
          // macOS keeps the field manual — no camera scanning.
          if (qrScanSupported)
            IconButton(
              tooltip: 'Scan Wi-Fi QR code',
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: _scanWifiQrCode,
            ),
        ],
      ),
      _recordField('Security (WPA, WEP, nopass)', _wifiSecurityCtrl),
      _recordField('Password', _wifiPasswordCtrl, obscure: true),
      _recordField('EAP identity', _wifiIdentityCtrl),
      _recordField('EAP method', _wifiEapCtrl),
      AppSwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Hidden network'),
        value: _wifiHidden,
        onChanged: (value) => _setState(() => _wifiHidden = value),
      ),
    ],
  );

  Widget _buildDatabaseFields() => Column(
    children: [
      _recordField('Engine', _databaseEngineCtrl),
      _recordField('Host', _databaseHostCtrl),
      _recordField('Port', _databasePortCtrl),
      _recordField('Database name', _databaseNameCtrl),
      _recordField('Username', _databaseUserCtrl),
      _recordField('Password', _databasePasswordCtrl, obscure: true),
      _recordField('Connection string', _databaseConnectionCtrl, maxLines: 3),
    ],
  );

  Widget _buildApiCredentialFields() => Column(
    children: [
      _recordField('Authentication type', _apiAuthTypeCtrl),
      _recordField('Base URL', _apiBaseUrlCtrl),
      _recordField('Key/header name', _apiKeyNameCtrl),
      _recordField('Key value', _apiKeyValueCtrl, obscure: true),
      _recordField('Bearer/token value', _apiTokenCtrl, obscure: true),
      _recordField('Username', _apiUsernameCtrl),
      _recordField('Password', _apiPasswordCtrl, obscure: true),
    ],
  );

  Future<void> _scanWifiQrCode() async {
    final scanned = await QrScanner.instance.scan(context);
    if (scanned == null || !mounted) return;
    final input = scanned.trim();
    if (!input.toUpperCase().startsWith('WIFI:')) {
      _setState(() => _errorMessage = 'This is not a Wi-Fi QR code.');
      return;
    }
    final fields = <String, String>{};
    for (final part in input.substring(5).split(';')) {
      final separator = part.indexOf(':');
      if (separator <= 0) continue;
      fields[part.substring(0, separator).toUpperCase()] = part
          .substring(separator + 1)
          .replaceAll(r'\;', ';')
          .replaceAll(r'\:', ':')
          .replaceAll(r'\\', r'\');
    }
    _setState(() {
      _wifiSsidCtrl.text = fields['S'] ?? '';
      _wifiPasswordCtrl.text = fields['P'] ?? '';
      _wifiSecurityCtrl.text = (fields['T'] ?? 'nopass').toUpperCase();
      _wifiHidden = (fields['H'] ?? '').toLowerCase() == 'true';
      _errorMessage = null;
      if (_titleCtrl.text.trim().isEmpty && _wifiSsidCtrl.text.isNotEmpty) {
        _titleCtrl.text = _wifiSsidCtrl.text;
      }
    });
  }
}
