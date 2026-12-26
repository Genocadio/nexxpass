part of '../../screens/vault_home_screen.dart';

// Vault home: generator and settings tabs, desktop settings sidebar and
// sync promotion.

extension _VaultHomeSettings on _VaultHomeScreenState {
  Widget _buildGeneratorTab() {
    final headerOffset = floatingHeaderTopOffset(context);
    return Stack(
      children: [
        Positioned.fill(
          child: PasswordGeneratorScreen(
            showAppBar: false,
            padding: EdgeInsets.fromLTRB(16, headerOffset, 16, 96),
          ),
        ),
        const Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: FloatingPillHeader(title: 'Generator'),
        ),
      ],
    );
  }

  // ── 4. SETTINGS TAB ──────────────────────────────────────────────────────

  Widget _buildSettingsTab() {
    final headerOffset = floatingHeaderTopOffset(context);
    return Stack(
      children: [
        Positioned.fill(
          child: SettingsScreen(
            showAppBar: false,
            padding: EdgeInsets.fromLTRB(0, headerOffset, 0, 96),
          ),
        ),
        const Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: FloatingPillHeader(title: 'Settings'),
        ),
      ],
    );
  }

  // ── DESKTOP SYSTEM SETTINGS (MACOS DUAL-PANE SPLIT VIEW) ──────────────────

  Widget _buildDesktopSettingsSidebar(
    BuildContext context,
    ColorScheme scheme,
  ) {
    final compact = _isCompactDesktopSidebar(context);
    // Without an Apple certificate macOS has no system AutoFill to set up.
    final showAutofill = ref.watch(systemAutofillAvailableProvider);
    final settingsItems = [
      _buildSettingsSidebarItem(
        category: SettingsCategory.preferences,
        icon: CupertinoIcons.sun_min,
        badgeColor: scheme.onSurface,
        title: 'General',
        scheme: scheme,
      ),
      _buildSettingsSidebarItem(
        category: SettingsCategory.security,
        icon: CupertinoIcons.lock,
        badgeColor: scheme.onSurface,
        title: 'Security',
        scheme: scheme,
      ),
      _buildSettingsSidebarItem(
        category: SettingsCategory.sync,
        icon: CupertinoIcons.cloud,
        badgeColor: scheme.onSurface,
        title: 'Sync',
        scheme: scheme,
      ),
      if (showAutofill)
        _buildSettingsSidebarItem(
          category: SettingsCategory.autofill,
          icon: CupertinoIcons.doc_plaintext,
          badgeColor: scheme.onSurface,
          title: 'AutoFill',
          scheme: scheme,
        ),
      _buildSettingsSidebarItem(
        category: SettingsCategory.browserExtension,
        icon: CupertinoIcons.globe,
        badgeColor: scheme.onSurface,
        title: 'Browsers',
        scheme: scheme,
      ),
      _buildSettingsSidebarItem(
        category: SettingsCategory.sshAgent,
        icon: CupertinoIcons.chevron_left_slash_chevron_right,
        badgeColor: scheme.onSurface,
        title: 'SSH Agent',
        scheme: scheme,
      ),
      _buildSettingsSidebarItem(
        category: SettingsCategory.cliAgent,
        icon: CupertinoIcons.command,
        badgeColor: scheme.onSurface,
        title: 'Command Line',
        scheme: scheme,
      ),
      _buildSettingsSidebarItem(
        category: SettingsCategory.importExport,
        icon: CupertinoIcons.arrow_up_arrow_down,
        badgeColor: scheme.onSurface,
        title: 'Import & Export',
        scheme: scheme,
      ),
      _buildSettingsSidebarItem(
        category: SettingsCategory.about,
        icon: CupertinoIcons.info_circle,
        badgeColor: scheme.onSurface,
        title: 'About',
        scheme: scheme,
      ),
    ];

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const DesktopWindowDragRegion(child: SizedBox(height: 44)),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            children: settingsItems,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _setState(() => _currentTab = _HomeTab.vault),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              hoverColor: MacosUiTokens.pillFill(isDark),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 0 : 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: MacosUiTokens.pillFill(isDark),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
                ),
                child: compact
                    ? Center(
                        child: Tooltip(
                          message: 'Back to Vault',
                          child: Icon(
                            CupertinoIcons.chevron_left,
                            size: 16,
                            color: accent,
                          ),
                        ),
                      )
                    : Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            CupertinoIcons.chevron_left,
                            size: 14,
                            color: accent,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              'Back to Vault',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: accent,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSettingsSidebarItem({
    required SettingsCategory category,
    required IconData icon,
    required Color badgeColor,
    required String title,
    required ColorScheme scheme,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accentOf(context);
    final isSelected = _desktopSettingsCategory == category;
    final compact = _isCompactDesktopSidebar(context);

    final tile = Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          hoverColor: MacosUiTokens.pillFill(isDark),
          onTap: () {
            _setState(() {
              _desktopSettingsCategory = category;
            });
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 0 : 12,
              vertical: 8,
            ),
            decoration: BoxDecoration(
              color: isSelected
                  ? MacosUiTokens.selectedPillFillOf(context)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: compact
                ? Center(
                    child: Icon(
                      icon,
                      size: 17,
                      color: isSelected ? accent : theme.colorScheme.onSurface,
                    ),
                  )
                : Row(
                    children: [
                      Icon(
                        icon,
                        size: 16,
                        color: isSelected
                            ? accent
                            : theme.colorScheme.onSurface.withValues(
                                alpha: 0.78,
                              ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: isSelected
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: isSelected
                                ? accent
                                : theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
    return compact ? Tooltip(message: title, child: tile) : tile;
  }

  Widget _buildDesktopSettingsContent(
    BuildContext context,
    ColorScheme scheme,
  ) {
    final syncEnabled = ref.watch(syncEnabledProvider);

    final Widget activeScreen = switch (_desktopSettingsCategory) {
      SettingsCategory.security => const SecuritySettingsScreen(
        showAppBar: false,
      ),
      SettingsCategory.sync =>
        syncEnabled
            ? const SyncSettingsScreen(showAppBar: false)
            : _buildDesktopSyncPromo(context, scheme),
      SettingsCategory.preferences => const PreferencesSettingsScreen(
        showAppBar: false,
      ),
      SettingsCategory.importExport => const ImportExportSettingsScreen(
        showAppBar: false,
      ),
      // A menu command or saved state can still ask for AutoFill on a copy
      // that hides it: the Browsers page is where filling is set up there.
      SettingsCategory.autofill =>
        ref.watch(systemAutofillAvailableProvider)
            ? const AutofillSettingsScreen(showAppBar: false)
            : const BrowserExtensionSettingsScreen(showAppBar: false),
      SettingsCategory.browserExtension => const BrowserExtensionSettingsScreen(
        showAppBar: false,
      ),
      SettingsCategory.sshAgent => const SshAgentSettingsScreen(),
      SettingsCategory.cliAgent => const CliAgentSettingsScreen(),
      SettingsCategory.about => const AboutSettingsScreen(showAppBar: false),
    };

    return KeyedSubtree(
      key: ValueKey(_desktopSettingsCategory),
      child: activeScreen,
    );
  }

  Widget _buildDesktopSyncPromo(BuildContext context, ColorScheme scheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      children: [
        FrostedSettingsCard(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: AppColors.success.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                    child: const Icon(
                      Icons.cloud_sync_outlined,
                      color: AppColors.success,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Local Vault (Cloud Sync Disabled)',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Your encrypted vault is stored solely on this device.',
                          style: TextStyle(
                            fontSize: 13,
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.6)
                                : Colors.black.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Text(
                'With NexxPass Cloud Sync, your vault is protected by zero-knowledge end-to-end encryption. Your master password and private encryption keys never leave your device unencrypted.',
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.45,
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.75)
                      : Colors.black.withValues(alpha: 0.75),
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                icon: const Icon(Icons.sync_rounded, size: 18),
                label: const Text('Set Up Cloud Sync'),
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.primary,
                  foregroundColor: scheme.onPrimary,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                ),
                onPressed: () async {
                  final completed = await Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (ctx) => const SyncSetupWizardScreen(),
                    ),
                  );
                  if (completed == true) {
                    ref.read(syncEnabledProvider.notifier).state = true;
                  }
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}
