import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/vault_errors.dart';
import '../../../core/rust_api.dart' as rust;
import '../../../core/utils/perf_log.dart';
import '../../../services/breach_check_service.dart';
import '../../../services/clipboard_service.dart';
import '../../../services/favicon_cache.dart';
import '../../../services/sync/sync_conflict_service.dart';
import '../../../services/sync/sync_engine.dart';
import '../../../services/system_theme_service.dart';
import '../../../services/usage_service.dart';
import '../../../services/platform_service.dart';
import '../../../services/vault_service.dart';
import '../../../core/constants/settings_store.dart';
import '../../../widgets/app_dock.dart';
import '../../../widgets/app_logo.dart';
import '../../../widgets/floating_pill_header.dart';
import '../../../widgets/new_folder_dialog.dart';
import '../../../widgets/totp_list_code.dart';
import '../../../app/auto_lock_guard.dart';
import '../../../app/tokens.dart';
import '../../../app/vault_lock.dart';
import '../../../widgets/vault_favicon.dart';
import '../../autofill/autofill_bridge.dart';
import '../../autofill/autofill_platform_service.dart';
import '../../autofill/screens/autofill_settings_screen.dart';
import '../../password_generator/screens/password_generator_screen.dart';
import '../../settings/providers/settings_provider.dart';
import '../../settings/screens/settings_screen.dart';
import '../../cli_agent/cli_agent_settings_screen.dart';
import '../../ssh_agent/ssh_agent_settings_screen.dart';
import '../../settings/widgets/settings_frosted_widgets.dart';
import '../providers/vault_provider.dart';
import '../widgets/sync_conflict_banner.dart';
import '../widgets/sync_conflict_dialog.dart';
import 'record_detail_screen.dart';
import 'trash_screen.dart';
import 'record_edit_screen.dart';
import '../../../widgets/desktop_title_bar.dart';
import '../../../widgets/macos_ui_ref_kit.dart';
import '../../../core/utils/platform_ui.dart';
import '../../../widgets/app_toast.dart';
import '../../../widgets/rounded_spinner.dart';

part '../widgets/home/home_data.dart';
part '../widgets/home/home_monitor_data.dart';
part '../widgets/home/home_add_and_saves.dart';
part '../widgets/home/home_desktop_layout.dart';
part '../widgets/home/home_desktop_sidebar.dart';
part '../widgets/home/home_desktop_panes.dart';
part '../widgets/home/home_notices.dart';
part '../widgets/home/home_dashboard.dart';
part '../widgets/home/home_list_page.dart';
part '../widgets/home/home_folders.dart';
part '../widgets/home/home_folder_menu.dart';
part '../widgets/home/home_monitor_macos.dart';
part '../widgets/home/home_monitor_macos_entries.dart';
part '../widgets/home/home_monitor_tab.dart';
part '../widgets/home/home_monitor_details.dart';
part '../widgets/home/home_settings.dart';
part '../widgets/home/home_monitor_widgets.dart';
part '../widgets/home/home_add_panel.dart';
part '../widgets/home/home_compact_generator.dart';
part '../widgets/home/home_record_cards.dart';

/// Navigation tabs on the home screen single dock.
/// `trash` is a desktop section only (beside the sidebar); on phones
/// Recently Deleted is a pushed page.
enum _HomeTab { vault, monitor, generator, settings, trash }

enum _MonitorCategory { leaked, weak, reused, stale, expiring, noTwoFactor }

/// Skips live `BackdropFilter` on Android where full-screen GPU framebuffer
/// readbacks cause 20-50 ms raster spikes during scrolling and sheet transitions.
Widget _maybeBlur({required double sigma, required Widget child}) {
  if (!kIsWeb && Platform.isAndroid) return child;
  return BackdropFilter(
    filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
    child: child,
  );
}

/// Every dashboard card, in the order the grid shows them.
const _dashboardScopes = <String>[
  'all',
  'favorite',
  'login',
  'passkey',
  'card',
  'identity',
  'authenticator',
  'secure_note',
  'ssh_key',
  'wifi',
  'database',
  'api_credential',
  'environment',
];

