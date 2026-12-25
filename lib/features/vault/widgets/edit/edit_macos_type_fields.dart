part of '../../screens/record_edit_screen.dart';

// Record editor: the per-type fields of the macOS layout.

extension _RecordEditMacosTypeFields on _RecordEditScreenState {
  /// Fields for the current record kind, in the macOS layout.
  List<Widget> _buildMacosTypeFields(_MacosEditorKit kit) {
    final scheme = kit.scheme;
    final isDark = kit.isDark;
    final fieldInput = kit.fieldInput;
    final circleAction = kit.circleAction;
    final flatRow = kit.flatRow;
    return [
      if (_kind == _RecordKind.login) ...[
        flatRow(
          label: 'Username',
          child: fieldInput(
            controller: _usernameCtrl,
            hint: 'email@example.com or username',
          ),
        ),
        flatRow(
          label: 'Password',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(
                  controller: _passwordCtrl,
                  hint: 'Enter password',
                  obscure: _obscurePassword,
                  mono: !_obscurePassword,
                ),
              ),
              const SizedBox(width: 8),
              circleAction(
                icon: _obscurePassword
                    ? CupertinoIcons.eye
                    : CupertinoIcons.eye_slash,
                tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                onTap: () =>
                    _setState(() => _obscurePassword = !_obscurePassword),
              ),
              const SizedBox(width: 6),
              circleAction(
                icon: CupertinoIcons.sparkles,
                tooltip: 'Generate strong password',
                onTap: () async {
                  final generated = await VaultService.instance
                      .generatePassword(
                        const rust.PasswordGeneratorOptions(
                          length: 20,
                          useUppercase: true,
                          useLowercase: true,
                          useDigits: true,
                          useSymbols: true,
                          excludeAmbiguous: false,
                        ),
                      );
                  if (!mounted) return;
                  _setState(() {
                    _passwordCtrl.text = generated;
                    _obscurePassword = false;
                  });
                },
              ),
            ],
          ),
        ),
        flatRow(
          label: 'Website',
          child: Container(
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.06)
                  : Colors.white.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.black.withValues(alpha: 0.11),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: TextFormField(
              key: ValueKey('macos_uri_${widget.uuid ?? "new"}'),
              initialValue: _uris.first.uri,
              keyboardType: TextInputType.url,
              onChanged: (v) => _uris.first.uri = v,
              style: TextStyle(fontSize: 13.5, color: scheme.onSurface),
              decoration: InputDecoration(
                hintText: 'https://github.com',
                hintStyle: TextStyle(
                  fontSize: 13.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
        ),
        flatRow(
          label: '2FA Secret',
          child: fieldInput(
            controller: _totpCtrl,
            hint: 'Base32 secret or otpauth:// URI (optional)',
            mono: true,
          ),
        ),
      ] else if (_kind == _RecordKind.card) ...[
        flatRow(
          label: 'Cardholder',
          child: fieldInput(controller: _cardholderCtrl, hint: 'Name on card'),
        ),
        flatRow(
          label: 'Card number',
          child: fieldInput(
            controller: _cardNumberCtrl,
            hint: '1234 5678 9012 3456',
            mono: true,
            keyboardType: TextInputType.number,
          ),
        ),
        flatRow(
          label: 'Brand',
          child: fieldInput(
            controller: _brandCtrl,
            hint: 'Visa, Mastercard, Amex',
          ),
        ),
        flatRow(
          label: 'Expiry',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(
                  controller: _expMonthCtrl,
                  hint: 'MM',
                  keyboardType: TextInputType.number,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: fieldInput(
                  controller: _expYearCtrl,
                  hint: 'YYYY',
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
        ),
        flatRow(
          label: 'CVV / PIN',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(
                  controller: _cardCodeCtrl,
                  hint: 'CVV',
                  obscure: _obscureCode,
                  mono: true,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: fieldInput(
                  controller: _cardPinCtrl,
                  hint: 'PIN (optional)',
                  obscure: _obscurePin,
                  mono: true,
                ),
              ),
              const SizedBox(width: 6),
              circleAction(
                icon: _obscureCode
                    ? CupertinoIcons.eye
                    : CupertinoIcons.eye_slash,
                tooltip: 'Toggle CVV/PIN visibility',
                onTap: () => _setState(() {
                  _obscureCode = !_obscureCode;
                  _obscurePin = _obscureCode;
                }),
              ),
            ],
          ),
        ),
        flatRow(
          label: 'Billing identity',
          child: Align(
            alignment: Alignment.centerLeft,
            child: MacosGlassPillButton(
              label: _billingIdentity?.title ?? 'Link Identity',
              icon: CupertinoIcons.person_crop_rectangle,
              onPressed: _pickBillingIdentity,
            ),
          ),
        ),
      ] else if (_kind == _RecordKind.identity) ...[
        flatRow(
          label: 'Full name',
          child: fieldInput(controller: _fullNameCtrl, hint: 'Jane Doe'),
        ),
        flatRow(
          label: 'Email',
          child: fieldInput(
            controller: _emailControllers.first,
            hint: 'jane@example.com',
            keyboardType: TextInputType.emailAddress,
          ),
        ),
        flatRow(
          label: 'Phone',
          child: fieldInput(
            controller: _phoneControllers.first,
            hint: '+1 555 0100',
            keyboardType: TextInputType.phone,
          ),
        ),
        flatRow(
          label: 'Company',
          child: fieldInput(
            controller: _companyCtrl,
            hint: 'Organization (optional)',
          ),
        ),
        flatRow(
          label: 'Street',
          child: fieldInput(controller: _streetCtrl, hint: 'Street address'),
        ),
        flatRow(
          label: 'City / Region',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(controller: _cityCtrl, hint: 'City'),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: fieldInput(
                  controller: _regionCtrl,
                  hint: 'State / Region',
                ),
              ),
            ],
          ),
        ),
        flatRow(
          label: 'Postal / Country',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(
                  controller: _postalCodeCtrl,
                  hint: 'Postal code',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: fieldInput(controller: _countryCtrl, hint: 'Country'),
              ),
            ],
          ),
        ),
        flatRow(
          label: 'Passport / ID',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(
                  controller: _passportCtrl,
                  hint: 'Passport number',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: fieldInput(
                  controller: _licenseCtrl,
                  hint: 'Driver license',
                ),
              ),
            ],
          ),
        ),
      ] else if (_kind == _RecordKind.authenticator) ...[
        flatRow(
          label: '2FA Secret',
          child: fieldInput(
            controller: _totpCtrl,
            hint: 'Base32 secret or otpauth:// URI',
            mono: true,
          ),
        ),
      ] else if (_kind == _RecordKind.sshKey) ...[
        flatRow(
          label: 'Private key',
          topAlign: true,
          child: fieldInput(
            controller: _sshPrivateKeyCtrl,
            hint: '-----BEGIN OPENSSH PRIVATE KEY-----',
            mono: true,
            maxLines: 5,
          ),
        ),
        flatRow(
          label: 'Public key',
          child: fieldInput(
            controller: _sshPublicKeyCtrl,
            hint: 'ssh-ed25519 AAAAC3Nza…',
            mono: true,
          ),
        ),
        flatRow(
          label: 'Comment',
          child: fieldInput(controller: _sshCommentCtrl, hint: 'user@mac'),
        ),
        flatRow(
          label: 'Passphrase',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(
                  controller: _sshPassphraseCtrl,
                  hint: 'Optional passphrase',
                  obscure: _obscurePassword,
                  mono: !_obscurePassword,
                ),
              ),
              const SizedBox(width: 8),
              circleAction(
                icon: _obscurePassword
                    ? CupertinoIcons.eye
                    : CupertinoIcons.eye_slash,
                tooltip: 'Show/hide passphrase',
                onTap: () =>
                    _setState(() => _obscurePassword = !_obscurePassword),
              ),
            ],
          ),
        ),
      ] else if (_kind == _RecordKind.wifi) ...[
        flatRow(
          label: 'SSID',
          child: fieldInput(controller: _wifiSsidCtrl, hint: 'Network name'),
        ),
        flatRow(
          label: 'Security',
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final sec in const ['WPA3', 'WPA2', 'WPA', 'WEP', 'Open'])
                MacosChoiceChip(
                  label: sec,
                  selected:
                      _wifiSecurityCtrl.text.toUpperCase() == sec.toUpperCase(),
                  onTap: () => _setState(() => _wifiSecurityCtrl.text = sec),
                ),
            ],
          ),
        ),
        flatRow(
          label: 'Password',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(
                  controller: _wifiPasswordCtrl,
                  hint: 'Wi-Fi password',
                  obscure: _obscurePassword,
                  mono: !_obscurePassword,
                ),
              ),
              const SizedBox(width: 8),
              circleAction(
                icon: _obscurePassword
                    ? CupertinoIcons.eye
                    : CupertinoIcons.eye_slash,
                tooltip: 'Show/hide password',
                onTap: () =>
                    _setState(() => _obscurePassword = !_obscurePassword),
              ),
            ],
          ),
        ),
        flatRow(
          label: 'Hidden network',
          child: Align(
            alignment: Alignment.centerRight,
            child: AppSwitch(
              value: _wifiHidden,
              onChanged: (v) => _setState(() => _wifiHidden = v),
            ),
          ),
        ),
      ] else if (_kind == _RecordKind.database) ...[
        flatRow(
          label: 'Engine',
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final eng in const [
                'PostgreSQL',
                'MySQL',
                'MongoDB',
                'Redis',
                'SQLite',
              ])
                MacosChoiceChip(
                  label: eng,
                  selected: _databaseEngineCtrl.text == eng,
                  onTap: () => _setState(() => _databaseEngineCtrl.text = eng),
                ),
            ],
          ),
        ),
        flatRow(
          label: 'Host / Port',
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: fieldInput(
                  controller: _databaseHostCtrl,
                  hint: 'db.internal',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: fieldInput(
                  controller: _databasePortCtrl,
                  hint: '5432',
                  keyboardType: TextInputType.number,
                ),
              ),
            ],
          ),
        ),
        flatRow(
          label: 'Database',
          child: fieldInput(controller: _databaseNameCtrl, hint: 'production'),
        ),
        flatRow(
          label: 'Username',
          child: fieldInput(controller: _databaseUserCtrl, hint: 'postgres'),
        ),
        flatRow(
          label: 'Password',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(
                  controller: _databasePasswordCtrl,
                  hint: 'Database password',
                  obscure: _obscurePassword,
                  mono: !_obscurePassword,
                ),
              ),
              const SizedBox(width: 8),
              circleAction(
                icon: _obscurePassword
                    ? CupertinoIcons.eye
                    : CupertinoIcons.eye_slash,
                tooltip: 'Show/hide password',
                onTap: () =>
                    _setState(() => _obscurePassword = !_obscurePassword),
              ),
            ],
          ),
        ),
        flatRow(
          label: 'Connection URI',
          child: fieldInput(
            controller: _databaseConnectionCtrl,
            hint: 'postgres://user@host:5432/db',
            mono: true,
          ),
        ),
      ] else if (_kind == _RecordKind.apiCredential) ...[
        flatRow(
          label: 'Auth type',
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final a in const ['bearer', 'api_key', 'basic'])
                MacosChoiceChip(
                  label: a == 'api_key'
                      ? 'API Key'
                      : a == 'bearer'
                      ? 'Bearer'
                      : 'Basic',
                  selected: _apiAuthTypeCtrl.text == a,
                  onTap: () => _setState(() => _apiAuthTypeCtrl.text = a),
                ),
            ],
          ),
        ),
        flatRow(
          label: 'Base URL',
          child: fieldInput(
            controller: _apiBaseUrlCtrl,
            hint: 'https://api.example.com',
            keyboardType: TextInputType.url,
          ),
        ),
        flatRow(
          label: 'Key / Token',
          child: Row(
            children: [
              Expanded(
                child: fieldInput(
                  controller: _apiAuthTypeCtrl.text == 'api_key'
                      ? _apiKeyValueCtrl
                      : _apiTokenCtrl,
                  hint: 'Secret token or API key',
                  obscure: _obscurePassword,
                  mono: !_obscurePassword,
                ),
              ),
              const SizedBox(width: 8),
              circleAction(
                icon: _obscurePassword
                    ? CupertinoIcons.eye
                    : CupertinoIcons.eye_slash,
                tooltip: 'Show/hide secret',
                onTap: () =>
                    _setState(() => _obscurePassword = !_obscurePassword),
              ),
            ],
          ),
        ),
      ] else if (_kind == _RecordKind.environment) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: _buildEnvironmentFields(),
        ),
      ] else if (_kind == _RecordKind.secureNote) ...[
        flatRow(
          label: 'Note',
          topAlign: true,
          child: fieldInput(
            controller: _secureNoteBodyCtrl,
            hint: 'Write your encrypted note…',
            maxLines: 8,
          ),
        ),
      ],
    ];
  }
}
