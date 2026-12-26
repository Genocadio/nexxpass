part of '../../screens/record_edit_screen.dart';

// Record editor: the mobile (Material) layout.

extension _RecordEditEditorView on _RecordEditScreenState {
  Widget _buildEditor(BuildContext context) {
    final isMacos = isMacOSUi;
    if (isMacos) {
      return _buildMacosUiRefEditor(context);
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primaryBlack = theme.colorScheme.primary;
    final onPrimaryBlack = theme.colorScheme.onPrimary;

    final isNew = widget.uuid == null;
    final String kindLabel = switch (_kind) {
      _RecordKind.card => 'card',
      _RecordKind.identity => 'identity',
      _RecordKind.authenticator => 'authenticator',
      _RecordKind.login => 'login',
      _RecordKind.secureNote => 'secure note',
      _RecordKind.sshKey => 'SSH key',
      _RecordKind.wifi => 'Wi-Fi',
      _RecordKind.database => 'database credential',
      _RecordKind.apiCredential => 'API credential',
      _RecordKind.environment => 'environment',
      _RecordKind.passkey => 'passkey',
    };
    final screenTitle = isNew ? 'Add $kindLabel' : 'Edit $kindLabel';
    final hasTotpData =
        _totpCtrl.text.trim().isNotEmpty ||
        _titleCtrl.text.trim().isNotEmpty ||
        _linkTarget != null;

    final isMacStandalone = !widget.embedded && isMacOSUi;

    final scaffold = Scaffold(
      backgroundColor: (widget.embedded || isMacStandalone)
          ? Colors.transparent
          : null,
      extendBodyBehindAppBar: !widget.embedded,
      appBar: AppBar(
        centerTitle: true,
        toolbarHeight: widget.embedded ? 54 : kToolbarHeight,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leadingWidth: widget.embedded ? 48 : 68,
        leading: widget.embedded
            ? IconButton(
                icon: const Icon(Icons.close_rounded),
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).maybePop(),
              )
            : Padding(
                padding: const EdgeInsets.only(left: 16),
                child: Center(
                  child: FloatingGlassIconButton(
                    icon: Icons.home_rounded,
                    tooltip: 'Home',
                    iconColor: primaryBlack,
                    onTap: () => Navigator.of(context).maybePop(),
                  ),
                ),
              ),
        title: widget.embedded
            ? Text(
                screenTitle,
                style: TextStyle(
                  color: primaryBlack,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              )
            : isNew
            ? Stack(
                alignment: Alignment.center,
                children: [
                  Opacity(
                    opacity: 0.0,
                    child: SizedBox(
                      width: 0,
                      height: 0,
                      child: Text(screenTitle),
                    ),
                  ),
                  _buildKindDropdown(context, isDark, primaryBlack),
                ],
              )
            : FloatingHeaderPill(title: screenTitle),
        actions: [
          if (_saving)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: RoundedSpinner(strokeWidth: 2),
              ),
            ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: widget.embedded
          ? null
          : _buildFloatingSaveButton(
              context,
              isDark,
              primaryBlack,
              onPrimaryBlack,
              hasTotpData,
            ),
      bottomNavigationBar: widget.embedded
          ? SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: Center(
                  child: _buildFloatingSaveButton(
                    context,
                    isDark,
                    primaryBlack,
                    onPrimaryBlack,
                    hasTotpData,
                  ),
                ),
              ),
            )
          : null,
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          14,
          widget.embedded ? 8 : floatingHeaderTopOffset(context),
          14,
          widget.embedded ? 12 : 84,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildFrostedSectionCard(
                  context: context,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_linkTarget == null) ...[
                        TextField(
                          controller: _titleCtrl,
                          decoration: InputDecoration(
                            labelText: _isAuthenticator
                                ? 'Title (optional)'
                                : 'Title *',
                          ),
                          onChanged: (_) => _setState(() {}),
                        ),
                        const SizedBox(height: 10),
                      ],
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, animation) {
                          return FadeTransition(
                            opacity: animation,
                            child: child,
                          );
                        },
                        child: KeyedSubtree(
                          key: ValueKey(_kind),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_isCard)
                                _buildCardFields()
                              else if (_isIdentity)
                                _buildIdentityFields()
                              else if (_isAuthenticator) ...[
                                _buildAuthenticatorFields(),
                                const SizedBox(height: 10),
                                Center(
                                  child: _linkTarget != null
                                      ? _buildLinkChip()
                                      : OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: primaryBlack,
                                            side: BorderSide(
                                              color: primaryBlack.withValues(
                                                alpha: 0.3,
                                              ),
                                            ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppRadius.md,
                                                  ),
                                            ),
                                          ),
                                          onPressed: _pickLinkTarget,
                                          icon: const Icon(Icons.link),
                                          label: const Text(
                                            'Link to an existing entry',
                                          ),
                                        ),
                                ),
                              ] else if (_kind == _RecordKind.secureNote)
                                _buildSecureNoteFields()
                              else if (_kind == _RecordKind.sshKey)
                                _buildSshKeyFields()
                              else if (_kind == _RecordKind.wifi)
                                _buildWifiFields()
                              else if (_kind == _RecordKind.database)
                                _buildDatabaseFields()
                              else if (_kind == _RecordKind.apiCredential)
                                _buildApiCredentialFields()
                              else if (_kind == _RecordKind.environment)
                                _buildEnvironmentFields()
                              else if (_isPasskey)
                                _buildPasskeyFields()
                              else
                                _buildLoginFields(),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!_isAuthenticator && !_isTypedNonLogin) ...[
                  const SizedBox(height: 10),
                  _buildFrostedSectionCard(
                    context: context,
                    child: _buildUriSection(),
                  ),
                ],
                const SizedBox(height: 10),
                _buildFrostedSectionCard(
                  context: context,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: _notesCtrl,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          labelText: 'Notes (optional)',
                          alignLabelWithHint: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      _buildFolderField(),
                    ],
                  ),
                ),
                if (widget.uuid != null) ...[
                  const SizedBox(height: 10),
                  _buildFrostedSectionCard(
                    context: context,
                    child: _buildAttachmentSection(),
                  ),
                ],
                if (_errorMessage != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.errorContainer
                          .withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: Theme.of(context).colorScheme.error
                            .withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _errorMessage!,
                            style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onErrorContainer,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (!isMacStandalone) return scaffold;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: MacosUiTokens.windowBackdropGradient(isDark),
      ),
      child: scaffold,
    );
  }
}