/// The label a scope wears — as a card and as the list page's title.
/// Icon, label and tone for a dashboard card.
(String, IconData, Color) _scopeMeta(
  String scope,
  ColorScheme scheme,
) => switch (scope) {
  'all' => ('All', CupertinoIcons.square_grid_2x2, scheme.onSurfaceVariant),
  'favorite' => ('Favorites', CupertinoIcons.star_fill, AppColors.favorite),
  'login' => ('Logins', CupertinoIcons.person_crop_circle, scheme.onSurface),
  'passkey' => ('Passkeys', CupertinoIcons.person_badge_plus, scheme.onSurface),
  'card' => ('Cards', CupertinoIcons.creditcard, scheme.onSurface),
  'identity' => (
    'Identities',
    CupertinoIcons.person_crop_rectangle,
    scheme.tertiary,
  ),
  'authenticator' => ('2FA', CupertinoIcons.timer, scheme.onSurface),
  'secure_note' => ('Secure notes', CupertinoIcons.doc_text, scheme.onSurface),
  'ssh_key' => (
    'SSH keys',
    CupertinoIcons.chevron_left_slash_chevron_right,
    scheme.onSurface,
  ),
  'wifi' => ('Wi-Fi', CupertinoIcons.wifi, scheme.onSurface),
  'database' => ('Databases', CupertinoIcons.cube_box, scheme.onSurface),
  'api_credential' => (
    'API',
    CupertinoIcons.slider_horizontal_3,
    scheme.onSurface,
  ),
  'environment' => (
    'Environments',
    CupertinoIcons.square_stack_3d_up,
    scheme.onSurface,
  ),
  _ => ('Records', CupertinoIcons.folder, scheme.onSurface),
};

String _recordTypeLabel(String type) => switch (type) {
  'card' => 'Card',
  'identity' => 'Identity',
  'secure_note' => 'Secure note',
  'ssh_key' => 'SSH key',
  'wifi' => 'Wi-Fi',
  'database' => 'Database',
  'api_credential' => 'API credential',
  'environment' => 'Environment',
  'authenticator' => 'Authenticator',
  'passkey' => 'Passkey',
  _ => 'Login',
};

class VaultHomeScreen extends ConsumerStatefulWidget {
  const VaultHomeScreen({super.key});

  @override
  ConsumerState<VaultHomeScreen> createState() => _VaultHomeScreenState();
}

class _VaultHomeScreenState extends ConsumerState<VaultHomeScreen> {
  static const _searchDebounceDuration = Duration(milliseconds: 100);

  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _monitorSearchController = TextEditingController();
  final _monitorSearchFocusNode = FocusNode();
  Timer? _searchDebounce;
  bool _listSearchExpanded = false;
  bool _dashboardSearchExpanded = false;
  bool _monitorSearchExpanded = false;
  String _monitorSearchQuery = '';
  bool _monitorSortByName = false;
  bool _noticeCardVisible = false;
  String _lastNoticeSignature = '';
  Timer? _noticeAutoCollapseTimer;
  _HomeTab _currentTab = _HomeTab.vault;

  void _setSearchQuery(String query, {bool immediate = false}) {
    _searchDebounce?.cancel();
    if (immediate || query.isEmpty) {
      ref.read(searchQueryProvider.notifier).state = query;
      return;
    }
    _searchDebounce = Timer(_searchDebounceDuration, () {
      if (!mounted) return;
      ref.read(searchQueryProvider.notifier).state = query;
    });
  }

  /// macOS desktop layout state
  bool _desktopSidebarOpen = !SettingsStore.desktopSidebarCollapsed;
  String? _selectedRecordUuid;
  String? _desktopEditorKind;
  String? _desktopEditingUuid;
  bool get _isDesktopEditorActive =>
      _desktopEditorKind != null || _desktopEditingUuid != null;
  String _desktopScope = 'all';
  SettingsCategory _desktopSettingsCategory = SettingsCategory.preferences;

  Future<void> _lockVaultAction() async {
    await closeVaultSession();
    if (mounted) {
      finishVaultLock(ref.read);
    }
  }

  /// Loading state for the vault list.
  bool _loading = true;

  /// Monitor state.
  rust.PasswordHealth? _passwordHealth;
  bool _loadingMonitor = false;
  _MonitorCategory? _monitorCategory;
  String? _selectedMonitorRecordUuid;

  /// Memoized single-pass dashboard stats keyed by `(recordsProvider identity, _currentFolder)`
  /// so unrelated rebuilds do 0 work instead of 12x O(n) scans + O(n log n) sort.
  List<rust.RecordListItem>? _cachedDashboardAll;
  String? _cachedDashboardFolder;
  Map<String, int> _cachedDashboardCounts = const {};
  List<rust.RecordListItem> _cachedDashboardRecent = const [];

  /// Set when records change while an audit is still running, so the newer
  /// state is audited instead of dropped on the floor.
  bool _monitorAuditQueued = false;
  List<rust.RecordListItem> _staleLogins = [];

  /// Cards, passports and licences expiring within 30 days (expired ones
  /// included) — computed in Rust from the encrypted payloads.
  List<rust.ExpiringItem> _expiring = [];
  List<BreachedRecord> _breachedRecords = const [];
  bool _scanningBreaches = false;
  DateTime? _lastBreachScan;
  bool _breachScanHadErrors = false;
  Timer? _autoBreachTimer;
  Timer? _periodicBreachTimer;
  Map<String, _RecordWarningInfo> _recordWarnings = const {};

