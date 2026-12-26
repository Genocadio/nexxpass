part of '../../screens/record_edit_screen.dart';

// Record editor: the macOS layout.

extension _RecordEditMacosView on _RecordEditScreenState {
  Widget _buildMacosUiRefEditor(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);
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
      _RecordKind.environment => 'Environment',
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

    final kit = _MacosEditorKit(
      state: this,
      scheme: scheme,
      isDark: isDark,
      accent: accent,
    );
    final fieldInput = kit.fieldInput;
    final flatRow = kit.flatRow;
    final typeChip = kit.typeChip;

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
                        _RecordKind.environment,
                        CupertinoIcons.square_stack_3d_up,
                        'Environment',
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
                          color: MacosUiTokens.selectedPillFillOf(context),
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
                ..._buildMacosTypeFields(kit),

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
