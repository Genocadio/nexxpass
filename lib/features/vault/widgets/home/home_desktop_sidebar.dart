part of '../../screens/vault_home_screen.dart';

// Vault home: the macOS sidebar and its new-item popover.

extension _VaultHomeDesktopSidebar on _VaultHomeScreenState {
  Widget _buildUiRefMacosSidebar(
    BuildContext context,
    ColorScheme scheme, {
    required bool compact,
  }) {
    if (_currentTab == _HomeTab.settings) {
      return _buildDesktopSettingsSidebar(context, scheme);
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);
    final allRecords = ref.watch(recordsProvider);
    final favoriteCount = allRecords.where((r) => r.favorite).length;
    final syncState = SyncEngine.instance.stateNotifier.value;

    final typeScopes = <(String, String, IconData)>[
      ('passkey', 'Passkeys', CupertinoIcons.person_badge_plus),
      ('card', 'Cards', CupertinoIcons.creditcard),
      ('identity', 'Identities', CupertinoIcons.person_crop_rectangle),
      ('authenticator', '2FA Codes', CupertinoIcons.timer),
      ('secure_note', 'Notes', CupertinoIcons.doc_text),
      ('ssh_key', 'SSH Keys', CupertinoIcons.chevron_left_slash_chevron_right),
      ('wifi', 'Wi-Fi', CupertinoIcons.wifi),
      ('database', 'Databases', CupertinoIcons.cube_box),
      ('api_credential', 'API Keys', CupertinoIcons.slider_horizontal_3),
      ('environment', 'Environments', CupertinoIcons.square_stack_3d_up),
    ];

    final monitorIssueCount =
        _breachedRecords.length +
        (_passwordHealth?.weak.length ?? 0) +
        (_passwordHealth?.reusedCount ?? 0) +
        _expiring.length +
        _staleLogins.length;

    Widget navPill({
      required IconData icon,
      required String label,
      int? count,
      bool showAlertDot = false,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            hoverColor: MacosUiTokens.pillFill(isDark),
            child: compact
                ? Center(
                    child: Tooltip(
                      message: label,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          borderRadius: AppRadius.radiusSm,
                          color: selected
                              ? MacosUiTokens.selectedPillFillOf(context)
                              : Colors.transparent,
                        ),
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Icon(
                              icon,
                              size: 18,
                              color: selected
                                  ? accent
                                  : theme.colorScheme.onSurface.withValues(
                                      alpha: 0.82,
                                    ),
                            ),
                            if (showAlertDot)
                              Positioned(
                                top: 7,
                                right: 7,
                                child: Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: MacosUiTokens.statusRed(isDark),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  )
                : AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? MacosUiTokens.selectedPillFillOf(context)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          icon,
                          size: 16,
                          color: selected
                              ? accent
                              : theme.colorScheme.onSurface.withValues(
                                  alpha: 0.78,
                                ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: selected
                                  ? accent
                                  : theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                        if (count != null && count > 0)
                          Text(
                            '$count',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: selected
                                  ? accent
                                  : theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      );
    }

    String syncLabel() {
      if (!SettingsStore.syncEnabled) return 'Local vault';
      if (syncState == SyncState.syncing) return 'Syncing…';
      if (syncState == SyncState.offline) return 'Offline';
      if (syncState == SyncState.error) return 'Sync paused';
      return 'Synced';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // In expanded mode, clear the macOS traffic lights inside the floating sidebar card.
        // In compact mode, the full-width top bar above the 68px rail already clears them.
        if (!compact)
          const DesktopWindowDragRegion(child: SizedBox(height: 36)),
        Expanded(
          child: ListView(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 6 : 10,
              vertical: 4,
            ),
            children: [
              navPill(
                icon: Icons.key_rounded,
                label: 'All Items',
                count: allRecords.length,
                selected:
                    _currentTab == _HomeTab.vault &&
                    _currentFolder == null &&
                    _desktopScope == 'all',
                onTap: () => _openScopeDesktop('all'),
              ),
              navPill(
                icon: CupertinoIcons.star,
                label: 'Favorites',
                count: favoriteCount,
                selected:
                    _currentTab == _HomeTab.vault &&
                    _desktopScope == 'favorite',
                onTap: () => _openScopeDesktop('favorite'),
              ),
              if (!compact) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 16, 4, 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'FOLDERS',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.5,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      InkWell(
                        onTap: _createFolderFromHome,
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.radiusXs,
                            color: MacosUiTokens.pillFill(isDark),
                            border: Border.all(
                              color: MacosUiTokens.paneBorder(isDark),
                            ),
                          ),
                          child: Icon(
                            Icons.add_rounded,
                            size: 14,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                for (final folder in _folders)
                  navPill(
                    icon: CupertinoIcons.folder,
                    label: folder.name,
                    count: allRecords
                        .where((r) => r.folderUuid == folder.uuid)
                        .length,
                    selected:
                        _currentTab == _HomeTab.vault &&
                        _currentFolder == folder.uuid,
                    onTap: () => _openScopeDesktop('folder:${folder.uuid}'),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 16, 4, 4),
                  child: Text(
                    'CATEGORIES',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.5,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                for (final (scope, label, icon) in typeScopes)
                  if (allRecords.any((r) => r.recordType == scope))
                    navPill(
                      icon: icon,
                      label: label,
                      count: allRecords
                          .where((r) => r.recordType == scope)
                          .length,
                      selected:
                          _currentTab == _HomeTab.vault &&
                          _desktopScope == scope,
                      onTap: () => _openScopeDesktop(scope),
                    ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 16, 4, 4),
                  child: Text(
                    'SECURITY',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.5,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              if (compact) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 6,
                  ),
                  child: Divider(
                    height: 1,
                    color: MacosUiTokens.hairline(isDark),
                  ),
                ),
                for (final folder in _folders)
                  navPill(
                    icon: CupertinoIcons.folder,
                    label: folder.name,
                    selected:
                        _currentTab == _HomeTab.vault &&
                        _currentFolder == folder.uuid,
                    onTap: () => _openScopeDesktop('folder:${folder.uuid}'),
                  ),
                navPill(
                  icon: Icons.add_rounded,
                  label: 'New folder',
                  selected: false,
                  onTap: _createFolderFromHome,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 6,
                  ),
                  child: Divider(
                    height: 1,
                    color: MacosUiTokens.hairline(isDark),
                  ),
                ),
              ],
              navPill(
                icon: CupertinoIcons.shield,
                label: 'Password Monitor',
                count: monitorIssueCount,
                showAlertDot: monitorIssueCount > 0,
                selected: _currentTab == _HomeTab.monitor,
                onTap: () {
                  _setState(() => _currentTab = _HomeTab.monitor);
                  _loadMonitorData(ref.read(recordsProvider));
                },
              ),
              if (_trashCount > 0)
                navPill(
                  icon: CupertinoIcons.trash,
                  label: 'Recently Deleted',
                  count: _trashCount,
                  selected: _currentTab == _HomeTab.trash,
                  onTap: () => _setState(() => _currentTab = _HomeTab.trash),
                ),
            ],
          ),
        ),
        // Bottom Sync status + Settings + Lock footer (matching Vault.png)
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
          child: compact
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildMacNoticesButton(isDark, size: 32),
                    IconButton(
                      tooltip: syncLabel(),
                      icon: const Icon(CupertinoIcons.cloud, size: 17),
                      onPressed: () => _setState(() {
                        _currentTab = _HomeTab.settings;
                        _desktopSettingsCategory = SettingsCategory.sync;
                      }),
                    ),
                    IconButton(
                      tooltip: 'Settings',
                      icon: const Icon(CupertinoIcons.settings, size: 17),
                      onPressed: () =>
                          _setState(() => _currentTab = _HomeTab.settings),
                    ),
                    IconButton(
                      tooltip: 'Lock Vault',
                      icon: const Icon(CupertinoIcons.lock, size: 17),
                      onPressed: _lockVaultAction,
                    ),
                  ],
                )
              : Row(
                  children: [
                    _buildMacNoticesButton(isDark, size: 28),
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        onTap: () => _setState(() {
                          _currentTab = _HomeTab.settings;
                          _desktopSettingsCategory = SettingsCategory.sync;
                        }),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          child: ValueListenableBuilder<SyncState>(
                            valueListenable: SyncEngine.instance.stateNotifier,
                            builder: (_, _, _) => Row(
                              children: [
                                Icon(
                                  CupertinoIcons.cloud,
                                  size: 14,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    syncLabel(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Settings',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(CupertinoIcons.settings, size: 16),
                      onPressed: () =>
                          _setState(() => _currentTab = _HomeTab.settings),
                    ),
                    IconButton(
                      tooltip: 'Lock Vault',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(CupertinoIcons.lock, size: 16),
                      onPressed: _lockVaultAction,
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  void _showUiRefNewItemPopover(
    BuildContext context, {
    bool asDropdown = true,
  }) {
    if (_foldersLoaded && _folders.isEmpty) {
      _showFolderRequiredSheet(
        onFolderCreated: () =>
            _showUiRefNewItemPopover(context, asDropdown: asDropdown),
      );
      return;
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sidebarWidth = _isCompactDesktopSidebar(context) ? 68.0 : 224.0;
    const items = <(String, String, IconData)>[
      ('login', 'Login', Icons.key_rounded),
      ('card', 'Payment Card', CupertinoIcons.creditcard),
      ('identity', 'Identity', CupertinoIcons.person_crop_rectangle),
      ('authenticator', 'Authenticator\n(2FA)', CupertinoIcons.timer),
      ('wifi', 'Wi-Fi', CupertinoIcons.wifi),
      ('ssh_key', 'SSH Key', CupertinoIcons.chevron_left_slash_chevron_right),
      ('api_credential', 'API Key', CupertinoIcons.slider_horizontal_3),
      ('secure_note', 'Secure Note', CupertinoIcons.doc_text),
      ('database', 'Database', CupertinoIcons.cube_box),
      ('environment', 'Environment', CupertinoIcons.square_stack_3d_up),
    ];

    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.30 : 0.14),
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final card = Material(
          color: Colors.transparent,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
              child: Container(
                width: 340,
                padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppPalette.surfaceDark.withValues(alpha: 0.92)
                      : Colors.white.withValues(alpha: 0.90),
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.45 : 0.14,
                      ),
                      blurRadius: 32,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GridView.count(
                      crossAxisCount: 3,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: 0.96,
                      children: [
                        for (final (type, label, icon) in items)
                          InkWell(
                            borderRadius: BorderRadius.circular(AppRadius.md),
                            hoverColor: MacosUiTokens.selectedPillFillOf(
                              context,
                            ),
                            onTap: () {
                              Navigator.of(dialogContext).pop();
                              _setState(() {
                                _desktopEditingUuid = null;
                                _desktopEditorKind = type;
                              });
                            },
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    borderRadius: AppRadius.radiusSm,
                                    color: MacosUiTokens.pillFill(isDark),
                                    border: Border.all(
                                      color: MacosUiTokens.paneBorder(isDark),
                                    ),
                                  ),
                                  child: Icon(
                                    icon,
                                    color: theme.colorScheme.onSurface,
                                    size: 20,
                                  ),
                                ),
                                const SizedBox(height: 7),
                                Text(
                                  label,
                                  textAlign: TextAlign.center,
                                  maxLines: 2,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    height: 1.2,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Choose an item type to add to your vault',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 11.5,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        if (asDropdown) {
          return Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: EdgeInsets.only(top: 66, left: sidebarWidth + 18),
              child: card,
            ),
          );
        }
        return Center(child: card);
      },
    );
  }
}