  /// The folder tree behind the vault tab's chips, and the folder currently
  /// being browsed (`null` = every live record).
  List<rust.Folder> _folders = [];

  /// False until the first folder read settles — until then the pill and the
  /// folder-dependent empty state stay out of the way rather than flashing
  /// an "Add folder" state at a vault that has folders.
  bool _foldersLoaded = false;
  final Set<String> _favoriteFolderUuids = {};
  String? _currentFolder;

  /// Re-entrancy guard for [_migrateRootRecords] — folder loads and record
  /// publishes both trigger it, and one pass at a time is enough.
  bool _rootMigrationRunning = false;

  /// `null` while the vault tab is showing the dashboard; otherwise the scope
  /// of the list page that was opened from a dashboard card (`'all'`,
  /// `'favorite'` or a record type). The list lives on its own page, never
  /// below the dashboard, so tapping a card lands on the first row.
  String? _listScope;

  /// Rows currently sitting in Recently deleted — the dashboard only offers
  /// the card while there is something in it to look at.
  int _trashCount = 0;

  /// Items by last use (copy, fill, open site), newest first: what the
  /// Recent strip and the macOS list's Recent section show.
  List<String> _recentUsedIds = const [];

  void _onUsageChanged() => unawaited(_loadRecentUsed());

  /// Part-file extensions cannot call the protected [setState]; they call
  /// this instead.
  void _setState(VoidCallback fn) => setState(fn);

  @override
  void initState() {
    super.initState();
    UsageService.instance.changes.addListener(_onUsageChanged);
    unawaited(_loadRecentUsed());
    // The default folder is created once, when the vault is. Deleting it is
    // a real decision: nothing here brings it back, so a vault that ends up
    // with no folder at all simply shows the "Add folder" state.
    //
    // Folders gate the header and the empty state, so read them straight
    // away — alongside the records, not after them.
    unawaited(_loadFolders());
    _loadRecords();
    SyncEngine.instance.syncRevisionNotifier.addListener(
      _onSyncRevisionChanged,
    );
    SystemThemeService.onMenuCommand = _handleMacMenuCommand;
    if (SettingsStore.syncEnabled) {
      unawaited(SyncEngine.instance.triggerSync(silent: true));
    }
  }

  void _handleMacMenuCommand(String command) {
    if (!mounted) return;
    switch (command) {
      case 'new_item':
        _showAddSheet();
      case 'generator':
        _showFloatingGeneratorDialog();
      case 'search':
        if (_currentTab != _HomeTab.vault) {
          setState(() => _currentTab = _HomeTab.vault);
        }
        _searchFocusNode.requestFocus();
      case 'toggle_sidebar':
        _toggleDesktopSidebar();
      case 'view_all':
        _openScopeDesktop('all');
      case 'view_favorites':
        _openScopeDesktop('favorite');
      case 'view_monitor':
        setState(() => _currentTab = _HomeTab.monitor);
        _loadMonitorData(ref.read(recordsProvider));
      case 'refresh':
        _refreshList();
      case 'lock_vault':
        _lockVaultAction();
      case 'settings':
        setState(() {
          _currentTab = _currentTab == _HomeTab.settings
              ? _HomeTab.vault
              : _HomeTab.settings;
        });
      case 'about':
        setState(() {
          _currentTab = _HomeTab.settings;
          _desktopSettingsCategory = SettingsCategory.about;
        });
      case 'import_data':
      case 'export_data':
        setState(() {
          _currentTab = _HomeTab.settings;
          _desktopSettingsCategory = SettingsCategory.importExport;
        });
      case 'autofill_settings':
        setState(() {
          _currentTab = _HomeTab.settings;
          _desktopSettingsCategory = SettingsCategory.autofill;
        });
    }
  }

  void _onSyncRevisionChanged() {
    if (mounted) {
      unawaited(_loadFolders());
      _refreshList();
    }
  }

  @override
  void dispose() {
    UsageService.instance.changes.removeListener(_onUsageChanged);
    if (SystemThemeService.onMenuCommand == _handleMacMenuCommand) {
      SystemThemeService.onMenuCommand = null;
    }
    SyncEngine.instance.syncRevisionNotifier.removeListener(
      _onSyncRevisionChanged,
    );
    _searchDebounce?.cancel();
    _autoBreachTimer?.cancel();
    _periodicBreachTimer?.cancel();
    _noticeAutoCollapseTimer?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _monitorSearchController.dispose();
    _monitorSearchFocusNode.dispose();
    super.dispose();
  }

  bool get _isDesktopLayout =>
      isDesktopUi || MediaQuery.sizeOf(context).width >= 768;

  void _setLoading(bool value) {
    if (!mounted || _loading == value) return;
    setState(() => _loading = value);
  }

