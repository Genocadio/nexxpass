part of '../../screens/vault_home_screen.dart';

// Vault home: the desktop layout shell, main content and empty detail.

extension _VaultHomeDesktopLayout on _VaultHomeScreenState {
  void _toggleDesktopSidebar() {
    _setState(() {
      _desktopSidebarOpen = !_desktopSidebarOpen;
      SettingsStore.desktopSidebarCollapsed = !_desktopSidebarOpen;
    });
  }

  void _openScopeDesktop(String scope) {
    _setState(() {
      _desktopScope = scope;
      _currentTab = _HomeTab.vault;
      if (scope.startsWith('folder:')) {
        _currentFolder = scope.substring(7);
        ref.read(recordTypeFilterProvider.notifier).state = null;
      } else if (scope == 'all') {
        _currentFolder = null;
        ref.read(recordTypeFilterProvider.notifier).state = null;
      } else {
        _currentFolder = null;
        ref.read(recordTypeFilterProvider.notifier).state = scope;
      }
    });
  }

  Widget _buildDesktopLayout(BuildContext context, ColorScheme scheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return CallbackShortcuts(
      bindings: {
        // Toggle Settings (⌘, / Ctrl+,)
        const SingleActivator(LogicalKeyboardKey.comma, meta: true): () {
          _setState(() {
            _currentTab = _currentTab == _HomeTab.settings
                ? _HomeTab.vault
                : _HomeTab.settings;
          });
        },
        const SingleActivator(LogicalKeyboardKey.comma, control: true): () {
          _setState(() {
            _currentTab = _currentTab == _HomeTab.settings
                ? _HomeTab.vault
                : _HomeTab.settings;
          });
        },

        // Search (⌘F / Ctrl+F)
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () {
          if (_currentTab != _HomeTab.vault) {
            _setState(() => _currentTab = _HomeTab.vault);
          }
          _searchFocusNode.requestFocus();
        },
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          if (_currentTab != _HomeTab.vault) {
            _setState(() => _currentTab = _HomeTab.vault);
          }
          _searchFocusNode.requestFocus();
        },

        // New Item (⌘N / Ctrl+N)
        const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () {
          _showAddSheet();
        },
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () {
          _showAddSheet();
        },

        // Lock Vault (⌘L / Ctrl+L)
        const SingleActivator(LogicalKeyboardKey.keyL, meta: true): () {
          _lockVaultAction();
        },
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): () {
          _lockVaultAction();
        },

        // Refresh Vault Records (⌘R / Ctrl+R)
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true): () {
          _refreshList();
        },
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
          _refreshList();
        },

        // Tab 1: All Vault Items (⌘1 / Ctrl+1)
        const SingleActivator(LogicalKeyboardKey.digit1, meta: true): () {
          _openScopeDesktop('all');
        },
        const SingleActivator(LogicalKeyboardKey.digit1, control: true): () {
          _openScopeDesktop('all');
        },

        // Tab 2: Security Health / Monitor (⌘2 / Ctrl+2)
        const SingleActivator(LogicalKeyboardKey.digit2, meta: true): () {
          _setState(() {
            _currentTab = _HomeTab.monitor;
          });
          _loadMonitorData(ref.read(recordsProvider));
        },
        const SingleActivator(LogicalKeyboardKey.digit2, control: true): () {
          _setState(() {
            _currentTab = _HomeTab.monitor;
          });
          _loadMonitorData(ref.read(recordsProvider));
        },

        // Tab 3: Password Generator Dialog (⌘3 / Ctrl+3)
        const SingleActivator(LogicalKeyboardKey.digit3, meta: true): () {
          _showFloatingGeneratorDialog();
        },
        const SingleActivator(LogicalKeyboardKey.digit3, control: true): () {
          _showFloatingGeneratorDialog();
        },

        // Toggle Sidebar (⌘\ / Ctrl+\)
        const SingleActivator(LogicalKeyboardKey.backslash, meta: true): () {
          _toggleDesktopSidebar();
        },
        const SingleActivator(LogicalKeyboardKey.backslash, control: true): () {
          _toggleDesktopSidebar();
        },

        // Close selected record detail (⌘W / Ctrl+W)
        const SingleActivator(LogicalKeyboardKey.keyW, meta: true): () {
          if (_selectedRecordUuid != null) {
            _setState(() => _selectedRecordUuid = null);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () {
          if (_selectedRecordUuid != null) {
            _setState(() => _selectedRecordUuid = null);
          }
        },

        // Escape: Back / Unfocus / Dismiss
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_currentTab == _HomeTab.settings) {
            _setState(() {
              _currentTab = _HomeTab.vault;
            });
          } else if (_searchController.text.isNotEmpty ||
              _searchFocusNode.hasFocus) {
            _searchController.clear();
            ref.read(searchQueryProvider.notifier).state = '';
            _searchFocusNode.unfocus();
            _setState(() {});
          } else if (_selectedRecordUuid != null) {
            _setState(() {
              _selectedRecordUuid = null;
            });
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: MacosUiTokens.canvasBackground(isDark),
          body: DecoratedBox(
            decoration: BoxDecoration(
              gradient: MacosUiTokens.windowBackdropGradient(isDark),
            ),
            child: Builder(
              builder: (context) {
                final isCompact = _isCompactDesktopSidebar(context);
                if (isCompact) {
                  final compactTitle = _currentTab == _HomeTab.monitor
                      ? 'Password Monitor'
                      : _currentTab == _HomeTab.settings
                      ? 'Settings'
                      : 'Vault';
                  return Column(
                    children: [
                      // Full-width top bar clears macOS traffic lights cleanly above the 68px icon rail
                      DesktopWindowDragRegion(
                        child: SizedBox(
                          height: 42,
                          child: Center(
                            child: Text(
                              compactTitle,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurface.withValues(alpha: 0.78),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              width: 68,
                              decoration: BoxDecoration(
                                border: Border(
                                  right: BorderSide(
                                    color: MacosUiTokens.hairline(isDark),
                                    width: 1.0,
                                  ),
                                ),
                              ),
                              child: _buildUiRefMacosSidebar(
                                context,
                                scheme,
                                compact: true,
                              ),
                            ),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  10,
                                  0,
                                  10,
                                  10,
                                ),
                                child: Column(
                                  children: [
                                    const SyncConflictBanner(),
                                    Expanded(
                                      child: _buildDesktopMainContent(
                                        context,
                                        scheme,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                }

                // Expanded mode: floating rounded sidebar pane matching Vault.png & Vault · dark.png
                return Padding(
                  padding: const EdgeInsets.all(MacosUiTokens.windowInset),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 224,
                        child: MacosFloatingPane(
                          isSidebar: true,
                          child: _buildUiRefMacosSidebar(
                            context,
                            scheme,
                            compact: false,
                          ),
                        ),
                      ),
                      const SizedBox(width: MacosUiTokens.windowInset),
                      Expanded(
                        child: Column(
                          children: [
                            const SyncConflictBanner(),
                            Expanded(
                              child: _buildDesktopMainContent(context, scheme),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  void _showFloatingGeneratorDialog() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.30 : 0.14),
      builder: (ctx) {
        return Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.only(top: 66, left: 260),
            child: Material(
              color: Colors.transparent,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                  child: Container(
                    width: 380,
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppPalette.surfaceDark.withValues(alpha: 0.92)
                          : Colors.white.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      border: Border.all(
                        color: MacosUiTokens.paneBorder(isDark),
                        width: 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: isDark ? 0.45 : 0.16,
                          ),
                          blurRadius: 40,
                          offset: const Offset(0, 14),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.all(18),
                    child: const _DesktopCompactGenerator(),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  bool _isCompactDesktopSidebar(BuildContext context) =>
      !_desktopSidebarOpen || MediaQuery.sizeOf(context).width < 960;

  Widget _buildDesktopMainContent(BuildContext context, ColorScheme scheme) {
    Widget wrapFloating(Widget child) => MacosFloatingPane(
      child: Column(
        children: [
          const DesktopWindowDragRegion(child: SizedBox(height: 12)),
          Expanded(child: child),
        ],
      ),
    );
    return switch (_currentTab) {
      _HomeTab.settings => wrapFloating(
        _buildDesktopSettingsContent(context, scheme),
      ),
      _HomeTab.monitor => wrapFloating(_buildMonitorTab()),
      _HomeTab.generator => wrapFloating(
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: _buildGeneratorTab(),
          ),
        ),
      ),
      _HomeTab.vault => _buildDesktopVaultPanes(context, scheme),
      _HomeTab.trash =>
        isMacOSUi
            ? TrashScreen(embedded: true, onRestored: _afterTrashChange)
            : wrapFloating(
                TrashScreen(embedded: true, onRestored: _afterTrashChange),
              ),
    };
  }

  Widget _buildDesktopEmptyDetail(BuildContext context, ColorScheme scheme) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppLogo(size: 64, withContainer: false),
            const SizedBox(height: 20),
            Text(
              'No Item Selected',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                fontSize: 17,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Select an item from the list to view its details,\nor create a new item to save credentials.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 13,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              icon: const Icon(Icons.add_rounded, size: 17),
              label: const Text(
                'New Item',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: MacosUiTokens.accent(
                  theme.brightness == Brightness.dark,
                ),
                foregroundColor: MacosUiTokens.onAccent(
                  theme.brightness == Brightness.dark,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 11,
                ),
                shape: const RoundedRectangleBorder(
                  borderRadius: AppRadius.radiusSm,
                ),
              ),
              onPressed: () =>
                  _showUiRefNewItemPopover(context, asDropdown: false),
            ),
          ],
        ),
      ),
    );
  }

  // ── 1. VAULT TAB ─────────────────────────────────────────────────────────

  /// The vault tab opens on a dashboard. Every scope is a card that pushes
  /// its own list page — records are never rendered underneath the grid, so
  /// a list starts at its first row instead of below a screen of cards.
  Widget _buildVaultTab() {
    final scheme = Theme.of(context).colorScheme;
    final scope = _listScope;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) {
        return FadeTransition(opacity: animation, child: child);
      },
      child: KeyedSubtree(
        key: ValueKey(scope ?? 'dashboard'),
        child: scope == null
            ? _buildDashboard(scheme)
            : _buildListPage(scope, scheme),
      ),
    );
  }

  // ── 1a. DASHBOARD ────────────────────────────────────────────────────────
}
