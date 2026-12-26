part of '../../screens/record_detail_screen.dart';

// Record detail: the macOS layout.

extension _RecordDetailMacosView on _RecordDetailScreenState {
  Widget _macosCircleButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    required bool isDark,
    Color? iconColor,
  }) {
    final scheme = Theme.of(context).colorScheme;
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
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              borderRadius: AppRadius.radiusSm,
              color: MacosUiTokens.pillFill(isDark),
              border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
            ),
            child: Icon(icon, size: 16, color: iconColor ?? scheme.onSurface),
          ),
        ),
      ),
    );
  }

  Widget _macosFieldRow({
    required String label,
    required Widget value,
    required bool isDark,
    List<Widget> actions = const [],
    bool showDivider = true,
    double labelWidth = 110,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: showDivider
            ? Border(bottom: BorderSide(color: MacosUiTokens.hairline(isDark)))
            : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: value),
          if (actions.isNotEmpty) ...[
            const SizedBox(width: 8),
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              actions[i],
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildMacosUiRefDetail(
    BuildContext context,
    int cardCount,
    int profileCount,
  ) {
    final rec = _record;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);

    if (_loading && rec == null) {
      return Material(
        color: Colors.transparent,
        child: _buildDetailSkeleton(context),
      );
    }
    if (rec == null) {
      return Material(
        color: Colors.transparent,
        child: Center(child: Text(_loadError ?? 'Record not found.')),
      );
    }

    final folderLabel = _folderLabel();
    final modifiedLabel = _formatModifiedDate(rec.updatedAt.toInt());
    final userTags = rec.tags.where((t) => t != favoriteTag).toList();

    return Material(
      color: Colors.transparent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isTight = constraints.maxWidth < 460;
          final hPad = isTight ? 18.0 : 36.0;
          return ListView(
            key: ValueKey(rec.uuid),
            padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 28),
            children: [
              // Header: circular icon + title + folder pill tag + Edit pill button
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  ClipOval(
                    child: VaultFavicon(
                      url: rec.url,
                      title: rec.title,
                      size: isTight ? 46 : 60,
                      borderRadius: isTight ? 23 : 30,
                    ),
                  ),
                  SizedBox(width: isTight ? 12 : 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          formatRecordTitle(rec.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontSize: isTight ? 19 : 24,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                        if (folderLabel != null || _folders.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          InkWell(
                            onTap: _folders.isNotEmpty ? _showMoveSheet : null,
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: MacosUiTokens.selectedPillFillOf(
                                  context,
                                ),
                                borderRadius: BorderRadius.circular(
                                  AppRadius.sm,
                                ),
                              ),
                              child: Text(
                                folderLabel ?? 'No folder',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: accent,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _macosCircleButton(
                    icon: _isFavorite
                        ? CupertinoIcons.star_fill
                        : CupertinoIcons.star,
                    tooltip: _isFavorite
                        ? 'Remove from favorites'
                        : 'Add to favorites',
                    iconColor: _isFavorite ? AppColors.favorite : null,
                    isDark: isDark,
                    onTap: _toggleFavorite,
                  ),
                  const SizedBox(width: 6),
                  _macosCircleButton(
                    icon: CupertinoIcons.trash,
                    tooltip: 'Delete',
                    isDark: isDark,
                    onTap: _deleteRecord,
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      if (widget.onEdit != null) {
                        widget.onEdit!();
                      } else {
                        context
                            .push('/vault/record/${widget.uuid}/edit')
                            .then((_) => _loadRecord());
                      }
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: AppPalette.on(accent),
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppRadius.radiusSm,
                      ),
                      padding: EdgeInsets.symmetric(
                        horizontal: isTight ? 14 : 20,
                        vertical: 10,
                      ),
                      minimumSize: const Size(0, 36),
                    ),
                    child: const Text(
                      'Edit',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),

              if (_copyConfirmation != null) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: MacosUiTokens.selectedPillFillOf(context),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Text(
                    _copyConfirmation!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: accent,
                    ),
                  ),
                ),
              ],

              if (_expiryBadge() != null) ...[
                const SizedBox(height: 14),
                _expiryBadge()!,
              ],

              const SizedBox(height: 18),

              // Record type specific fields
              if (rec.recordType == rust.RecordType.login) ...[
                if (rec.username.isNotEmpty)
                  _macosFieldRow(
                    label: 'Username',
                    isDark: isDark,
                    value: SelectableText(
                      rec.username,
                      style: TextStyle(fontSize: 14, color: scheme.onSurface),
                    ),
                    actions: [
                      _macosCircleButton(
                        icon: CupertinoIcons.doc_on_doc,
                        tooltip: 'Copy username',
                        isDark: isDark,
                        onTap: () => _copyToClipboard('Username', rec.username),
                      ),
                    ],
                  ),
                _macosFieldRow(
                  label: 'Password',
                  isDark: isDark,
                  value: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(
                        _passwordVisible
                            ? rec.password
                            : (rec.password.isEmpty ? '—' : '••••••••••••••'),
                        style: TextStyle(
                          fontSize: 14,
                          fontFamily: _passwordVisible ? 'monospace' : null,
                          color: scheme.onSurface,
                        ),
                      ),
                      if (rec.password.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        SizedBox(
                          width: 150,
                          child: MacosStrengthSegments(
                            score: _passwordStrengthSegments(rec.password),
                            compact: true,
                          ),
                        ),
                      ],
                    ],
                  ),
                  actions: [
                    if ((rec.totpSecret ?? '').isNotEmpty)
                      TotpListCode(
                        uuid: rec.uuid,
                        onCopied: (code) =>
                            _copyToClipboard('Authenticator code', code),
                      ),
                    _macosCircleButton(
                      icon: _passwordVisible
                          ? CupertinoIcons.eye_slash
                          : CupertinoIcons.eye,
                      tooltip: _passwordVisible
                          ? 'Hide password'
                          : 'Show password',
                      isDark: isDark,
                      onTap: _togglePasswordVisible,
                    ),
                    _macosCircleButton(
                      icon: CupertinoIcons.doc_on_doc,
                      tooltip: 'Copy password',
                      isDark: isDark,
                      onTap: () => _copyToClipboard('Password', rec.password),
                    ),
                  ],
                ),
                if ((rec.totpSecret ?? '').isEmpty)
                  _macosFieldRow(
                    label: '2FA Code',
                    isDark: isDark,
                    value: InkWell(
                      onTap: () => context
                          .push('/vault/record/${widget.uuid}/edit?focus=totp')
                          .then((_) => _loadRecord()),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          'Add two-factor authenticator…',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: accent,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (rec.uris.isNotEmpty)
                  for (var i = 0; i < rec.uris.length; i++)
                    _macosFieldRow(
                      label: i == 0 ? 'Website' : 'Website ${i + 1}',
                      isDark: isDark,
                      value: Text(
                        formatUriDisplay(rec.uris[i].uri).display,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: accent,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      actions: [
                        _macosCircleButton(
                          icon: CupertinoIcons.doc_on_doc,
                          tooltip: 'Copy URL',
                          isDark: isDark,
                          onTap: () => _copyToClipboard('URL', rec.uris[i].uri),
                        ),
                      ],
                    )
                else if (rec.url != null && rec.url!.isNotEmpty)
                  _macosFieldRow(
                    label: 'Website',
                    isDark: isDark,
                    value: Text(
                      formatUriDisplay(rec.url!).display,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        color: accent,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    actions: [
                      _macosCircleButton(
                        icon: CupertinoIcons.doc_on_doc,
                        tooltip: 'Copy URL',
                        isDark: isDark,
                        onTap: () => _copyToClipboard('URL', rec.url!),
                      ),
                    ],
                  ),
                if (rec.passkey != null) ..._passkeyTiles(rec),
              ] else if (rec.recordType == rust.RecordType.identity) ...[
                if (rec.identity?.fullName.isNotEmpty == true)
                  _macosFieldRow(
                    label: 'Full name',
                    isDark: isDark,
                    value: SelectableText(
                      rec.identity!.fullName,
                      style: TextStyle(fontSize: 14, color: scheme.onSurface),
                    ),
                    actions: [
                      _macosCircleButton(
                        icon: CupertinoIcons.doc_on_doc,
                        tooltip: 'Copy full name',
                        isDark: isDark,
                        onTap: () => _copyToClipboard(
                          'Full name',
                          rec.identity!.fullName,
                        ),
                      ),
                    ],
                  ),
                if (rec.identity != null) ...[
                  for (final email
                      in (rec.identity!.emails.isNotEmpty
                          ? rec.identity!.emails
                          : (rec.identity!.email.isNotEmpty
                                ? [rec.identity!.email]
                                : <String>[])))
                    _macosFieldRow(
                      label: 'Email',
                      isDark: isDark,
                      value: SelectableText(
                        email,
                        style: TextStyle(fontSize: 14, color: scheme.onSurface),
                      ),
                      actions: [
                        _macosCircleButton(
                          icon: CupertinoIcons.doc_on_doc,
                          tooltip: 'Copy email',
                          isDark: isDark,
                          onTap: () => _copyToClipboard('Email', email),
                        ),
                      ],
                    ),
                  for (final phone
                      in (rec.identity!.phones.isNotEmpty
                          ? rec.identity!.phones
                          : (rec.identity!.phone.isNotEmpty
                                ? [rec.identity!.phone]
                                : <String>[])))
                    _macosFieldRow(
                      label: 'Phone',
                      isDark: isDark,
                      value: SelectableText(
                        phone,
                        style: TextStyle(fontSize: 14, color: scheme.onSurface),
                      ),
                      actions: [
                        _macosCircleButton(
                          icon: CupertinoIcons.doc_on_doc,
                          tooltip: 'Copy phone',
                          isDark: isDark,
                          onTap: () => _copyToClipboard('Phone', phone),
                        ),
                      ],
                    ),
                  for (final (label, value) in _otherIdentityFields(
                    rec.identity,
                  ))
                    _macosFieldRow(
                      label: label,
                      isDark: isDark,
                      value: SelectableText(
                        value,
                        style: TextStyle(fontSize: 14, color: scheme.onSurface),
                      ),
                      actions: [
                        _macosCircleButton(
                          icon: CupertinoIcons.doc_on_doc,
                          tooltip: 'Copy $label',
                          isDark: isDark,
                          onTap: () => _copyToClipboard(label, value),
                        ),
                      ],
                    ),
                ],
                if (rec.card != null)
                  _CardDetailTile(
                    card: rec.card!,
                    title: cardCount > 1
                        ? 'Payment Card (Profile)'
                        : 'Payment Card',
                    showFavorite: cardCount > 1,
                    onCopy: _copyToClipboard,
                  )
                else if (_linkedCardRecord?.card != null)
                  _CardDetailTile(
                    card: _linkedCardRecord!.card!,
                    title: cardCount > 1
                        ? 'Payment Card (Linked: ${_linkedCardRecord!.title})'
                        : 'Payment Card',
                    showFavorite: cardCount > 1,
                    onCopy: _copyToClipboard,
                  ),
              ] else if (rec.recordType == rust.RecordType.card) ...[
                if (rec.card != null)
                  _CardDetailTile(
                    card: rec.card!,
                    title: 'Payment Card Details',
                    showFavorite: cardCount > 1 && _isFavorite,
                    onCopy: _copyToClipboard,
                  ),
                if (rec.url != null && rec.url!.isNotEmpty)
                  _macosFieldRow(
                    label: 'Website',
                    isDark: isDark,
                    value: Text(
                      formatUriDisplay(rec.url!).display,
                      style: TextStyle(fontSize: 14, color: accent),
                    ),
                    actions: [
                      _macosCircleButton(
                        icon: CupertinoIcons.doc_on_doc,
                        tooltip: 'Copy URL',
                        isDark: isDark,
                        onTap: () => _copyToClipboard('URL', rec.url!),
                      ),
                    ],
                  ),
              ] else if (rec.recordType == rust.RecordType.authenticator) ...[
                if ((rec.totpSecret ?? '').isNotEmpty)
                  _TotpTile(
                    stored: rec.totpSecret!,
                    large: true,
                    onCopied: (code) =>
                        _copyToClipboard('Authenticator code', code),
                  ),
              ] else if (rec.recordType == rust.RecordType.passkey) ...[
                ..._passkeyTiles(rec),
              ] else if (rec.recordType == rust.RecordType.secureNote) ...[
                ..._secureNoteTiles(rec),
              ] else if (rec.recordType == rust.RecordType.wifi) ...[
                ..._wifiTiles(rec),
              ] else if (rec.recordType == rust.RecordType.sshKey) ...[
                ..._sshKeyTiles(rec),
              ] else if (rec.recordType == rust.RecordType.database) ...[
                ..._databaseTiles(rec),
              ] else if (rec.recordType == rust.RecordType.environment) ...[
                ..._environmentTiles(rec),
              ] else if (rec.recordType == rust.RecordType.apiCredential) ...[
                ..._apiCredentialTiles(rec),
              ],

              ..._extraFieldTiles(rec),

              if (_attachments.isNotEmpty) ...[
                const SizedBox(height: 12),
                _AttachmentsCard(
                  attachments: _attachments,
                  onOpen: _openAttachment,
                ),
              ],

              if (rec.notes != null && rec.notes!.isNotEmpty)
                _macosFieldRow(
                  label: 'Notes',
                  isDark: isDark,
                  showDivider: false,
                  value: SelectableText(
                    rec.notes!,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: scheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                  ),
                ),

              if (userTags.isNotEmpty) ...[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in userTags)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: MacosUiTokens.pillFill(isDark),
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          border: Border.all(
                            color: MacosUiTokens.paneBorder(isDark),
                          ),
                        ),
                        child: Text(
                          t,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ],

              if (modifiedLabel.isNotEmpty) ...[
                const SizedBox(height: 18),
                Text(
                  modifiedLabel,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