  @override
  Widget build(BuildContext context) {
    // Deleting or restoring a record anywhere else in the app rewrites
    // `recordsProvider` directly, so the trash card follows that stream
    // rather than waiting for the dashboard to be rebuilt. `ref.listen`
    // only runs from `build`, which is exactly where this belongs.
    ref.listen(foldersRevisionProvider, (previous, next) {
      if (previous == next) return;
      _loadFolders();
    });
    ref.listen(recordsProvider, (previous, next) {
      if (identical(previous, next)) return;
      // Every write path in the app rewrites this provider, so the trash
      // card, root-record migration, the dashboard's expiry banner and the
      // monitor's audit all follow storage with nobody pulling anything.
      if (_foldersLoaded) {
        unawaited(_migrateRootRecords());
      }
      // A delete or restore anywhere moves a record in or out of the trash:
      // the card's count follows at once (the count is cached in Rust).
      unawaited(_loadTrashCount());
      if (_currentTab == _HomeTab.monitor) {
        _loadMonitorData(next);
      }
    });

    final isDesktop = (isDesktopUi) || MediaQuery.sizeOf(context).width >= 768;

    if (isDesktop) {
      return _buildDesktopLayout(context, Theme.of(context).colorScheme);
    }

    return PopScope(
      // The list opened from a dashboard card is a page of the dashboard,
      // not a route of its own — so a system back walks out of the list
      // first, and only pops the vault once the dashboard is showing.
      canPop:
          _listScope == null &&
          !_dashboardSearchExpanded &&
          !_noticeCardVisible,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          if (_listSearchExpanded) {
            _searchController.clear();
            _setSearchQuery('', immediate: true);
            _searchFocusNode.unfocus();
            setState(() => _listSearchExpanded = false);
          } else if (_dashboardSearchExpanded) {
            _closeDashboardSearch();
          } else if (_noticeCardVisible) {
            _hideFloatingNoticeCard();
          } else {
            _closeList();
          }
        }
      },
      child: Scaffold(
        extendBody: true,
        // The list opened from a dashboard card is a page of the dashboard,
        // so it wears neither an app bar nor a back button of its own: the
        // header starts at the search field, exactly like the dashboard, and
        // a back gesture walks out of the list before it leaves the vault.
        body: AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) {
            return FadeTransition(opacity: animation, child: child);
          },
          child: KeyedSubtree(
            key: ValueKey(_currentTab),
            child: switch (_currentTab) {
              _HomeTab.vault => _buildVaultTab(),
              _HomeTab.monitor => _buildMonitorTab(),
              _HomeTab.generator => _buildGeneratorTab(),
              _HomeTab.settings => _buildSettingsTab(),
              _HomeTab.trash => _buildVaultTab(),
            },
          ),
        ),
        bottomNavigationBar: SafeArea(
          bottom: true,
          child: AppDock(
            onCenterAction: _showAddSheet,
            centerActionTooltip: 'Add item',
            items: [
              AppDockItem(
                icon: Icons.shield_outlined,
                activeIcon: Icons.shield,
                tooltip: 'Vault',
                isSelected: _currentTab == _HomeTab.vault,
                onTap: () {
                  setState(() {
                    _currentTab = _HomeTab.vault;
                  });
                },
              ),
              AppDockItem(
                icon: Icons.speed_outlined,
                activeIcon: Icons.speed,
                tooltip: 'Monitor',
                isSelected: _currentTab == _HomeTab.monitor,
                hasBadge:
                    _expiring.isNotEmpty ||
                    (_passwordHealth != null &&
                        (_passwordHealth!.weak.isNotEmpty ||
                            _passwordHealth!.reused.isNotEmpty)),
                onTap: () {
                  setState(() {
                    _currentTab = _HomeTab.monitor;
                    _listScope = null;
                  });
                  _loadMonitorData(ref.read(recordsProvider));
                },
              ),
              AppDockItem(
                icon: Icons.auto_fix_high_outlined,
                activeIcon: Icons.auto_fix_high,
                tooltip: 'Generator',
                isSelected: _currentTab == _HomeTab.generator,
                onTap: () {
                  setState(() {
                    _currentTab = _HomeTab.generator;
                    _listScope = null;
                  });
                },
              ),
              AppDockItem(
                icon: Icons.settings_outlined,
                activeIcon: Icons.settings,
                tooltip: 'Settings',
                isSelected: _currentTab == _HomeTab.settings,
                onTap: () {
                  setState(() {
                    _currentTab = _HomeTab.settings;
                    _listScope = null;
                  });
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── 0. DESKTOP FINDER-STYLE LAYOUT ──────────────────────────────────────────

  /// Notices already handed to macOS, so each shows once and goes away
  /// when it is resolved.
  final Set<String> _systemNoticeIds = {};
}

// ── SUBWIDGETS ───────────────────────────────────────────────────────────────
