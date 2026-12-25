part of '../../screens/record_edit_screen.dart';

// Record editor: the macOS layout.

extension _RecordEditMacosView on _RecordEditScreenState {
  Widget _buildMacosUiRefEditor(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);
    final isNew = widget.uuid == null;

    final String kindTitle = switch (_kind) {
      _RecordKind.login => 'Login',
      _RecordKind.card => 'Payment Card',
      _RecordKind.identity => 'Identity',
      _RecordKind.authenticator => 'Authenticator',
      _RecordKind.secureNote => 'Secure Note',
      _RecordKind.sshKey => 'SSH Key',
      _RecordKind.wifi => 'Wi-Fi',
      _RecordKind.database => 'Database',
      _RecordKind.apiCredential => 'API Key',
      _RecordKind.passkey => 'Passkey',
    };
    final heading = isNew ? 'New $kindTitle' : 'Edit $kindTitle';

    void handleCancel() {
      if (widget.onCancelled != null) {
        widget.onCancelled!();
      } else {
        Navigator.of(context).maybePop();
      }
    }

    Widget fieldInput({
      required TextEditingController controller,
      required String hint,
      bool obscure = false,
      bool mono = false,
      int maxLines = 1,
      TextInputType? keyboardType,
      Widget? trailing,
    }) {
      final isMulti = maxLines > 1;
      return Container(
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.white.withValues(alpha: 0.78),
          borderRadius: AppRadius.radiusSm,
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.14)
                : Colors.black.withValues(alpha: 0.11),
          ),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: 14,
          vertical: isMulti ? 10 : 0,
        ),
        child: Row(
          crossAxisAlignment: isMulti
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                obscureText: obscure,
                maxLines: obscure ? 1 : maxLines,
                keyboardType: keyboardType,
                style: TextStyle(
                  fontSize: 13.5,
                  fontFamily: mono ? 'Menlo' : null,
                  color: scheme.onSurface,
                ),
                decoration: InputDecoration(
                  hintText: hint,
                  hintStyle: TextStyle(
                    fontSize: 13.5,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                  ),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  disabledBorder: InputBorder.none,
                  errorBorder: InputBorder.none,
                  focusedErrorBorder: InputBorder.none,
                  filled: false,
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(
                    vertical: isMulti ? 2 : 10,
                  ),
                ),
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 6), trailing],
          ],
        ),
      );
    }

    Widget circleAction({
      required IconData icon,
      required String tooltip,
      required VoidCallback onTap,
    }) {
      return Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            customBorder: const RoundedRectangleBorder(
              borderRadius: AppRadius.radiusSm,
            ),
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                borderRadius: AppRadius.radiusSm,
                color: MacosUiTokens.pillFill(isDark),
                border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
              ),
              child: Icon(icon, size: 15, color: scheme.onSurface),
            ),
          ),
        ),
      );
    }

    Widget flatRow({
      required String label,
      required Widget child,
      bool showDivider = true,
      bool topAlign = false,
    }) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final stack = constraints.maxWidth < 420;
          return Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: showDivider
                ? BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: MacosUiTokens.hairline(isDark)),
                    ),
                  )
                : null,
            child: stack
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                      child,
                    ],
                  )
                : Row(
                    crossAxisAlignment: topAlign
                        ? CrossAxisAlignment.start
                        : CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 112,
                        child: Padding(
                          padding: EdgeInsets.only(top: topAlign ? 8 : 0),
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w400,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: child),
                    ],
                  ),
          );
        },
      );
    }

    Widget typeChip(_RecordKind k, IconData icon, String label) {
      final selected = _kind == k;
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _setState(() => _kind = k),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: selected
                  ? MacosUiTokens.selectedPillFill(isDark)
                  : MacosUiTokens.pillFill(isDark),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: selected ? accent : MacosUiTokens.paneBorder(isDark),
                width: selected ? 1.4 : 1.0,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: selected ? accent : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? accent : scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final folderName = _folders
        .where((f) => f.uuid == _folderUuid)
        .map((f) => f.name)
        .firstOrNull;

    // Ensure Login has at least 1 URI row for direct editing.
    if (_kind == _RecordKind.login && _uris.isEmpty) {
      _uris.add(_UriRow(uri: '', matchMode: 'domain', pattern: ''));
    }
    if (_kind == _RecordKind.identity && _emailControllers.isEmpty) {
      _emailControllers.add(TextEditingController());
    }
    if (_kind == _RecordKind.identity && _phoneControllers.isEmpty) {
      _phoneControllers.add(TextEditingController());
    }

    final editorBody = Material(
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header: New/Edit Title + Cancel glass pill + Save blue pill
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 18, 26, 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    heading,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                MacosGlassPillButton(
                  label: 'Cancel',
                  onPressed: _saving ? null : handleCancel,
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: (_saving || _loadFailed) ? null : _save,
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: AppPalette.on(accent),
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.radiusSm,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    minimumSize: const Size(0, 36),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: RoundedSpinner(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Save',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                ),
              ],
            ),
          ),

          if (_errorMessage != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(26, 0, 26, 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: scheme.error.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(
                    color: scheme.error.withValues(alpha: 0.3),
                  ),
                ),
                child: Text(
                  _errorMessage!,
                  style: TextStyle(fontSize: 12.5, color: scheme.error),
                ),
              ),
            ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(26, 4, 26, 28),
              children: [
                if (isNew) ...[
                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: [
                      typeChip(_RecordKind.login, Icons.key_rounded, 'Login'),
                      typeChip(
                        _RecordKind.card,
                        CupertinoIcons.creditcard,
                        'Payment Card',
                      ),
                      typeChip(
                        _RecordKind.identity,
                        CupertinoIcons.person_crop_rectangle,
                        'Identity',
                      ),
                      typeChip(
                        _RecordKind.authenticator,
                        CupertinoIcons.timer,
                        'Authenticator',
                      ),
                      typeChip(_RecordKind.wifi, CupertinoIcons.wifi, 'Wi-Fi'),
                      typeChip(
                        _RecordKind.sshKey,
                        CupertinoIcons.chevron_left_slash_chevron_right,
                        'SSH Key',
                      ),
                      typeChip(
                        _RecordKind.apiCredential,
                        CupertinoIcons.slider_horizontal_3,
                        'API Key',
                      ),
                      typeChip(
                        _RecordKind.secureNote,
                        CupertinoIcons.doc_text,
                        'Secure Note',
                      ),
                      typeChip(
                        _RecordKind.database,
                        CupertinoIcons.cube_box,
                        'Database',
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],

                // Title
                flatRow(
                  label: 'Title',
                  child: fieldInput(
                    controller: _titleCtrl,
                    hint: 'e.g. GitHub, Production Server',
                  ),
                ),

                // Folder pill
                flatRow(
                  label: 'Folder',
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: PopupMenuButton<String?>(
                      tooltip: 'Choose folder',
                      onSelected: (val) => _setState(() => _folderUuid = val),
                      itemBuilder: (ctx) => [
                        const PopupMenuItem<String?>(
                          value: null,
                          child: Text('No folder'),
                        ),
                        for (final f in _folders)
                          PopupMenuItem<String?>(
                            value: f.uuid,
                            child: Text(f.name),
                          ),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: MacosUiTokens.selectedPillFill(isDark),
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              folderName ?? 'Personal',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: accent,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              CupertinoIcons.chevron_down,
                              size: 11,
                              color: accent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // Type-specific fields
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
                          tooltip: _obscurePassword
                              ? 'Show password'
                              : 'Hide password',
                          onTap: () => _setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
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
                        style: TextStyle(
                          fontSize: 13.5,
                          color: scheme.onSurface,
                        ),
                        decoration: InputDecoration(
                          hintText: 'https://github.com',
                          hintStyle: TextStyle(
                            fontSize: 13.5,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.65,
                            ),
                          ),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 10,
                          ),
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
                    child: fieldInput(
                      controller: _cardholderCtrl,
                      hint: 'Name on card',
                    ),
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
                    child: fieldInput(
                      controller: _fullNameCtrl,
                      hint: 'Jane Doe',
                    ),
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
                    child: fieldInput(
                      controller: _streetCtrl,
                      hint: 'Street address',
                    ),
                  ),
                  flatRow(
                    label: 'City / Region',
                    child: Row(
                      children: [
                        Expanded(
                          child: fieldInput(
                            controller: _cityCtrl,
                            hint: 'City',
                          ),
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
                          child: fieldInput(
                            controller: _countryCtrl,
                            hint: 'Country',
                          ),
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
                    child: fieldInput(
                      controller: _sshCommentCtrl,
                      hint: 'user@mac',
                    ),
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
                          onTap: () => _setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else if (_kind == _RecordKind.wifi) ...[
                  flatRow(
                    label: 'SSID',
                    child: fieldInput(
                      controller: _wifiSsidCtrl,
                      hint: 'Network name',
                    ),
                  ),
                  flatRow(
                    label: 'Security',
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final sec in const [
                          'WPA3',
                          'WPA2',
                          'WPA',
                          'WEP',
                          'Open',
                        ])
                          MacosChoiceChip(
                            label: sec,
                            selected:
                                _wifiSecurityCtrl.text.toUpperCase() ==
                                sec.toUpperCase(),
                            onTap: () =>
                                _setState(() => _wifiSecurityCtrl.text = sec),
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
                          onTap: () => _setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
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
                            onTap: () =>
                                _setState(() => _databaseEngineCtrl.text = eng),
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
                    child: fieldInput(
                      controller: _databaseNameCtrl,
                      hint: 'production',
                    ),
                  ),
                  flatRow(
                    label: 'Username',
                    child: fieldInput(
                      controller: _databaseUserCtrl,
                      hint: 'postgres',
                    ),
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
                          onTap: () => _setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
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
                            onTap: () =>
                                _setState(() => _apiAuthTypeCtrl.text = a),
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
                          onTap: () => _setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ],
                    ),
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

                // Notes (for all types except SecureNote which already shows Note)
                if (_kind != _RecordKind.secureNote)
                  flatRow(
                    label: 'Notes',
                    topAlign: true,
                    showDivider: false,
                    child: fieldInput(
                      controller: _notesCtrl,
                      hint: 'Optional notes…',
                      maxLines: 3,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );

    if (widget.embedded) {
      return editorBody;
    }

    return Container(
      decoration: BoxDecoration(
        gradient: MacosUiTokens.windowBackdropGradient(isDark),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: MacosFloatingPane(child: editorBody),
            ),
          ),
        ),
      ),
    );
  }
}
