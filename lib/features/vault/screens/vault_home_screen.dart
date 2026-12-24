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
import '../../../core/rust/api/core.dart' as rust;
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

  void _toggleDesktopSidebar() {
    setState(() {
      _desktopSidebarOpen = !_desktopSidebarOpen;
      SettingsStore.desktopSidebarCollapsed = !_desktopSidebarOpen;
    });
  }

  void _openScopeDesktop(String scope) {
    setState(() {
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

  (Map<String, int>, List<rust.RecordListItem>) _dashboardStatsFor(
    List<rust.RecordListItem> all,
    String? folder,
  ) {
    if (identical(all, _cachedDashboardAll) &&
        folder == _cachedDashboardFolder) {
      return (_cachedDashboardCounts, _cachedDashboardRecent);
    }
    final counts = <String, int>{};
    final top5 = <rust.RecordListItem>[];
    for (final r in all) {
      if (folder != null && r.folderUuid != folder) continue;
      counts['all'] = (counts['all'] ?? 0) + 1;
      if (hasFavorite(r)) counts['favorite'] = (counts['favorite'] ?? 0) + 1;
      if (r.recordType == 'login' || r.recordType == 'authenticator') {
        counts['login'] = (counts['login'] ?? 0) + 1;
      }
      if (hasPasskey(r)) counts['passkey'] = (counts['passkey'] ?? 0) + 1;
      if (hasTwoFactor(r)) {
        counts['authenticator'] = (counts['authenticator'] ?? 0) + 1;
      }
      if (r.recordType != 'login' &&
          r.recordType != 'authenticator' &&
          r.recordType != 'passkey') {
        counts[r.recordType] = (counts[r.recordType] ?? 0) + 1;
      }
      // Maintain top 5 most recently updated records in O(1) per item.
      if (top5.length < 5 || r.updatedAt.compareTo(top5.last.updatedAt) > 0) {
        var idx = top5.length;
        while (idx > 0 && r.updatedAt.compareTo(top5[idx - 1].updatedAt) > 0) {
          idx--;
        }
        top5.insert(idx, r);
        if (top5.length > 5) top5.removeLast();
      }
    }
    _cachedDashboardAll = all;
    _cachedDashboardFolder = folder;
    _cachedDashboardCounts = counts;
    _cachedDashboardRecent = top5;
    return (counts, top5);
  }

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

  Future<void> _loadRecentUsed() async {
    List<String> ids;
    try {
      ids = await UsageService.instance.recentlyUsed(limit: 12);
    } catch (_) {
      return; // usage only orders the strip; never break the dashboard
    }
    if (!mounted || listEquals(ids, _recentUsedIds)) return;
    setState(() => _recentUsedIds = ids);
  }

  /// Up to [limit] recently used items in [folder] (null: all folders).
  /// Before anything has been used, the recently edited ones stand in.
  List<rust.RecordListItem> _recentlyUsed(
    List<rust.RecordListItem> all,
    String? folder, {
    List<rust.RecordListItem> fallback = const [],
    int limit = 5,
  }) {
    if (_recentUsedIds.isEmpty) return fallback;
    final byId = {for (final r in all) r.uuid: r};
    final out = <rust.RecordListItem>[];
    for (final id in _recentUsedIds) {
      final r = byId[id];
      if (r == null || (folder != null && r.folderUuid != folder)) continue;
      out.add(r);
      if (out.length == limit) break;
    }
    return out.isEmpty ? fallback : out;
  }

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

  Future<void> _loadRecords() async {
    final started = Stopwatch()..start();
    _setLoading(true);
    try {
      // UnlockScreen already loads the live projection before routing here.
      // Reusing it avoids a second full-vault decrypt/bridge round trip for
      // large vaults. An empty projec12tion still needs one query because an
      // empty vault is a valid loaded state.
      final cachedRecords = ref.read(recordsProvider);
      if (cachedRecords.isNotEmpty) {
        _publishRecords(cachedRecords);
        debugPrint(
          '[VaultHome] reused ${cachedRecords.length} cached records in '
          '${started.elapsedMilliseconds}ms',
        );
      } else {
        await _refreshList();
      }
      if (cachedRecords.isNotEmpty) {
        unawaited(_loadTrashCount());
      }
      _setLoading(false);
      // Keep the dashboard's expiry warning current without making the first
      // record list wait for the full security audit.
      if (mounted) {
        unawaited(_loadMonitorData(ref.read(recordsProvider)));
      }
      debugPrint(
        '[VaultHome] dashboard records ready in '
        '${started.elapsedMilliseconds}ms',
      );
      perfLog('vaultHome.dashboardReady in ${started.elapsedMilliseconds}ms');
    } catch (_) {
      if (mounted) {
        AppToast.snack(
          context,
          const SnackBar(
            content: Text(
              "Couldn't load your vault. It retries when you "
              "come back to the vault.",
            ),
          ),
        );
      }
      _setLoading(false);
    }

    var savedCount = 0;
    var conflicts = <AutofillSaveConflict>[];
    var folderChoices = <AutofillFolderChoice>[];
    try {
      final pending = await processPendingAutofillSaves();
      savedCount = pending.savedCount;
      conflicts = pending.conflicts;
      folderChoices = pending.folderChoices;
    } catch (_) {
      // The vault is already usable; pending autofill work can retry later.
    }

    for (final conflict in conflicts) {
      try {
        if (!mounted) {
          await _requeueConflict(conflict);
          continue;
        }
        await _confirmConflict(conflict);
      } catch (_) {
        // Already dequeued on the Android side; an escaping write (vault
        // re-locked, record vanished) must not silently drop the capture.
        await _requeueConflict(conflict);
      }
    }
    for (final choice in folderChoices) {
      try {
        if (!mounted) {
          await _requeueFolderChoice(choice);
          continue;
        }
        await _fileFolderChoice(choice);
      } catch (_) {
        await _requeueFolderChoice(choice);
      }
    }
    if (!mounted) return;
    if (conflicts.isNotEmpty || folderChoices.isNotEmpty) {
      try {
        await _refreshList();
      } catch (_) {}
    }
    if (!mounted || savedCount == 0) return;
    AppToast.snack(
      context,
      SnackBar(
        content: Text(
          'Saved $savedCount credential${savedCount > 1 ? "s" : ""} captured from autofill.',
        ),
      ),
    );
  }

  Future<void> _refreshList() async {
    final started = Stopwatch()..start();
    final records = await VaultService.instance.listRecords();
    if (!mounted) return;
    _publishRecords(records);
    // These are independent full-vault reads. Keep them off the critical
    // path so counts and cards appear as soon as the primary list is ready.
    debugPrint(
      '[VaultHome] listRecords returned ${records.length} records in '
      '${started.elapsedMilliseconds}ms',
    );
    unawaited(_loadTrashCount());
  }

  void _publishRecords(List<rust.RecordListItem> records) {
    ref.read(recordsProvider.notifier).state = records;
    if (_foldersLoaded) {
      unawaited(_migrateRootRecords());
    }
    if (ref.read(websiteIconsEnabledProvider)) {
      FaviconCache.instance.warm(
        records
            .map((r) => extractDomain(r.primaryUri, title: r.title))
            .whereType<String>()
            .toSet(),
      );
    }
  }

  /// A restore or purge in the embedded trash: recount, and once the trash
  /// is empty leave the section (its sidebar item disappears with it).
  Future<void> _afterTrashChange() async {
    await _loadTrashCount();
    if (mounted && _trashCount == 0 && _currentTab == _HomeTab.trash) {
      setState(() => _currentTab = _HomeTab.vault);
    }
  }

  bool get _isDesktopLayout =>
      isDesktopUi || MediaQuery.sizeOf(context).width >= 768;

  /// Reads the Recently deleted count for the dashboard's trash card. A
  /// locked or failing trash lookup simply leaves the card hidden.
  Future<void> _loadTrashCount() async {
    final started = Stopwatch()..start();
    try {
      final items = await VaultService.instance.listTrashedRecords();
      debugPrint(
        '[VaultHome] trash count ${items.length} ready in '
        '${started.elapsedMilliseconds}ms',
      );
      if (!mounted || _trashCount == items.length) return;
      setState(() => _trashCount = items.length);
    } catch (_) {
      // No trash (or trash unavailable) — the card stays off the dashboard.
    }
  }

  void _setLoading(bool value) {
    if (!mounted || _loading == value) return;
    setState(() => _loading = value);
  }

  Future<void> _loadMonitorData(List<rust.RecordListItem> records) async {
    if (!mounted) return;
    if (_loadingMonitor) {
      _monitorAuditQueued = true;
      return;
    }
    setState(() => _loadingMonitor = true);
    try {
      final health = await VaultService.instance.passwordHealth();
      // One Rust pass covers cards (last day of the expiry month), passports
      // and licences (their stored expiry dates) — dates live inside the
      // encrypted payloads, so the audit has to run unlocked either way.
      final expiring = await VaultService.instance.expiringRecords(30);
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final ninetyDaysSec = 90 * 86400;

      // Stale logins: not updated in 90+ days
      final stale = records.where((r) {
        final isLogin = r.recordType == 'login' || r.recordType.isEmpty;
        return isLogin && (nowSec - r.updatedAt > ninetyDaysSec);
      }).toList();

      final warnings = _buildRecordWarningsMap(
        health: health,
        stale: stale,
        expiring: expiring,
        breached: _breachedRecords,
      );

      if (mounted) {
        setState(() {
          _passwordHealth = health;
          _staleLogins = stale;
          _expiring = expiring;
          _recordWarnings = warnings;
          _loadingMonitor = false;
        });
        if (records.isNotEmpty) {
          _scheduleAutoBreachScan();
        }
      }
    } catch (_) {
      if (mounted) setState(() => _loadingMonitor = false);
    }
    if (_monitorAuditQueued && mounted) {
      _monitorAuditQueued = false;
      await _loadMonitorData(ref.read(recordsProvider));
    }
  }

  /// Schedules a debounced, silent incremental breach scan after unlock,
  /// local edits, or sync pulls, and keeps a low-resource periodic background
  /// schedule (checks every 30 minutes; refreshes cached hashes every 8 hours
  /// = 3x daily). Unchanged passwords within the 8-hour window resolve from
  /// the local hash cache with 0 network calls.
  void _scheduleAutoBreachScan() {
    // Avoid real network calls during Flutter widget tests.
    if (WidgetsBinding.instance.runtimeType.toString().contains(
      'TestWidgets',
    )) {
      return;
    }
    _autoBreachTimer?.cancel();
    _autoBreachTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || _scanningBreaches) return;
      final currentRecords = ref.read(recordsProvider);
      if (currentRecords.isEmpty) return;
      unawaited(_runBreachScan(currentRecords));
    });
    _periodicBreachTimer ??= Timer.periodic(const Duration(minutes: 30), (_) {
      if (!mounted || _scanningBreaches) return;
      if (!VaultService.instance.isUnlocked()) return;
      final currentRecords = ref.read(recordsProvider);
      if (currentRecords.isEmpty) return;
      unawaited(_runBreachScan(currentRecords));
    });
  }

  /// Returns the deduplicated set of record UUIDs that currently have at least
  /// one actionable security issue (breached, weak, reused, old, or expiring).
  Set<String> _uniqueFlaggedUuids(rust.PasswordHealth? health) {
    final flagged = <String>{};
    for (final b in _breachedRecords) {
      flagged.add(b.uuid);
    }
    if (health != null) {
      for (final w in health.weak) {
        flagged.add(w.uuid);
      }
      for (final group in health.reused) {
        for (final item in group.items) {
          flagged.add(item.uuid);
        }
      }
    }
    for (final s in _staleLogins) {
      flagged.add(s.uuid);
    }
    for (final e in _expiring) {
      flagged.add(e.uuid);
    }
    return flagged;
  }

  static String _formatBreachCount(int count) {
    if (count >= 1000000) {
      return '${(count / 1000000).toStringAsFixed(1)}M';
    }
    if (count >= 1000) {
      return '${(count / 1000).toStringAsFixed(1)}k';
    }
    return '$count';
  }

  /// Runs a silent, zero-knowledge k-Anonymity breach scan via HIBP Pwned
  /// Passwords Range API. New/changed passwords are checked immediately;
  /// unchanged passwords reuse the 8-hour (3x/day) incremental hash cache.
  Future<void> _runBreachScan(List<rust.RecordListItem> records) async {
    if (!mounted || _scanningBreaches) return;
    _autoBreachTimer?.cancel();
    _scanningBreaches = true;
    _breachScanHadErrors = false;

    try {
      final result = await BreachCheckService.instance.scanRecords(
        records,
        background: true,
        forceRefresh: false,
      );

      if (!mounted) {
        _scanningBreaches = false;
        return;
      }
      final health = _passwordHealth;
      final warnings = health != null
          ? _buildRecordWarningsMap(
              health: health,
              stale: _staleLogins,
              expiring: _expiring,
              breached: result.breached,
            )
          : _recordWarnings;

      setState(() {
        _breachedRecords = result.breached;
        _lastBreachScan = result.scannedAt;
        _breachScanHadErrors = result.hadNetworkErrors;
        _recordWarnings = warnings;
        _scanningBreaches = false;
      });
    } catch (_) {
      _scanningBreaches = false;
      if (!mounted) return;
      setState(() {
        _breachScanHadErrors = true;
      });
    }
  }

  Map<String, _RecordWarningInfo> _buildRecordWarningsMap({
    required rust.PasswordHealth health,
    required List<rust.RecordListItem> stale,
    required List<rust.ExpiringItem> expiring,
    List<BreachedRecord> breached = const [],
  }) {
    final reasonsByUuid = <String, List<String>>{};
    final severityByUuid = <String, int>{};
    final iconByUuid = <String, IconData>{};

    void addIssue(String uuid, int severity, IconData icon, String reason) {
      reasonsByUuid.putIfAbsent(uuid, () => <String>[]).add(reason);
      if ((severityByUuid[uuid] ?? 0) < severity) {
        severityByUuid[uuid] = severity;
        iconByUuid[uuid] = icon;
      }
    }

    for (final item in breached) {
      final countLabel = item.breachCount == 1
          ? '1 data breach'
          : '${_formatBreachCount(item.breachCount)} data breaches';
      addIssue(
        item.uuid,
        4,
        CupertinoIcons.exclamationmark_shield_fill,
        'Leaked in $countLabel',
      );
    }

    for (final item in health.weak) {
      final detail = item.crackTime.isNotEmpty
          ? 'Weak password (${item.crackTime})'
          : 'Weak password';
      addIssue(
        item.uuid,
        3,
        CupertinoIcons.exclamationmark_triangle_fill,
        detail,
      );
    }

    for (final group in health.reused) {
      final count = group.items.length;
      for (final item in group.items) {
        addIssue(
          item.uuid,
          2,
          CupertinoIcons.exclamationmark_circle_fill,
          'Reused password (shared on $count accounts)',
        );
      }
    }

    for (final item in expiring) {
      final detail = item.daysLeft < 0
          ? 'Expired ${_expiryKindLabel(item.kind).toLowerCase()}'
          : 'Expiring in ${item.daysLeft} days';
      addIssue(item.uuid, 2, CupertinoIcons.calendar_badge_minus, detail);
    }

    for (final item in stale) {
      addIssue(
        item.uuid,
        1,
        CupertinoIcons.clock_fill,
        'Old password (unchanged 90+ days)',
      );
    }

    return {
      for (final entry in reasonsByUuid.entries)
        entry.key: _RecordWarningInfo(
          severity: severityByUuid[entry.key]!,
          icon: iconByUuid[entry.key]!,
          tooltip: entry.value.join(' · '),
        ),
    };
  }

  /// Refreshes the folder tree. Called on load and after the editor may have
  /// created, renamed or deleted a folder.
  Future<void> _loadFolders() async {
    try {
      final folders = await VaultService.instance.listFolders();
      if (!mounted) return;
      debugPrint('[VaultHome] folders: ${folders.map((f) => f.name).toList()}');
      setState(() {
        _folders = folders;
        _foldersLoaded = true;
        _favoriteFolderUuids
          ..clear()
          ..addAll(folders.where((f) => f.favorite).map((f) => f.uuid));
        // A folder deleted elsewhere must not leave the tab pointing at it.
        if (_currentFolder != null &&
            !folders.any((f) => f.uuid == _currentFolder)) {
          _currentFolder = null;
        }
        final records = ref.read(recordsProvider);
        // A lone folder is the vault's identity: the tab opens straight into
        // it — including an empty one, so a fresh vault starts on its default
        // folder rather than on a scope its own menu does not offer.
        final only = folders.length == 1 ? folders.first : null;
        if (only != null &&
            (records.isEmpty ||
                records.every((record) => record.folderUuid == only.uuid))) {
          _currentFolder = only.uuid;
        }
      });
      unawaited(_migrateRootRecords());
    } catch (e) {
      // Nothing could be read (a vault still on the v1 format, unlocked
      // without its migration): report the read as settled so the header
      // renders instead of waiting forever.
      debugPrint('[VaultHome] listFolders failed: $e');
      if (mounted) setState(() => _foldersLoaded = true);
    }
  }

  /// Files any record still sitting at the vault root into the default
  /// folder. Nothing in the UI creates a root record anymore; this clears
  /// out vaults from before folders became mandatory, and records that
  /// somehow arrive root-less. Runs after every folder load — a no-op once
  /// nothing is left at the root.
  Future<void> _migrateRootRecords() async {
    if (_rootMigrationRunning) return;
    if (!VaultService.instance.isUnlocked()) return;
    _rootMigrationRunning = true;
    try {
      final target = defaultFolderUuid(_folders);
      if (target == null) return;
      final roots = ref
          .read(recordsProvider)
          .where((r) => r.folderUuid == null)
          .toList();
      if (roots.isEmpty) return;
      var moved = 0;
      // Local folder-filing is a display normalization, not a user edit.
      // Never enqueue synced pushes for it, otherwise devices with different
      // default folder UUIDs ping-pong every root record and trigger conflict
      // storms.
      await SyncEngine.instance.runWithoutLocalEnqueue(() async {
        for (final root in roots) {
          if (!VaultService.instance.isUnlocked()) return;
          try {
            final record = await VaultService.instance.getRecord(root.uuid);
            await VaultService.instance.updateRecord(
              withFolder(record, target),
            );
            moved++;
          } catch (e) {
            debugPrint(
              '[VaultHome] migrate root record ${root.uuid} failed: $e',
            );
          }
        }
      });
      if (moved == 0) return;
      debugPrint('[VaultHome] filed $moved root record(s) into $target');
      if (VaultService.instance.isUnlocked()) {
        final records = await VaultService.instance.listRecords();
        if (mounted) _publishRecords(records);
      }
    } catch (e) {
      debugPrint('[VaultHome] migrateRootRecords error: $e');
    } finally {
      _rootMigrationRunning = false;
    }
  }

  rust.Folder? _folderById(String? uuid) {
    if (uuid == null) return null;
    for (final folder in _folders) {
      if (folder.uuid == uuid) return folder;
    }
    return null;
  }

  /// `Work / AWS` for a folder, walking the encrypted parent links.
  String _folderPath(rust.Folder folder) {
    final parts = <String>[folder.name];
    var parent = folder.parentUuid;
    var hops = 0;
    while (parent != null && hops++ < 32) {
      final found = _folderById(parent);
      if (found == null) break;
      parts.insert(0, found.name);
      parent = found.parentUuid;
    }
    return parts.join(' / ');
  }

  Future<void> _confirmConflict(AutofillSaveConflict conflict) async {
    final existingTitle = conflict.existing['title'] ?? '';
    final existingUsername = conflict.existing['username'] ?? '';
    final isCard = conflict.existing['recordType'] == 'card';
    final identified = isCard
        ? 'for "$existingTitle"'
        : 'for "$existingTitle" ($existingUsername)';
    final decision = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(isCard ? 'Update saved card?' : 'Update saved login?'),
        content: Text(
          'A ${isCard ? "card" : "login"} $identified is already saved. '
          'Update it with the newly captured details?',
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('Discard', maxLines: 1, softWrap: false),
          ),
          OutlinedButton.icon(
            onPressed: () => Navigator.pop(ctx, 'new'),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('New', maxLines: 1, softWrap: false),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, 'update'),
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('Update', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
    if (decision == null || decision == 'discard') return;
    var result = await resolveAutofillSave(conflict.capture, action: decision);
    if (result['needsFolder'] == true) {
      // "Save as new" into a vault with no default folder: asking here keeps
      // the user out of an endless conflict→requeue→conflict loop — the
      // requeued capture has no action, so the next drain would only detect
      // the same collision again.
      if (!mounted) {
        await _requeueConflict(conflict);
        return;
      }
      final picked = await _askFolder();
      if (picked == null || !mounted) {
        await _requeueConflict(conflict);
        return;
      }
      result = await resolveAutofillSave(
        conflict.capture,
        action: decision,
        folderUuid: picked,
      );
    }
    if (result['success'] != true) {
      await _requeueConflict(conflict);
    }
  }

  Future<void> _requeueConflict(AutofillSaveConflict conflict) async {
    try {
      await AutofillPlatformService.instance.addPendingSave(
        jsonEncode(conflict.capture),
      );
    } catch (_) {}
  }

  Future<void> _requeueFolderChoice(AutofillFolderChoice choice) async {
    try {
      await AutofillPlatformService.instance.addPendingSave(
        jsonEncode(choice.capture),
      );
    } catch (_) {}
  }

  /// Asks which folder to file a capture in, or null when the user defers.
  Future<String?> _askFolder() async {
    if (!mounted) return null;
    if (!_foldersLoaded || _folders.isEmpty) return null;
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose a folder'),
        content: SizedBox(
          width: double.maxFinite,
          child: RadioGroup<String>(
            onChanged: (v) {
              if (v != null) Navigator.pop(ctx, v);
            },
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final f in _folders)
                  RadioListTile<String>(value: f.uuid, title: Text(f.name)),
              ],
            ),
          ),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.pop(ctx),
            icon: const Icon(Icons.schedule_rounded, size: 18),
            label: const Text('Later', maxLines: 1, softWrap: false),
          ),
        ],
      ),
    );
  }

  /// A capture with no default folder: ask which folder to file it in, then
  /// retry the save. Cancelling leaves the capture requeued, not lost.
  Future<void> _fileFolderChoice(AutofillFolderChoice choice) async {
    if (!_foldersLoaded || _folders.isEmpty) {
      // The vault lost its folders since the capture was taken; the folder
      // sheet creates one and the capture retries on the next drain.
      await _requeueFolderChoice(choice);
      return;
    }
    // Capture maps arrive via jsonDecode; tolerate a foreign or hand-edited
    // entry rather than throwing inside the drain's requeue loop.
    final rawTitle = choice.capture['title'];
    final title = rawTitle is String ? rawTitle : '';
    final picked = await _askFolder();
    if (picked == null) {
      await _requeueFolderChoice(choice);
      return;
    }
    // No action: the bridge re-detects collisions on this retry. If a record
    // for the same site appeared while the picker was open, the answer is
    // `needsConfirmation` and the capture is requeued for the next drain to
    // ask about — never a silent duplicate.
    final result = await resolveAutofillSave(
      choice.capture,
      action: '',
      folderUuid: picked,
    );
    if (result['success'] != true) {
      await _requeueFolderChoice(choice);
    } else if (mounted) {
      try {
        await _refreshList();
      } catch (_) {}
      if (!mounted) return;
      AppToast.snack(
        context,
        SnackBar(content: Text('"${title.isEmpty ? "Capture" : title}" saved')),
      );
    }
  }

  void _showAddSheet() {
    // Nothing can be added without somewhere to put it: a vault with no
    // folder at all asks for one first, then carries straight on.
    if (_foldersLoaded && _folders.isEmpty) {
      _showFolderRequiredSheet();
      return;
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.6 : 0.3),
      isScrollControlled: true,
      showDragHandle: false,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final dark = theme.brightness == Brightness.dark;
        final skipBlur = !kIsWeb && Platform.isAndroid;
        return SafeArea(
          bottom: true,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: _maybeBlur(
                sigma: 28,
                child: Container(
                  decoration: BoxDecoration(
                    // True fluid translucent frosted glass like our dock
                    color: dark
                        ? AppPalette.surfaceDark.withValues(
                            alpha: skipBlur ? 0.96 : 0.88,
                          )
                        : Colors.white.withValues(
                            alpha: skipBlur ? 0.98 : 0.94,
                          ),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(
                      color: dark
                          ? Colors.white.withValues(alpha: 0.16)
                          : Colors.black.withValues(alpha: 0.10),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: dark ? 0.45 : 0.10,
                        ),
                        blurRadius: 32,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Centered frosted drag handle
                        Container(
                          width: 42,
                          height: 4.5,
                          margin: const EdgeInsets.only(bottom: 16),
                          decoration: BoxDecoration(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.25)
                                : Colors.black.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                        ),
                        Text(
                          'Add to Vault',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Select an item type to store securely',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.65)
                                : Colors.black.withValues(alpha: 0.55),
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                        const SizedBox(height: 18),
                        GridView.count(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          crossAxisCount: 3,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.88,
                          children: [
                            for (final option in _addTypeOptions)
                              _AddOptionCard(
                                icon: option.icon,
                                title: option.label,
                                tone: option.tone(dark),
                                onTap: () => _openNewRecord(ctx, option.type),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _openNewRecord(BuildContext sheetContext, String type) {
    Navigator.of(sheetContext).pop();
    _navigateToNewRecord(type);
  }

  void _navigateToNewRecord(String type) {
    // New records always land in a folder: the one being browsed, or the
    // default (starred, else oldest) when browsing "All folders".
    final folder = _currentFolder ?? defaultFolderUuid(_folders);
    final folderParam = '?type=$type${folder == null ? '' : '&folder=$folder'}';
    context.push('/vault/new$folderParam');
  }

  /// What the add sheet shows while the vault holds no folder: one question,
  /// one answer — and the add sheet comes straight back once it is answered.
  void _showFolderRequiredSheet({VoidCallback? onFolderCreated}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.6 : 0.3),
      showDragHandle: false,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final dark = theme.brightness == Brightness.dark;
        final skipBlur = !kIsWeb && Platform.isAndroid;
        return SafeArea(
          bottom: true,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: _maybeBlur(
                sigma: 28,
                child: Container(
                  decoration: BoxDecoration(
                    color: dark
                        ? AppPalette.surfaceDark.withValues(
                            alpha: skipBlur ? 0.96 : 0.88,
                          )
                        : Colors.white.withValues(
                            alpha: skipBlur ? 0.98 : 0.94,
                          ),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(
                      color: dark
                          ? Colors.white.withValues(alpha: 0.16)
                          : Colors.black.withValues(alpha: 0.10),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: dark ? 0.45 : 0.10,
                        ),
                        blurRadius: 32,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(22, 12, 22, 26),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 42,
                          height: 4.5,
                          margin: const EdgeInsets.only(bottom: 22),
                          decoration: BoxDecoration(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.25)
                                : Colors.black.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                        ),
                        Container(
                          width: 60,
                          height: 60,
                          decoration: BoxDecoration(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.08)
                                : Colors.black.withValues(alpha: 0.05),
                            borderRadius: AppRadius.radiusSm,
                            border: Border.all(
                              color: dark
                                  ? Colors.white.withValues(alpha: 0.14)
                                  : Colors.black.withValues(alpha: 0.08),
                              width: 1,
                            ),
                          ),
                          child: Center(
                            child: Icon(
                              Icons.create_new_folder_rounded,
                              size: 30,
                              color: dark ? Colors.white : Colors.black,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Your vault needs a folder first',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Nothing can be added or imported until at least one '
                          'folder exists.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: dark
                                ? Colors.white.withValues(alpha: 0.65)
                                : Colors.black.withValues(alpha: 0.55),
                          ),
                        ),
                        const SizedBox(height: 22),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: theme.colorScheme.primary,
                              foregroundColor: theme.colorScheme.onPrimary,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  AppRadius.md,
                                ),
                              ),
                            ),
                            onPressed: () async {
                              Navigator.pop(sheetContext);
                              final created = await _createFolderFromHome();
                              if (created && mounted) {
                                (onFolderCreated ?? _showAddSheet)();
                              }
                            },
                            icon: const Icon(Icons.add_rounded),
                            label: const Text(
                              'Add folder',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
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

  Widget _buildDesktopLayout(BuildContext context, ColorScheme scheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return CallbackShortcuts(
      bindings: {
        // Toggle Settings (⌘, / Ctrl+,)
        const SingleActivator(LogicalKeyboardKey.comma, meta: true): () {
          setState(() {
            _currentTab = _currentTab == _HomeTab.settings
                ? _HomeTab.vault
                : _HomeTab.settings;
          });
        },
        const SingleActivator(LogicalKeyboardKey.comma, control: true): () {
          setState(() {
            _currentTab = _currentTab == _HomeTab.settings
                ? _HomeTab.vault
                : _HomeTab.settings;
          });
        },

        // Search (⌘F / Ctrl+F)
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () {
          if (_currentTab != _HomeTab.vault) {
            setState(() => _currentTab = _HomeTab.vault);
          }
          _searchFocusNode.requestFocus();
        },
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          if (_currentTab != _HomeTab.vault) {
            setState(() => _currentTab = _HomeTab.vault);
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
          setState(() {
            _currentTab = _HomeTab.monitor;
          });
          _loadMonitorData(ref.read(recordsProvider));
        },
        const SingleActivator(LogicalKeyboardKey.digit2, control: true): () {
          setState(() {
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
            setState(() => _selectedRecordUuid = null);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () {
          if (_selectedRecordUuid != null) {
            setState(() => _selectedRecordUuid = null);
          }
        },

        // Escape: Back / Unfocus / Dismiss
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_currentTab == _HomeTab.settings) {
            setState(() {
              _currentTab = _HomeTab.vault;
            });
          } else if (_searchController.text.isNotEmpty ||
              _searchFocusNode.hasFocus) {
            _searchController.clear();
            ref.read(searchQueryProvider.notifier).state = '';
            _searchFocusNode.unfocus();
            setState(() {});
          } else if (_selectedRecordUuid != null) {
            setState(() {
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
    final accent = MacosUiTokens.accent(isDark);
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
                              ? MacosUiTokens.selectedPillFill(isDark)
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
                          ? MacosUiTokens.selectedPillFill(isDark)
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
                  setState(() => _currentTab = _HomeTab.monitor);
                  _loadMonitorData(ref.read(recordsProvider));
                },
              ),
              if (_trashCount > 0)
                navPill(
                  icon: CupertinoIcons.trash,
                  label: 'Recently Deleted',
                  count: _trashCount,
                  selected: _currentTab == _HomeTab.trash,
                  onTap: () => setState(() => _currentTab = _HomeTab.trash),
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
                      onPressed: () => setState(() {
                        _currentTab = _HomeTab.settings;
                        _desktopSettingsCategory = SettingsCategory.sync;
                      }),
                    ),
                    IconButton(
                      tooltip: 'Settings',
                      icon: const Icon(CupertinoIcons.settings, size: 17),
                      onPressed: () =>
                          setState(() => _currentTab = _HomeTab.settings),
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
                        onTap: () => setState(() {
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
                          setState(() => _currentTab = _HomeTab.settings),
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
                            hoverColor: MacosUiTokens.selectedPillFill(isDark),
                            onTap: () {
                              Navigator.of(dialogContext).pop();
                              setState(() {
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

  Widget _buildDesktopVaultPanes(BuildContext context, ColorScheme scheme) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final allFiltered = ref.watch(filteredRecordsProvider);
    final records = _currentFolder == null
        ? allFiltered
        : allFiltered.where((r) => r.folderUuid == _currentFolder).toList();

    final listPane = MacosFloatingPane(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top [Search pill] [✨ Generator] [+ New] toolbar matching Vault.png
          Stack(
            children: [
              const Positioned.fill(
                child: DesktopWindowDragRegion(child: SizedBox.expand()),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: MacosSearchPill(
                        controller: _searchController,
                        focusNode: _searchFocusNode,
                        hintText: 'Search',
                        onChanged: (v) {
                          ref.read(searchQueryProvider.notifier).state = v;
                          setState(() {});
                        },
                        onClear: () {
                          _searchController.clear();
                          ref.read(searchQueryProvider.notifier).state = '';
                          setState(() {});
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Tooltip(
                      message: 'Generate password',
                      child: InkWell(
                        onTap: _showFloatingGeneratorDialog,
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.radiusSm,
                            color: MacosUiTokens.pillFill(isDark),
                            border: Border.all(
                              color: MacosUiTokens.paneBorder(isDark),
                            ),
                          ),
                          child: Icon(
                            Icons.auto_awesome_outlined,
                            size: 17,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: 'New item',
                      child: InkWell(
                        onTap: () => _showUiRefNewItemPopover(context),
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.radiusSm,
                            color: MacosUiTokens.pillFill(isDark),
                            border: Border.all(
                              color: MacosUiTokens.paneBorder(isDark),
                            ),
                          ),
                          child: Icon(
                            Icons.add_rounded,
                            size: 19,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Expanded(
            child: records.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            CupertinoIcons.tray,
                            size: 38,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.4,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            _searchController.text.isNotEmpty
                                ? 'No matching records'
                                : 'No items here',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _searchController.text.isNotEmpty
                                ? 'Try a different search term.'
                                : 'Click + to add an item.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.7,
                              ),
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  )
                : Builder(
                    builder: (context) {
                      // All Items opens on what was used last; the full list
                      // follows. Scopes, folders and searches show just
                      // their matches.
                      final showRecent =
                          _desktopScope == 'all' &&
                          _currentFolder == null &&
                          _searchController.text.isEmpty;
                      final recent = showRecent
                          ? _recentlyUsed(records, null, limit: 3)
                          : const <rust.RecordListItem>[];
                      Widget header(String text) => Padding(
                        padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
                        child: Text(
                          text,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      );
                      // Built lazily: only the rows on screen are made.
                      final lead = <Widget>[
                        if (recent.isNotEmpty) ...[
                          header('Recent'),
                          for (final rec in recent)
                            _buildDesktopRecordTile(
                              record: rec,
                              scheme: scheme,
                              isSelected: false,
                            ),
                          header('All items'),
                        ],
                      ];
                      return ListView.separated(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        itemCount: lead.length + records.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 2),
                        itemBuilder: (context, i) {
                          if (i < lead.length) return lead[i];
                          final rec = records[i - lead.length];
                          return _buildDesktopRecordTile(
                            record: rec,
                            scheme: scheme,
                            isSelected: _selectedRecordUuid == rec.uuid,
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );

    Widget buildDetailPane({required bool showBackButton}) {
      return MacosFloatingPane(
        child: Column(
          children: [
            if (showBackButton)
              Stack(
                children: [
                  const Positioned.fill(
                    child: DesktopWindowDragRegion(child: SizedBox.expand()),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Row(
                      children: [
                        Material(
                          color: Colors.transparent,
                          child: InkWell(
                            onTap: () => setState(() {
                              _selectedRecordUuid = null;
                              _desktopEditorKind = null;
                              _desktopEditingUuid = null;
                            }),
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    borderRadius: AppRadius.radiusSm,
                                    color: MacosUiTokens.pillFill(isDark),
                                    border: Border.all(
                                      color: MacosUiTokens.paneBorder(isDark),
                                    ),
                                  ),
                                  child: Icon(
                                    CupertinoIcons.chevron_left,
                                    size: 16,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  'Items',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurface,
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
              )
            else
              const DesktopWindowDragRegion(child: SizedBox(height: 12)),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: _isDesktopEditorActive
                    ? RecordEditScreen(
                        key: ValueKey(
                          'desktop_editor_${_desktopEditingUuid ?? _desktopEditorKind}',
                        ),
                        uuid: _desktopEditingUuid,
                        initialKind: _desktopEditorKind,
                        initialFolderUuid: _currentFolder,
                        embedded: true,
                        onSaved: (savedUuid) {
                          setState(() {
                            if (savedUuid != null) {
                              _selectedRecordUuid = savedUuid;
                            }
                            _desktopEditorKind = null;
                            _desktopEditingUuid = null;
                          });
                          _loadMonitorData(ref.read(recordsProvider));
                        },
                        onCancelled: () => setState(() {
                          _desktopEditorKind = null;
                          _desktopEditingUuid = null;
                        }),
                      )
                    : _selectedRecordUuid != null
                    ? RecordDetailScreen(
                        key: ValueKey(
                          'desktop_vault_detail_$_selectedRecordUuid',
                        ),
                        uuid: _selectedRecordUuid!,
                        embedded: true,
                        onClose: () =>
                            setState(() => _selectedRecordUuid = null),
                        onEdit: () => setState(() {
                          _desktopEditorKind = null;
                          _desktopEditingUuid = _selectedRecordUuid;
                        }),
                      )
                    : KeyedSubtree(
                        key: const ValueKey('desktop_vault_empty'),
                        child: _buildDesktopEmptyDetail(context, scheme),
                      ),
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactView =
            _isCompactDesktopSidebar(context) || constraints.maxWidth < 740;
        if (compactView) {
          return (_selectedRecordUuid != null || _isDesktopEditorActive)
              ? buildDetailPane(showBackButton: true)
              : listPane;
        }
        final listWidth = (constraints.maxWidth * 0.36).clamp(230.0, 300.0);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: listWidth, child: listPane),
            const SizedBox(width: MacosUiTokens.windowInset),
            Expanded(child: buildDetailPane(showBackButton: false)),
          ],
        );
      },
    );
  }

  Widget _buildDesktopRecordTile({
    required rust.RecordListItem record,
    required ColorScheme scheme,
    required bool isSelected,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final isCard = record.recordType == 'card';
    final subtitle = isCard
        ? (record.cardBrand ?? 'Payment card')
        : record.username.trim().isNotEmpty
        ? record.username
        : _recordTypeLabel(record.recordType);

    final icon = switch (record.recordType) {
      'card' => CupertinoIcons.creditcard,
      'identity' => CupertinoIcons.person_crop_rectangle,
      'authenticator' => CupertinoIcons.timer,
      'secure_note' => CupertinoIcons.doc_text,
      'ssh_key' => CupertinoIcons.chevron_left_slash_chevron_right,
      'wifi' => CupertinoIcons.wifi,
      'database' => CupertinoIcons.cube_box,
      'api_credential' => CupertinoIcons.slider_horizontal_3,
      'passkey' => CupertinoIcons.person_badge_plus,
      _ => CupertinoIcons.person_crop_circle,
    };

    final tone = AppColors.forRecordType(record.recordType, scheme);

    final warning = _recordWarnings[record.uuid];
    final accent = MacosUiTokens.accent(isDark);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      margin: EdgeInsets.zero,
      decoration: BoxDecoration(
        color: isSelected
            ? MacosUiTokens.selectedPillFill(isDark)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          hoverColor: MacosUiTokens.pillFill(isDark),
          onTap: () {
            setState(() {
              _selectedRecordUuid = record.uuid;
              _desktopEditorKind = null;
              _desktopEditingUuid = null;
            });
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                if (record.recordType != 'login')
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: tone.withValues(alpha: 0.14),
                    child: Icon(icon, color: tone, size: 17),
                  )
                else
                  VaultFavicon(
                    url: record.primaryUri,
                    title: record.title,
                    size: 34,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        formatRecordTitle(
                          record.title,
                          fallback: _recordTypeLabel(record.recordType),
                        ),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: isSelected
                              ? FontWeight.w600
                              : FontWeight.w500,
                          fontSize: 13.5,
                          color: isSelected
                              ? accent
                              : theme.colorScheme.onSurface,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant.withValues(
                            alpha: 0.75,
                          ),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (hasTwoFactor(record)) ...[
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.06)
                                : Colors.black.withValues(alpha: 0.04),
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            border: Border.all(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.10)
                                  : Colors.black.withValues(alpha: 0.06),
                              width: 0.8,
                            ),
                          ),
                          child: TotpListCode(uuid: record.uuid, height: 22),
                        ),
                      ],
                    ],
                  ),
                ),
                if (warning != null ||
                    hasPasskey(record) ||
                    isCard ||
                    record.favorite ||
                    isInsecureRecordUri(
                      primaryUri: record.primaryUri,
                      url: record.primaryUri,
                      title: record.title,
                    )) ...[
                  const SizedBox(width: 6),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (warning != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Tooltip(
                            message: warning.tooltip,
                            waitDuration: const Duration(milliseconds: 200),
                            child: Icon(
                              warning.icon,
                              size: 14,
                              color: warning.color(isDark),
                            ),
                          ),
                        ),
                      if (isInsecureRecordUri(
                        primaryUri: record.primaryUri,
                        url: record.primaryUri,
                        title: record.title,
                      ))
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Tooltip(
                            message: 'Insecure HTTP link',
                            child: Icon(
                              Icons.lock_open_rounded,
                              size: 14,
                              color: AppColors.warningStrong,
                            ),
                          ),
                        ),
                      if (hasPasskey(record))
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Tooltip(
                            message: 'Passkey',
                            child: Icon(
                              Icons.vpn_key_outlined,
                              size: 15,
                              color: AppColors.passkey,
                            ),
                          ),
                        ),
                      if (isCard)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Tooltip(
                            message: 'Payment Card',
                            child: Icon(
                              Icons.credit_card_outlined,
                              size: 15,
                              color: scheme.secondary,
                            ),
                          ),
                        ),
                      if (record.favorite)
                        const Icon(
                          CupertinoIcons.star_fill,
                          size: 14,
                          color: AppColors.favorite,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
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

  void _closeDashboardSearch() {
    _searchController.clear();
    _setSearchQuery('', immediate: true);
    _searchFocusNode.unfocus();
    setState(() => _dashboardSearchExpanded = false);
  }

  void _showFloatingNoticeCard({bool autoCollapse = false}) {
    _noticeAutoCollapseTimer?.cancel();
    if (!mounted) return;
    setState(() => _noticeCardVisible = true);
    if (autoCollapse) {
      _noticeAutoCollapseTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted) return;
        setState(() => _noticeCardVisible = false);
      });
    }
  }

  void _hideFloatingNoticeCard() {
    _noticeAutoCollapseTimer?.cancel();
    if (!mounted || !_noticeCardVisible) return;
    setState(() => _noticeCardVisible = false);
  }

  List<_HomeNotice> _collectHomeNotices(
    List<SyncConflict> conflicts,
    SyncState syncState,
    String? syncError,
  ) {
    final notices = <_HomeNotice>[];
    if (conflicts.isNotEmpty) {
      final count = conflicts.length;
      notices.add(
        _HomeNotice(
          id: 'sync_conflicts',
          title: count == 1
              ? '1 item has a sync conflict'
              : '$count items have a sync conflict',
          subtitle: 'Tap Review to resolve without losing edits.',
          icon: Icons.sync_problem_rounded,
          color: AppColors.warningStrong,
          actionLabel: 'Review',
          onAction: () {
            _hideFloatingNoticeCard();
            SyncConflictResolutionDialog.show(context, conflicts.first);
          },
        ),
      );
    }

    if (syncState == SyncState.error &&
        syncError != null &&
        syncError.trim().isNotEmpty) {
      notices.add(
        _HomeNotice(
          id: 'sync_error:$syncError',
          title: 'Sync needs attention',
          subtitle: syncError,
          icon: Icons.cloud_off_rounded,
          color: Theme.of(context).colorScheme.error,
          actionLabel: 'Retry',
          onAction: () {
            _hideFloatingNoticeCard();
            unawaited(SyncEngine.instance.triggerSync(silent: false));
          },
        ),
      );
    }

    final urgent = _expiring.where((e) => e.daysLeft <= 30).toList();
    if (urgent.isNotEmpty) {
      final expired = urgent.where((i) => i.daysLeft < 0).length;
      final soon = urgent.length - expired;
      final expiryId = 'expiry:${urgent.length}:$expired:$soon';
      final parts = <String>[
        if (expired > 0) '$expired already expired',
        if (soon > 0) '$soon expiring within 30 days',
      ];
      notices.add(
        _HomeNotice(
          id: expiryId,
          title:
              '${urgent.length} card or document reminder${urgent.length == 1 ? '' : 's'}',
          subtitle: parts.join(', '),
          icon: Icons.event_busy_outlined,
          color: expired > 0
              ? Theme.of(context).colorScheme.error
              : AppColors.warningStrong,
          actionLabel: 'Review',
          onAction: () {
            _hideFloatingNoticeCard();
            _clearMonitorSearch();
            setState(() {
              _currentTab = _HomeTab.monitor;
              _monitorCategory = _MonitorCategory.expiring;
              _selectedMonitorRecordUuid = null;
            });
            _loadMonitorData(ref.read(recordsProvider));
          },
        ),
      );
    }
    return notices;
  }

  void _syncNoticeToastState(List<_HomeNotice> notices) {
    final signature = notices.map((n) => '${n.id}|${n.title}').join(';;');
    if (notices.isEmpty) {
      if (_lastNoticeSignature.isNotEmpty || _noticeCardVisible) {
        _lastNoticeSignature = '';
        _noticeAutoCollapseTimer?.cancel();
        if (_noticeCardVisible) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            setState(() => _noticeCardVisible = false);
          });
        }
      }
      return;
    }
    if (signature != _lastNoticeSignature) {
      _lastNoticeSignature = signature;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _dashboardSearchExpanded) return;
        _showFloatingNoticeCard(autoCollapse: true);
      });
    }
  }

  Widget _buildDashboard(ColorScheme scheme) {
    final hasItems = ref.watch(recordsProvider).isNotEmpty;
    final query = ref.watch(searchQueryProvider);

    return ListenableBuilder(
      listenable: Listenable.merge([
        SyncConflictStore.instance.conflictsNotifier,
        SyncEngine.instance.stateNotifier,
        SyncEngine.instance.lastErrorNotifier,
      ]),
      builder: (context, _) {
        final conflicts = SyncConflictStore.instance.conflictsNotifier.value;
        final syncState = SyncEngine.instance.stateNotifier.value;
        final syncError = SyncEngine.instance.lastErrorNotifier.value;
        final notices = _collectHomeNotices(conflicts, syncState, syncError);
        _syncNoticeToastState(notices);

        final isSearchExpanded =
            _dashboardSearchExpanded || _searchController.text.isNotEmpty;
        final showSearchResults =
            isSearchExpanded && query.trim().isNotEmpty && hasItems;

        return Column(
          children: [
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: _buildDashboardTopHeader(
                  scheme,
                  hasItems: hasItems,
                  isSearchExpanded: isSearchExpanded,
                  notices: notices,
                ),
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: showSearchResults
                        ? _buildDashboardSearchResults(scheme, query)
                        : _buildDashboardContent(scheme),
                  ),
                  if (notices.isNotEmpty &&
                      _noticeCardVisible &&
                      !isSearchExpanded)
                    Positioned(
                      top: 4,
                      left: 16,
                      right: 16,
                      child: _buildFloatingNoticeCard(scheme, notices),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildDashboardTopHeader(
    ColorScheme scheme, {
    required bool hasItems,
    required bool isSearchExpanded,
    required List<_HomeNotice> notices,
  }) {
    final hasNotices = notices.isNotEmpty;
    final dotColor = notices.any((n) => n.color == scheme.error)
        ? scheme.error
        : AppColors.warningStrong;

    return SizedBox(
      height: 44,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) =>
            FadeTransition(opacity: animation, child: child),
        child: isSearchExpanded
            ? Row(
                key: const ValueKey('dashboard-search-expanded'),
                children: [
                  _buildFloatingGlassIconButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: 'Close search',
                    onTap: _closeDashboardSearch,
                    scheme: scheme,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: _buildSearchField(scheme)),
                ],
              )
            : Row(
                key: const ValueKey('dashboard-header-collapsed'),
                children: [
                  if (hasNotices)
                    _buildNotificationPillButton(
                      scheme: scheme,
                      dotColor: dotColor,
                      isOpen: _noticeCardVisible,
                      onTap: () {
                        if (_noticeCardVisible) {
                          _hideFloatingNoticeCard();
                        } else {
                          _showFloatingNoticeCard(autoCollapse: false);
                        }
                      },
                    )
                  else if (hasItems)
                    const SizedBox(width: 44),
                  if (hasNotices || hasItems) const SizedBox(width: 8),
                  Expanded(
                    child: Center(
                      child: _buildActiveFolderPill(scheme, compact: true),
                    ),
                  ),
                  if (hasNotices || hasItems) const SizedBox(width: 8),
                  if (hasItems)
                    _buildFloatingGlassIconButton(
                      icon: Icons.search_rounded,
                      tooltip: 'Search',
                      onTap: () {
                        _hideFloatingNoticeCard();
                        setState(() => _dashboardSearchExpanded = true);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) _searchFocusNode.requestFocus();
                        });
                      },
                      scheme: scheme,
                    )
                  else if (hasNotices)
                    const SizedBox(width: 44),
                ],
              ),
      ),
    );
  }

  Widget _buildNotificationPillButton({
    required ColorScheme scheme,
    required Color dotColor,
    required bool isOpen,
    required VoidCallback onTap,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final btn = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isOpen
              ? dotColor.withValues(alpha: 0.65)
              : (isDark
                    ? Colors.white.withValues(alpha: 0.16)
                    : Colors.black.withValues(alpha: 0.10)),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: skipBlur ? 4 : 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          onTap: onTap,
          child: Tooltip(
            message: isOpen ? 'Hide notices' : 'Show notices',
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  isOpen
                      ? Icons.notifications_rounded
                      : Icons.notifications_none_rounded,
                  size: 20,
                  color: isDark ? Colors.white : AppColors.mainBlack,
                ),
                Positioned(
                  top: 10,
                  right: 11,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: isDark ? AppPalette.surfaceDark : Colors.white,
                        width: 1.3,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? btn
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: btn,
            ),
    );
  }

  /// Notices already handed to macOS, so each shows once and goes away
  /// when it is resolved.
  final Set<String> _systemNoticeIds = {};

  /// macOS: a notice that arrives while NexxPass is in the background becomes
  /// a system notification; one that clears takes its notification with it.
  void _syncSystemNotices(List<_HomeNotice> notices) {
    if (!isMacOSUi || !SettingsStore.systemNotices) return;
    final ids = {for (final n in notices) n.id};
    for (final gone in _systemNoticeIds.difference(ids).toList()) {
      _systemNoticeIds.remove(gone);
      unawaited(PlatformService.clearSystemNotice(gone));
    }
    final active =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    for (final n in notices) {
      if (_systemNoticeIds.add(n.id) && !active) {
        unawaited(
          PlatformService.postSystemNotice(
            id: n.id,
            title: n.title,
            body: n.subtitle ?? '',
          ),
        );
      }
    }
  }

  /// macOS toolbar: a bell that appears only while there is a notice, with
  /// a dot in the notice's colour. Opens the notices under it.
  Widget _buildMacNoticesButton(bool isDark, {double size = 36}) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        SyncConflictStore.instance.conflictsNotifier,
        SyncEngine.instance.stateNotifier,
        SyncEngine.instance.lastErrorNotifier,
      ]),
      builder: (context, _) {
        final notices = _collectHomeNotices(
          SyncConflictStore.instance.conflictsNotifier.value,
          SyncEngine.instance.stateNotifier.value,
          SyncEngine.instance.lastErrorNotifier.value,
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncSystemNotices(notices);
        });
        if (notices.isEmpty) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        final dot = notices.any((n) => n.color == scheme.error)
            ? scheme.error
            : AppColors.warningStrong;
        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Tooltip(
            message: notices.length == 1
                ? '1 notice'
                : '${notices.length} notices',
            child: Builder(
              builder: (anchorContext) => InkWell(
                onTap: () => _showMacNoticesPopover(anchorContext, notices),
                borderRadius: AppRadius.radiusSm,
                child: Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.radiusSm,
                    color: MacosUiTokens.pillFill(isDark),
                    border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Icon(
                        Icons.notifications_none_rounded,
                        size: size * 0.5,
                        color: scheme.onSurface,
                      ),
                      Positioned(
                        top: size * 0.2,
                        right: size * 0.22,
                        child: Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: dot,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showMacNoticesPopover(
    BuildContext anchorContext,
    List<_HomeNotice> notices,
  ) {
    final box = anchorContext.findRenderObject() as RenderBox?;
    if (box == null) return;
    final origin = box.localToGlobal(Offset.zero);
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.18 : 0.06),
      builder: (dialogContext) {
        // A notice's action closes the popover before it runs.
        final inPopover = [
          for (final n in notices)
            _HomeNotice(
              id: n.id,
              title: n.title,
              subtitle: n.subtitle,
              icon: n.icon,
              color: n.color,
              actionLabel: n.actionLabel,
              onAction: () {
                Navigator.of(dialogContext).pop();
                n.onAction();
              },
            ),
        ];
        final screen = MediaQuery.sizeOf(dialogContext);
        const cardWidth = 340.0;
        final left = origin.dx.clamp(8.0, screen.width - cardWidth - 8);
        // The bell sits in the sidebar's bottom corner: the notices open
        // upward from it, left edges lined up.
        final below = origin.dy < screen.height / 2;
        return Stack(
          children: [
            Positioned(
              left: left,
              width: cardWidth,
              top: below ? origin.dy + box.size.height + 6 : null,
              bottom: below ? null : screen.height - origin.dy + 6,
              child: _buildFloatingNoticeCard(scheme, inPopover),
            ),
          ],
        );
      },
    );
  }

  Widget _buildFloatingNoticeCard(
    ColorScheme scheme,
    List<_HomeNotice> notices,
  ) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final accent = notices.any((n) => n.color == scheme.error)
        ? scheme.error
        : AppColors.warningStrong;

    final card = Container(
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.96 : 0.88)
            : Colors.white.withValues(alpha: skipBlur ? 0.98 : 0.94),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.45 : 0.35),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.14),
            blurRadius: skipBlur ? 10 : 22,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < notices.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 14,
                  thickness: 0.8,
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.black.withValues(alpha: 0.07),
                ),
              _buildFloatingNoticeRow(theme, isDark, notices[i]),
            ],
          ],
        ),
      ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? card
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: card,
            ),
    );
  }

  Widget _buildFloatingNoticeRow(
    ThemeData theme,
    bool isDark,
    _HomeNotice notice,
  ) {
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: notice.color.withValues(alpha: isDark ? 0.20 : 0.12),
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Icon(notice.icon, size: 18, color: notice.color),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                notice.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              if (notice.subtitle != null && notice.subtitle!.isNotEmpty)
                Text(
                  notice.subtitle!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11.5,
                    color: isDark ? Colors.white70 : Colors.black54,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: notice.color,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: notice.onAction,
          child: Text(
            notice.actionLabel,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.close_rounded, size: 17),
          color: isDark ? Colors.white54 : Colors.black45,
          tooltip: 'Minimize to notifications',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          onPressed: _hideFloatingNoticeCard,
        ),
      ],
    );
  }

  Widget _buildDashboardSearchResults(ColorScheme scheme, String query) {
    final allFiltered = ref.watch(filteredRecordsProvider);
    final records = _currentFolder == null
        ? allFiltered
        : allFiltered.where((r) => r.folderUuid == _currentFolder).toList();
    if (records.isEmpty) {
      return Center(
        child: _EmptyState(
          isFiltered: true,
          needsFolder: _folders.isEmpty,
          onAdd: () => context.push(_newRecordLocation()),
          onCreateFolder: _createFolderFromHome,
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(top: 4, bottom: 96),
      itemCount: records.length,
      itemBuilder: (context, i) {
        final rec = records[i];
        return KeyedSubtree(
          key: ValueKey(rec.uuid),
          child: _VaultRecordCard(
            record: rec,
            scheme: scheme,
            onTap: () => context.push('/vault/record/${rec.uuid}'),
          ),
        );
      },
    );
  }

  Widget _buildDashboardContent(ColorScheme scheme) {
    final all = ref.watch(recordsProvider);

    // An empty vault still shows the shape of what will live here: a few
    // zero-count cards, then the one action that fills them. If there is
    // nothing live but the trash holds items, its door stays.
    if (all.isEmpty) {
      final noFolders = _folders.isEmpty;
      final cards = <Widget>[
        for (final scope in const ['all', 'login', 'card'])
          _scopeCard(scope, 0, scheme),
        if (_trashCount > 0) _trashCard(scheme),
      ];
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
        children: [
          LayoutBuilder(
            builder: (context, constraints) => GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: switch (constraints.maxWidth) {
                  < 340 => 2,
                  >= 560 => 4,
                  _ => 3,
                },
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: switch (constraints.maxWidth) {
                  < 340 => 1.05,
                  >= 560 => 1.0,
                  _ => 0.92,
                },
              ),
              children: cards,
            ),
          ),
          const SizedBox(height: 32),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  noFolders
                      ? Icons.create_new_folder_outlined
                      : Icons.key_outlined,
                  size: 56,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: noFolders
                      ? _createFolderFromHome
                      : () => context.push(_newRecordLocation()),
                  icon: const Icon(Icons.add),
                  label: Text(noFolders ? 'Add folder' : 'Add your first item'),
                ),
              ],
            ),
          ),
        ],
      );
    }

    // Type cards count the folder being browsed; scopes holding nothing are
    // hidden rather than shown as zeroes. Trash keeps its door.
    final (scopeCounts, edited) = _dashboardStatsFor(all, _currentFolder);
    final strip = _recentlyUsed(all, _currentFolder, fallback: edited);
    final cards = <Widget>[
      for (final scope in _dashboardScopes)
        if ((scopeCounts[scope] ?? 0) case final count when count > 0)
          _scopeCard(scope, count, scheme),
      if (_trashCount > 0) _trashCard(scheme),
    ];

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      children: [
        if (strip.isNotEmpty) ...[
          Text(
            'Recent',
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 96,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final record in strip) ...[
                  _RecentCard(record: record, scheme: scheme),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (_currentFolder != null && (scopeCounts['all'] ?? 0) == 0)
          Padding(
            padding: const EdgeInsets.only(top: 24, bottom: 8),
            child: Text(
              'This folder is empty',
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        if (cards.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) => GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                // Wide screens get more columns so the tiles stay card-sized
                // instead of ballooning; narrow phones drop to two so the
                // labels fit without ellipsing.
                crossAxisCount: switch (constraints.maxWidth) {
                  < 340 => 2,
                  >= 560 => 4,
                  _ => 3,
                },
                childAspectRatio: switch (constraints.maxWidth) {
                  < 340 => 1.05,
                  >= 560 => 1.0,
                  _ => 0.94,
                },
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              children: cards,
            ),
          ),
      ],
    );
  }

  Widget _scopeCard(String scope, int count, ColorScheme scheme) {
    final meta = _scopeMeta(scope, scheme);
    return _TypeCountCard(
      label: meta.$1,
      count: count,
      icon: meta.$2,
      tone: meta.$3,
      onTap: () => _openList(scope),
    );
  }

  Widget _trashCard(ColorScheme scheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final content = Container(
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? scheme.error.withValues(alpha: 0.38)
              : scheme.error.withValues(alpha: 0.28),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.38 : 0.07),
            blurRadius: 18,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          onTap: () async {
            // On desktop the trash opens beside the sidebar, like any section.
            if (_isDesktopLayout) {
              setState(() => _currentTab = _HomeTab.trash);
              return;
            }
            await context.push('/trash');
            if (mounted) {
              await _refreshList();
              await _loadTrashCount();
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.center,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: scheme.error.withValues(
                        alpha: isDark ? 0.20 : 0.12,
                      ),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: scheme.error.withValues(
                          alpha: isDark ? 0.30 : 0.18,
                        ),
                        width: 1,
                      ),
                    ),
                    child: Icon(
                      Icons.delete_outline,
                      color: scheme.error,
                      size: 18,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '$_trashCount',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      color: scheme.error,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Trash',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.2,
                      color: scheme.error.withValues(alpha: 0.85),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return Card(
      elevation: 0,
      color: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      clipBehavior: Clip.antiAlias,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: skipBlur
            ? content
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                child: content,
              ),
      ),
    );
  }

  void _openList(String scope) {
    ref.read(recordTypeFilterProvider.notifier).state = scope == 'all'
        ? null
        : scope;
    setState(() {
      _listScope = scope;
      _listSearchExpanded = false;
    });
  }

  void _closeList() {
    // Back to the dashboard with no card scope left behind: the next card
    // opens fresh, and nothing on the dashboard is filtered.
    ref.read(recordTypeFilterProvider.notifier).state = null;
    _searchController.clear();
    _setSearchQuery('', immediate: true);
    _searchFocusNode.unfocus();
    setState(() {
      _listScope = null;
      _listSearchExpanded = false;
    });
  }

  /// Where the "add" button should land — a new record filed in the folder
  /// the user is standing in, or the default folder when browsing "All".
  String _newRecordLocation() {
    final folder = _currentFolder ?? defaultFolderUuid(_folders);
    return folder == null ? '/vault/new' : '/vault/new?folder=$folder';
  }

  // ── 1b. LIST PAGE ────────────────────────────────────────────────────────

  /// The page a dashboard card opens: floating header with back button,
  /// folder pill, and search icon floating above an infinite record list.
  Widget _buildListPage(String scope, ColorScheme scheme) {
    final query = ref.watch(searchQueryProvider);
    final allFiltered = ref.watch(filteredRecordsProvider);
    final records = _currentFolder == null
        ? allFiltered
        : allFiltered.where((r) => r.folderUuid == _currentFolder).toList();
    final topPadding = MediaQuery.of(context).padding.top;
    final headerOffset = topPadding + 64.0;

    return ValueListenableBuilder<List<SyncConflict>>(
      valueListenable: SyncConflictStore.instance.conflictsNotifier,
      builder: (context, conflicts, _) {
        final bannerOffset = conflicts.isNotEmpty ? 56.0 : 0.0;
        return Stack(
          children: [
            // 1. Records list scrolling continuously underneath the floating header
            Positioned.fill(
              child: records.isEmpty
                  ? LayoutBuilder(
                      builder: (context, constraints) => SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.only(
                          top: headerOffset + bannerOffset,
                          bottom: 96,
                        ),
                        child: SizedBox(
                          height: constraints.maxHeight > headerOffset
                              ? constraints.maxHeight - headerOffset
                              : constraints.maxHeight,
                          child: _loading || !_foldersLoaded
                              ? const Center(child: RoundedSpinner())
                              : _EmptyState(
                                  isFiltered:
                                      query.trim().isNotEmpty || scope != 'all',
                                  needsFolder: _folders.isEmpty,
                                  onAdd: () =>
                                      context.push(_newRecordLocation()),
                                  onCreateFolder: _createFolderFromHome,
                                ),
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: EdgeInsets.only(
                        top: headerOffset + bannerOffset,
                        bottom: 96,
                      ),
                      itemCount: records.length,
                      itemBuilder: (context, i) {
                        final rec = records[i];
                        return KeyedSubtree(
                          key: ValueKey(rec.uuid),
                          child: _VaultRecordCard(
                            record: rec,
                            scheme: scheme,
                            onTap: () =>
                                context.push('/vault/record/${rec.uuid}'),
                          ),
                        );
                      },
                    ),
            ),

            // 2. Floating header anchored at top
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: _buildFloatingListHeader(scope, scheme),
                ),
              ),
            ),

            // 3. Sync conflict banner just below the floating header
            Positioned(
              top: headerOffset,
              left: 0,
              right: 0,
              child: const SyncConflictBanner(),
            ),
          ],
        );
      },
    );
  }

  Widget _buildFloatingListHeader(String scope, ColorScheme scheme) {
    final isExpanded = _listSearchExpanded || _searchController.text.isNotEmpty;

    return Row(
      children: [
        _buildFloatingGlassIconButton(
          icon: Icons.arrow_back_rounded,
          tooltip: isExpanded ? 'Close search' : 'Back to dashboard',
          onTap: () {
            if (isExpanded) {
              _searchController.clear();
              _setSearchQuery('', immediate: true);
              _searchFocusNode.unfocus();
              setState(() => _listSearchExpanded = false);
            } else {
              _closeList();
            }
          },
          scheme: scheme,
        ),
        const SizedBox(width: 8),
        if (!isExpanded) ...[
          Expanded(
            child: Center(child: _buildActiveFolderPill(scheme, compact: true)),
          ),
          const SizedBox(width: 8),
        ],
        if (isExpanded)
          Expanded(child: _buildSearchPill(scheme, isExpanded: true))
        else
          _buildSearchPill(scheme, isExpanded: false),
      ],
    );
  }

  Widget _buildSearchPill(ColorScheme scheme, {required bool isExpanded}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    if (!isExpanded) {
      final pill = Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: isDark
              ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
              : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.16)
                : Colors.black.withValues(alpha: 0.10),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
              blurRadius: 14,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: 44,
              height: 44,
              child: Opacity(
                opacity: 0.0,
                child: TextField(
                  controller: _searchController,
                  focusNode: _searchFocusNode,
                  onChanged: (q) {
                    noteUserInteraction?.call();
                    _setSearchQuery(q);
                    if (q.isNotEmpty && !_listSearchExpanded) {
                      setState(() => _listSearchExpanded = true);
                    }
                  },
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.search_rounded, size: 20),
              color: isDark ? Colors.white : AppColors.mainBlack,
              tooltip: 'Search',
              padding: EdgeInsets.zero,
              onPressed: () {
                setState(() => _listSearchExpanded = true);
                _searchFocusNode.requestFocus();
              },
            ),
          ],
        ),
      );
      return ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: skipBlur
            ? pill
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: pill,
              ),
      );
    }
    return _buildSearchField(scheme);
  }

  Widget _buildFloatingGlassIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    required ColorScheme scheme,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final btn = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: IconButton(
          icon: Icon(icon, size: 20),
          color: isDark ? Colors.white : AppColors.mainBlack,
          tooltip: tooltip,
          padding: EdgeInsets.zero,
          onPressed: onTap,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? btn
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: btn,
            ),
    );
  }

  Widget _buildSearchField(ColorScheme scheme) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final field = Container(
      height: 44,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: TextField(
        controller: _searchController,
        focusNode: _searchFocusNode,
        textAlignVertical: TextAlignVertical.center,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: isDark ? Colors.white : AppColors.mainBlack,
        ),
        // Typing is activity: keystrokes arrive from the IME's own window and
        // never reach the root pointer listener that arms auto-lock.
        onChanged: (q) {
          noteUserInteraction?.call();
          _setSearchQuery(q);
          if (_listScope != null && q.isNotEmpty && !_listSearchExpanded) {
            setState(() => _listSearchExpanded = true);
          }
        },
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          fillColor: Colors.transparent,
          hintText: 'Search vault…',
          hintStyle: TextStyle(
            fontSize: 14,
            color: isDark
                ? Colors.white.withValues(alpha: 0.50)
                : Colors.black.withValues(alpha: 0.45),
          ),
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 20,
            color: isDark ? Colors.white70 : Colors.black87,
          ),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 10,
          ),
          suffixIcon: _searchController.text.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear_rounded, size: 18),
                  color: isDark ? Colors.white70 : Colors.black87,
                  padding: EdgeInsets.zero,
                  onPressed: () {
                    _searchController.clear();
                    _setSearchQuery('', immediate: true);
                  },
                )
              : null,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: skipBlur
          ? field
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: field,
            ),
    );
  }

  Widget _buildActiveFolderPill(ColorScheme scheme, {bool compact = false}) {
    // Still reading: no chip at all beats one that claims the wrong scope.
    if (!_foldersLoaded) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;

    // No folder left: the pill is no longer a scope, it is the way to make
    // the first one.
    if (_folders.isEmpty) {
      final chip = ActionChip(
        avatar: const Icon(Icons.create_new_folder_outlined, size: 18),
        label: const Text('Add folder'),
        backgroundColor: isDark
            ? AppPalette.surfaceDark.withValues(alpha: 0.82)
            : Colors.white.withValues(alpha: 0.90),
        side: BorderSide(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.2,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        onPressed: _createFolderFromHome,
      );

      if (compact) {
        return Center(
          child: FittedBox(fit: BoxFit.scaleDown, child: chip),
        );
      }
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: chip,
          ),
        ),
      );
    }

    final folder = _folderById(_currentFolder);
    final isFavorite =
        folder != null && _favoriteFolderUuids.contains(folder.uuid);
    final showFavorite = _folders.length > 1 && isFavorite;
    final label = folder == null ? 'All folders' : _folderPath(folder);
    // The pill says how many records the folder *holds*, so it never jumps
    // around with the list's search box or card scope.
    final count = ref
        .watch(recordsProvider)
        .where(
          (record) =>
              _currentFolder == null || record.folderUuid == _currentFolder,
        )
        .length;

    final chip = ActionChip(
      avatar: Icon(
        showFavorite ? Icons.folder_special_rounded : Icons.folder_rounded,
        size: 18,
        color: showFavorite
            ? AppColors.favorite
            : (isDark ? Colors.white70 : Colors.black87),
      ),
      label: Text(
        '$label  ·  $count',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 13,
          color: isDark ? Colors.white : AppColors.mainBlack,
        ),
      ),
      backgroundColor: isDark
          ? AppPalette.surfaceDark.withValues(alpha: 0.82)
          : Colors.white.withValues(alpha: 0.90),
      side: BorderSide(
        color: isDark
            ? Colors.white.withValues(alpha: 0.16)
            : Colors.black.withValues(alpha: 0.10),
        width: 1.2,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      elevation: 0,
      pressElevation: 1,
      onPressed: _showFolderMenu,
    );

    if (compact) {
      return Center(
        child: FittedBox(fit: BoxFit.scaleDown, child: chip),
      );
    }

    // Aligned with the search field above it, and never wider than it: a
    // deep path (`Work / AWS / Production`) clips rather than splitting the
    // chip across two lines.
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: chip,
        ),
      ),
    );
  }

  /// The star marks the *default* folder — where autofill saves and new
  /// records land when nothing else says otherwise — so at most one folder
  /// carries it. The vault enforces that in one transaction; this keeps
  /// the local caches in step optimistically and confirms with storage.
  Future<void> _toggleFolderFavorite(rust.Folder folder) async {
    final favorite = !_favoriteFolderUuids.contains(folder.uuid);
    setState(() {
      if (favorite) {
        _favoriteFolderUuids
          ..clear()
          ..add(folder.uuid);
      } else {
        _favoriteFolderUuids.remove(folder.uuid);
      }
      _folders = [
        for (final f in _folders)
          f.favorite == _favoriteFolderUuids.contains(f.uuid)
              ? f
              : rust.Folder(
                  uuid: f.uuid,
                  name: f.name,
                  favorite: _favoriteFolderUuids.contains(f.uuid),
                  parentUuid: f.parentUuid,
                  createdAt: f.createdAt,
                  updatedAt: f.updatedAt,
                ),
      ];
    });

    try {
      await VaultService.instance.setFolderFavorite(
        uuid: folder.uuid,
        favorite: favorite,
      );
      await _loadFolders();
    } on VaultError catch (e) {
      await _loadFolders();
      if (mounted) {
        AppToast.snack(context, SnackBar(content: Text(e.userMessage)));
      }
    } catch (e) {
      await _loadFolders();
      if (mounted) {
        AppToast.snack(
          context,
          SnackBar(content: Text('Could not update folder: $e')),
        );
      }
    }
  }

  /// Creates a folder at the same level as the one currently being browsed
  /// (a sibling, sharing its parent; top-level when browsing the root), and
  /// reports whether one was actually created.
  Future<bool> _createFolderFromHome() async {
    final name = await promptNewFolderName(context);
    if (name == null || !mounted) return false;
    try {
      final uuid = await VaultService.instance.addFolder(
        name: name,
        parentUuid: _folderById(_currentFolder)?.parentUuid,
      );
      await _loadFolders();
      if (mounted) setState(() => _currentFolder = uuid);
      return true;
    } on VaultError catch (e) {
      if (mounted) {
        AppToast.snack(context, SnackBar(content: Text(e.userMessage)));
      }
      return false;
    }
  }

  /// Deletes a folder after spelling out what happens to what was inside it:
  /// every record in the folder or any of its subfolders goes to Recently
  /// deleted (recoverable), and the subfolders go with the parent. The last
  /// folder goes too — the vault simply falls back to its "Add folder" state.
  Future<void> _deleteFolder(rust.Folder folder) async {
    final path = _folderPath(folder);
    // Count what stands to be trashed: records anywhere in the subtree.
    final subtree = <String>{folder.uuid};
    var grew = true;
    while (grew) {
      grew = false;
      for (final f in _folders) {
        if (f.parentUuid != null &&
            subtree.contains(f.parentUuid) &&
            !subtree.contains(f.uuid)) {
          subtree.add(f.uuid);
          grew = true;
        }
      }
    }
    final itemCount = ref
        .read(recordsProvider)
        .where((r) => subtree.contains(r.folderUuid))
        .length;
    final subfolderCount = subtree.length - 1;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        return _maybeBlur(
          sigma: 16,
          child: AlertDialog(
            backgroundColor: dark
                ? AppPalette.surfaceDark.withValues(alpha: 0.88)
                : Colors.white.withValues(alpha: 0.92),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              side: BorderSide(
                color: dark
                    ? Colors.white.withValues(alpha: 0.20)
                    : Colors.white.withValues(alpha: 0.88),
                width: 1.4,
              ),
            ),
            title: Text(
              'Delete "$path"?',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
                color: dark ? Colors.white : AppColors.mainBlack,
              ),
            ),
            content: Text(
              itemCount == 0 && subfolderCount == 0
                  ? 'This folder is empty and will be deleted.'
                  : [
                      if (itemCount > 0)
                        '$itemCount ${itemCount == 1 ? "item" : "items"} '
                            'will be moved to Recently deleted.',
                      if (subfolderCount > 0)
                        '$subfolderCount '
                            '${subfolderCount == 1 ? "subfolder" : "subfolders"} '
                            'will be deleted too.',
                    ].join(' '),
              style: TextStyle(
                color: dark
                    ? Colors.white70
                    : AppColors.mainBlack.withValues(alpha: 0.75),
                fontSize: 14,
                height: 1.4,
              ),
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              TextButton.icon(
                onPressed: () => Navigator.of(ctx).pop(false),
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: dark
                      ? Colors.white70
                      : AppColors.mainBlack.withValues(alpha: 0.7),
                ),
                label: Text(
                  'Cancel',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: dark
                        ? Colors.white70
                        : AppColors.mainBlack.withValues(alpha: 0.7),
                  ),
                ),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(ctx).colorScheme.error,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                ),
                onPressed: () => Navigator.of(ctx).pop(true),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Delete', maxLines: 1, softWrap: false),
              ),
            ],
          ),
        );
      },
    );
    if (confirmed != true || !mounted) return;
    try {
      await VaultService.instance.deleteFolder(folder.uuid);
      // Records were trashed by the deletion, so both lists have to follow.
      await _refreshList();
      await _loadFolders();
      unawaited(_loadTrashCount());
    } on VaultError catch (e) {
      if (mounted) {
        AppToast.snack(context, SnackBar(content: Text(e.userMessage)));
      }
    } catch (e) {
      if (mounted) {
        AppToast.snack(
          context,
          SnackBar(content: Text('Could not delete folder: $e')),
        );
      }
    }
  }

  Future<void> _showFolderMenu() async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: Colors.black.withValues(alpha: isDark ? 0.6 : 0.3),
      isScrollControlled: true,
      showDragHandle: false,
      // The sheet is its own route: starring updates the home screen's state,
      // but only this builder can repaint the stars the user just tapped.
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final theme = Theme.of(sheetContext);
          final dark = theme.brightness == Brightness.dark;
          final scheme = theme.colorScheme;
          final skipBlur = !kIsWeb && Platform.isAndroid;
          return SafeArea(
            bottom: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                child: _maybeBlur(
                  sigma: 28,
                  child: Container(
                    decoration: BoxDecoration(
                      color: dark
                          ? AppPalette.surfaceDark.withValues(
                              alpha: skipBlur ? 0.95 : 0.58,
                            )
                          : Colors.white.withValues(
                              alpha: skipBlur ? 0.97 : 0.55,
                            ),
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      border: Border.all(
                        color: dark
                            ? Colors.white.withValues(alpha: 0.20)
                            : Colors.white.withValues(alpha: 0.88),
                        width: 1.4,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: dark ? 0.55 : 0.16,
                          ),
                          blurRadius: 36,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Centered frosted drag handle
                          Center(
                            child: Container(
                              width: 42,
                              height: 4.5,
                              margin: const EdgeInsets.only(bottom: 16),
                              decoration: BoxDecoration(
                                color: dark
                                    ? Colors.white.withValues(alpha: 0.25)
                                    : Colors.black.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(
                                  AppRadius.md,
                                ),
                              ),
                            ),
                          ),
                          Text(
                            'Vault Folders',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              color: dark ? Colors.white : AppColors.mainBlack,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Organize and switch your vault context',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: dark
                                  ? Colors.white54
                                  : AppColors.mainBlack.withValues(alpha: 0.6),
                            ),
                          ),
                          const SizedBox(height: 16),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight:
                                  MediaQuery.sizeOf(context).height * 0.55,
                            ),
                            // A vault may hold more folders than fit on a short screen: the
                            // menu scrolls rather than overflowing its own layout.
                            child: ListView(
                              shrinkWrap: true,
                              padding: EdgeInsets.zero,
                              children: [
                                if (_folders.length > 1) ...[
                                  Card(
                                    elevation: 0,
                                    margin: EdgeInsets.zero,
                                    color: _currentFolder == null
                                        ? (dark
                                              ? Colors.white.withValues(
                                                  alpha: 0.12,
                                                )
                                              : AppColors.mainBlack.withValues(
                                                  alpha: 0.08,
                                                ))
                                        : (dark
                                              ? Colors.white.withValues(
                                                  alpha: 0.05,
                                                )
                                              : Colors.white.withValues(
                                                  alpha: 0.45,
                                                )),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.md,
                                      ),
                                      side: BorderSide(
                                        color: _currentFolder == null
                                            ? (dark
                                                  ? Colors.white.withValues(
                                                      alpha: 0.35,
                                                    )
                                                  : AppColors.mainBlack
                                                        .withValues(
                                                          alpha: 0.40,
                                                        ))
                                            : (dark
                                                  ? Colors.white.withValues(
                                                      alpha: 0.12,
                                                    )
                                                  : Colors.black.withValues(
                                                      alpha: 0.06,
                                                    )),
                                        width: _currentFolder == null
                                            ? 1.4
                                            : 1.0,
                                      ),
                                    ),
                                    child: ListTile(
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppRadius.md,
                                        ),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 2,
                                          ),
                                      leading: Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: _currentFolder == null
                                              ? (dark
                                                    ? Colors.white.withValues(
                                                        alpha: 0.16,
                                                      )
                                                    : AppColors.mainBlack
                                                          .withValues(
                                                            alpha: 0.12,
                                                          ))
                                              : (dark
                                                    ? Colors.white.withValues(
                                                        alpha: 0.08,
                                                      )
                                                    : Colors.black.withValues(
                                                        alpha: 0.05,
                                                      )),
                                          borderRadius: AppRadius.radiusSm,
                                        ),
                                        child: Icon(
                                          Icons.folder_copy_rounded,
                                          size: 20,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      title: Text(
                                        'All folders',
                                        style: TextStyle(
                                          fontWeight: _currentFolder == null
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                          fontSize: 15,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      subtitle: Text(
                                        '${ref.read(recordsProvider).length} records',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: dark
                                              ? Colors.white54
                                              : AppColors.mainBlack.withValues(
                                                  alpha: 0.6,
                                                ),
                                        ),
                                      ),
                                      trailing: _currentFolder == null
                                          ? Container(
                                              padding: const EdgeInsets.all(4),
                                              decoration: BoxDecoration(
                                                color: dark
                                                    ? Colors.white.withValues(
                                                        alpha: 0.16,
                                                      )
                                                    : AppColors.mainBlack
                                                          .withValues(
                                                            alpha: 0.10,
                                                          ),
                                                borderRadius:
                                                    AppRadius.radiusXs,
                                              ),
                                              child: Icon(
                                                Icons.check_rounded,
                                                size: 16,
                                                color: dark
                                                    ? Colors.white
                                                    : AppColors.mainBlack,
                                              ),
                                            )
                                          : null,
                                      onTap: () {
                                        setState(() => _currentFolder = null);
                                        Navigator.pop(sheetContext);
                                      },
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                ],
                                if (_folders.isEmpty)
                                  Card(
                                    elevation: 0,
                                    margin: EdgeInsets.zero,
                                    color: dark
                                        ? Colors.white.withValues(alpha: 0.05)
                                        : Colors.white.withValues(alpha: 0.45),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.md,
                                      ),
                                      side: BorderSide(
                                        color: dark
                                            ? Colors.white.withValues(
                                                alpha: 0.12,
                                              )
                                            : Colors.black.withValues(
                                                alpha: 0.06,
                                              ),
                                        width: 1.0,
                                      ),
                                    ),
                                    child: ListTile(
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppRadius.md,
                                        ),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 4,
                                          ),
                                      leading: Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: dark
                                              ? Colors.white.withValues(
                                                  alpha: 0.08,
                                                )
                                              : Colors.black.withValues(
                                                  alpha: 0.05,
                                                ),
                                          borderRadius: AppRadius.radiusSm,
                                        ),
                                        child: Icon(
                                          Icons.create_new_folder_rounded,
                                          size: 20,
                                          color: dark
                                              ? Colors.white70
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      title: Text(
                                        'Add folder',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 15,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      subtitle: Text(
                                        'Your vault needs at least one',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: dark
                                              ? Colors.white54
                                              : AppColors.mainBlack.withValues(
                                                  alpha: 0.6,
                                                ),
                                        ),
                                      ),
                                      onTap: () async {
                                        Navigator.pop(sheetContext);
                                        await _createFolderFromHome();
                                      },
                                    ),
                                  ),
                                for (final folder
                                    in (_folders.toList()..sort((a, b) {
                                      final aFavorite = _favoriteFolderUuids
                                          .contains(a.uuid);
                                      final bFavorite = _favoriteFolderUuids
                                          .contains(b.uuid);
                                      if (aFavorite != bFavorite) {
                                        return aFavorite ? -1 : 1;
                                      }
                                      return _folderPath(a)
                                          .toLowerCase()
                                          .compareTo(
                                            _folderPath(b).toLowerCase(),
                                          );
                                    }))) ...[
                                  _buildFolderMenuItem(
                                    sheetContext,
                                    setSheetState,
                                    folder,
                                    scheme,
                                    dark,
                                  ),
                                  const SizedBox(height: 8),
                                ],
                                if (_folders.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Card(
                                    elevation: 0,
                                    margin: EdgeInsets.zero,
                                    color: dark
                                        ? Colors.white.withValues(alpha: 0.04)
                                        : Colors.white.withValues(alpha: 0.35),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(
                                        AppRadius.md,
                                      ),
                                      side: BorderSide(
                                        color: dark
                                            ? Colors.white.withValues(
                                                alpha: 0.10,
                                              )
                                            : Colors.black.withValues(
                                                alpha: 0.06,
                                              ),
                                        width: 1.0,
                                      ),
                                    ),
                                    child: ListTile(
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppRadius.md,
                                        ),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 2,
                                          ),
                                      leading: Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: dark
                                              ? Colors.white.withValues(
                                                  alpha: 0.10,
                                                )
                                              : AppColors.mainBlack.withValues(
                                                  alpha: 0.08,
                                                ),
                                          borderRadius: AppRadius.radiusSm,
                                        ),
                                        child: Icon(
                                          Icons.add_rounded,
                                          size: 22,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      title: Text(
                                        'Create new folder',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 15,
                                          color: dark
                                              ? Colors.white
                                              : AppColors.mainBlack,
                                        ),
                                      ),
                                      trailing: Icon(
                                        Icons.chevron_right_rounded,
                                        color: dark
                                            ? Colors.white38
                                            : Colors.black38,
                                        size: 20,
                                      ),
                                      onTap: () async {
                                        Navigator.pop(sheetContext);
                                        await _createFolderFromHome();
                                      },
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildFolderMenuItem(
    BuildContext sheetContext,
    StateSetter setSheetState,
    rust.Folder folder,
    ColorScheme scheme,
    bool dark,
  ) {
    final isCurrent = _currentFolder == folder.uuid;
    final isFavorite = _favoriteFolderUuids.contains(folder.uuid);
    final showFavorite = _folders.length > 1 && isFavorite;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: isCurrent
          ? (dark
                ? Colors.white.withValues(alpha: 0.12)
                : AppColors.mainBlack.withValues(alpha: 0.08))
          : (dark
                ? Colors.white.withValues(alpha: 0.05)
                : Colors.white.withValues(alpha: 0.45)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(
          color: isCurrent
              ? (dark
                    ? Colors.white.withValues(alpha: 0.35)
                    : AppColors.mainBlack.withValues(alpha: 0.40))
              : (dark
                    ? Colors.white.withValues(alpha: 0.12)
                    : Colors.black.withValues(alpha: 0.06)),
          width: isCurrent ? 1.4 : 1.0,
        ),
      ),
      child: ListTile(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: isCurrent
                ? (dark
                      ? Colors.white.withValues(alpha: 0.16)
                      : AppColors.mainBlack.withValues(alpha: 0.12))
                : (showFavorite
                      ? AppColors.favorite.withValues(alpha: 0.15)
                      : (dark
                            ? Colors.white.withValues(alpha: 0.08)
                            : Colors.black.withValues(alpha: 0.05))),
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Icon(
            showFavorite ? Icons.folder_special_rounded : Icons.folder_rounded,
            size: 20,
            color: isCurrent
                ? (dark ? Colors.white : AppColors.mainBlack)
                : (showFavorite
                      ? AppColors.favorite
                      : (dark ? Colors.white70 : AppColors.mainBlack)),
          ),
        ),
        title: Text(
          _folderPath(folder),
          style: TextStyle(
            fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
            fontSize: 15,
            color: dark ? Colors.white : AppColors.mainBlack,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_folders.length > 1)
              IconButton(
                tooltip: isFavorite
                    ? 'Unset default folder'
                    : 'Set as default folder',
                icon: Icon(
                  isFavorite ? Icons.star : Icons.star_outline,
                  color: isFavorite
                      ? AppColors.favorite
                      : (dark ? Colors.white38 : Colors.black38),
                  size: 22,
                ),
                onPressed: () async {
                  final toggleFuture = _toggleFolderFavorite(folder);
                  // Immediately repaint the sheet so the star flips instantly.
                  if (sheetContext.mounted) {
                    setSheetState(() {});
                  }
                  await toggleFuture;
                  // Repaint again after disk commit settles.
                  if (sheetContext.mounted) {
                    setSheetState(() {});
                  }
                },
              ),
            IconButton(
              tooltip: 'Delete folder',
              icon: Icon(
                Icons.delete_outline_rounded,
                color: dark ? Colors.white38 : Colors.black38,
                size: 20,
              ),
              onPressed: () {
                Navigator.pop(sheetContext);
                unawaited(_deleteFolder(folder));
              },
            ),
          ],
        ),
        onTap: () {
          setState(() => _currentFolder = folder.uuid);
          Navigator.pop(sheetContext);
        },
      ),
    );
  }

  // ── 2. MONITOR TAB ───────────────────────────────────────────────────────

  Widget _buildMacosUiRefMonitorTab({
    required BuildContext context,
    required rust.PasswordHealth? health,
    required bool hasRecords,
    required int score,
    required String scoreLabel,
    required Color scoreColor,
    required int totalIssues,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = MacosUiTokens.accent(isDark);
    final allRecords = ref.watch(recordsProvider);

    if (!hasRecords) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(36),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                CupertinoIcons.shield,
                size: 48,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 14),
              Text(
                'Nothing to monitor yet',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Add logins to your vault to audit password strength, reuse, and expiring items.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    if (_loadingMonitor && health == null) {
      return const Center(child: RoundedSpinner());
    }

    final leakedCount = _breachedRecords.length;
    final weakCount = health?.weak.length ?? 0;
    final reusedCount = health?.reusedCount ?? 0;
    final staleCount = _staleLogins.length;
    final expiringCount = _expiring.length;
    final noTwoFactorCount = health?.noTwoFactor ?? 0;
    final actionableCount = _uniqueFlaggedUuids(health).length;
    final totalItems = allRecords.length;
    final healthyCount = (totalItems - actionableCount).clamp(0, totalItems);

    void openRecord(String uuid) {
      setState(() {
        _currentTab = _HomeTab.vault;
        _desktopScope = 'all';
        _currentFolder = null;
        _selectedRecordUuid = uuid;
      });
    }

    final entries =
        <
          ({
            String uuid,
            String title,
            String subtitle,
            String statusLabel,
            String actionLabel,
            bool primaryAction,
            Color color,
            IconData icon,
            int severity,
            int? strengthLevel,
          })
        >[];

    final redTone = MacosUiTokens.statusRed(isDark);
    final amberTone = MacosUiTokens.statusAmber(isDark);
    final purpleTone = MacosUiTokens.statusPurple(isDark);
    final tealTone = MacosUiTokens.statusTeal(isDark);
    final greenTone = MacosUiTokens.statusGreen(isDark);

    final activeFilter = _monitorCategory;
    if (activeFilter == null || activeFilter == _MonitorCategory.leaked) {
      for (final item in _breachedRecords) {
        final countLabel = item.breachCount == 1
            ? '1 data breach'
            : '${_formatBreachCount(item.breachCount)} data breaches';
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle:
              '${item.username.isNotEmpty ? "${item.username} · " : ""}seen in $countLabel',
          statusLabel: 'Leaked',
          actionLabel: 'Change',
          primaryAction: true,
          color: redTone,
          icon: CupertinoIcons.exclamationmark_shield_fill,
          severity: 5,
          strengthLevel: 1,
        ));
      }
    }

    if (health != null &&
        (activeFilter == null || activeFilter == _MonitorCategory.weak)) {
      for (final item in health.weak) {
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle:
              '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Weak password"}',
          statusLabel: 'Weak',
          actionLabel: 'Strengthen',
          primaryAction: true,
          color: amberTone,
          icon: CupertinoIcons.lock,
          severity: 4,
          strengthLevel: 1,
        ));
      }
    }

    if (health != null &&
        (activeFilter == null || activeFilter == _MonitorCategory.reused)) {
      for (final group in health.reused) {
        for (final item in group.items) {
          entries.add((
            uuid: item.uuid,
            title: item.title,
            subtitle:
                '${item.username.isNotEmpty ? "${item.username} · " : ""}same password on ${group.items.length} accounts',
            statusLabel: 'Reused',
            actionLabel: 'Review',
            primaryAction: false,
            color: purpleTone,
            icon: CupertinoIcons.doc_on_doc,
            severity: 3,
            strengthLevel: 2,
          ));
        }
      }
    }

    if (activeFilter == null || activeFilter == _MonitorCategory.expiring) {
      for (final item in _expiring) {
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle:
              '${_expiryKindLabel(item.kind)} · ${item.daysLeft < 0 ? "expired" : "expires"} ${item.expiresOn}',
          statusLabel: 'Expiring',
          actionLabel: 'Renew',
          primaryAction: item.daysLeft < 0,
          color: redTone,
          icon: CupertinoIcons.calendar,
          severity: item.daysLeft < 0 ? 4 : 2,
          strengthLevel: null,
        ));
      }
    }

    if (activeFilter == null || activeFilter == _MonitorCategory.stale) {
      for (final item in _staleLogins) {
        entries.add((
          uuid: item.uuid,
          title: item.title,
          subtitle: item.username.isNotEmpty
              ? '${item.username} · unchanged for 90+ days'
              : 'Unchanged for 90+ days',
          statusLabel: 'Old',
          actionLabel: 'Rotate',
          primaryAction: false,
          color: tealTone,
          icon: CupertinoIcons.clock,
          severity: 1,
          strengthLevel: 3,
        ));
      }
    }

    final q = _monitorSearchQuery.trim().toLowerCase();
    final filteredEntries = entries.where((e) {
      if (q.isEmpty) return true;
      return e.title.toLowerCase().contains(q) ||
          e.subtitle.toLowerCase().contains(q) ||
          e.statusLabel.toLowerCase().contains(q);
    }).toList();

    if (_monitorSortByName) {
      filteredEntries.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
    } else {
      filteredEntries.sort((a, b) => b.severity.compareTo(a.severity));
    }

    Widget summaryCard({required Widget child}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: BoxDecoration(
          color: MacosUiTokens.pillFill(isDark),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
        ),
        child: child,
      );
    }

    Widget legendDot(Color color, String label, int count) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color),
          ),
          const SizedBox(width: 5),
          Text(
            '$label ',
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
          Text(
            '$count',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
        ],
      );
    }

    final scoreCard = summaryCard(
      child: Row(
        children: [
          SizedBox(
            width: 60,
            height: 60,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 56,
                  height: 56,
                  child: RoundedSpinner(
                    value: (score / 100).clamp(0.0, 1.0),
                    strokeWidth: 6.5,
                    strokeCap: StrokeCap.round,
                    backgroundColor: isDark
                        ? Colors.white.withValues(alpha: 0.12)
                        : Colors.black.withValues(alpha: 0.08),
                    valueColor: AlwaysStoppedAnimation(scoreColor),
                  ),
                ),
                Text(
                  '$score',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Vault score: $scoreLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  totalIssues == 0
                      ? 'All credentials look strong'
                      : '$totalIssues security items to review',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < 6; i++) ...[
                      if (i > 0) const SizedBox(width: 4),
                      Expanded(
                        child: Container(
                          height: 10.0 + (i * 2.5),
                          decoration: BoxDecoration(
                            color: i == 5
                                ? accent
                                : accent.withValues(
                                    alpha: isDark ? 0.25 : 0.20,
                                  ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );

    final totalBarWeight = math.max(
      1,
      leakedCount +
          weakCount +
          reusedCount +
          expiringCount +
          staleCount +
          healthyCount,
    );
    final breakdownCard = summaryCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Health breakdown',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              Text(
                '$actionableCount flagged of $totalItems items',
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: SizedBox(
              height: 8,
              child: Row(
                children: [
                  if (leakedCount + expiringCount > 0)
                    Expanded(
                      flex: leakedCount + expiringCount,
                      child: Container(color: redTone),
                    ),
                  if (weakCount > 0)
                    Expanded(
                      flex: weakCount,
                      child: Container(color: amberTone),
                    ),
                  if (reusedCount > 0)
                    Expanded(
                      flex: reusedCount,
                      child: Container(color: purpleTone),
                    ),
                  if (staleCount > 0)
                    Expanded(
                      flex: staleCount,
                      child: Container(color: tealTone),
                    ),
                  if (healthyCount > 0 || actionableCount == 0)
                    Expanded(
                      flex: healthyCount > 0 ? healthyCount : totalBarWeight,
                      child: Container(color: greenTone),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              legendDot(redTone, 'Leaked', leakedCount),
              legendDot(amberTone, 'Weak', weakCount),
              legendDot(purpleTone, 'Reused', reusedCount),
              legendDot(
                redTone.withValues(alpha: 0.72),
                'Expiring',
                expiringCount,
              ),
              legendDot(tealTone, 'Old', staleCount),
            ],
          ),
        ],
      ),
    );

    return Material(
      color: Colors.transparent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxW = constraints.maxWidth;
          final isTight = maxW < 560;
          final stackCards = maxW < 680;
          final hPad = isTight ? 18.0 : 32.0;

          return ListView(
            padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 28),
            children: [
              // Header row: Password Monitor + circular refresh + Scan Now pill
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Password Monitor',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontSize: isTight ? 20 : 24,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _breachScanHadErrors
                              ? 'Local audit ready · background breach check retries automatically'
                              : _lastBreachScan != null
                              ? 'Auto background monitoring active · $leakedCount leaked (k-Anonymity)'
                              : 'Auto background audit & zero-knowledge breach monitor active',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (!isTight)
                    Tooltip(
                      message: 'Refresh local audit',
                      child: InkWell(
                        onTap: _loadingMonitor
                            ? null
                            : () => _loadMonitorData(ref.read(recordsProvider)),
                        customBorder: const RoundedRectangleBorder(
                          borderRadius: AppRadius.radiusSm,
                        ),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.radiusSm,
                            color: MacosUiTokens.pillFill(isDark),
                            border: Border.all(
                              color: MacosUiTokens.paneBorder(isDark),
                            ),
                          ),
                          child: Icon(
                            CupertinoIcons.refresh,
                            size: 16,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),

              // 2-card summary row (side-by-side on wide, stacked in Split View)
              if (stackCards) ...[
                scoreCard,
                const SizedBox(height: 10),
                breakdownCard,
              ] else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: scoreCard),
                    const SizedBox(width: 12),
                    Expanded(flex: 7, child: breakdownCard),
                  ],
                ),
              const SizedBox(height: 14),

              // Search pill + Sort pill
              Row(
                children: [
                  Expanded(
                    child: MacosSearchPill(
                      controller: _monitorSearchController,
                      focusNode: _monitorSearchFocusNode,
                      hintText: 'Search flagged items',
                      onChanged: (v) => setState(() => _monitorSearchQuery = v),
                      onClear: () {
                        _monitorSearchController.clear();
                        setState(() => _monitorSearchQuery = '');
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  MacosGlassPillButton(
                    label: _monitorSortByName ? 'Sort: Name' : 'Sort: Severity',
                    onPressed: () => setState(
                      () => _monitorSortByName = !_monitorSortByName,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Filter chips
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  MacosChoiceChip(
                    label: 'Flagged $actionableCount',
                    selected: _monitorCategory == null,
                    onTap: () => setState(() => _monitorCategory = null),
                  ),
                  MacosChoiceChip(
                    label: 'Leaked $leakedCount',
                    selected: _monitorCategory == _MonitorCategory.leaked,
                    onTap: () => setState(
                      () => _monitorCategory = _MonitorCategory.leaked,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'Weak $weakCount',
                    selected: _monitorCategory == _MonitorCategory.weak,
                    onTap: () => setState(
                      () => _monitorCategory = _MonitorCategory.weak,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'Reused $reusedCount',
                    selected: _monitorCategory == _MonitorCategory.reused,
                    onTap: () => setState(
                      () => _monitorCategory = _MonitorCategory.reused,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'Expiring $expiringCount',
                    selected: _monitorCategory == _MonitorCategory.expiring,
                    onTap: () => setState(
                      () => _monitorCategory = _MonitorCategory.expiring,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'Old $staleCount',
                    selected: _monitorCategory == _MonitorCategory.stale,
                    onTap: () => setState(
                      () => _monitorCategory = _MonitorCategory.stale,
                    ),
                  ),
                  MacosChoiceChip(
                    label: 'No 2FA $noTwoFactorCount',
                    selected: _monitorCategory == _MonitorCategory.noTwoFactor,
                    onTap: () => setState(
                      () => _monitorCategory = _MonitorCategory.noTwoFactor,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              if (_monitorCategory == _MonitorCategory.noTwoFactor) ...[
                summaryCard(
                  child: Row(
                    children: [
                      Icon(
                        CupertinoIcons.shield_lefthalf_fill,
                        size: 24,
                        color: accent,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          noTwoFactorCount == 0
                              ? 'All logins have 2FA configured.'
                              : '$noTwoFactorCount logins do not have a two-factor authenticator code yet. Open any login and click "Add two-factor authenticator…" to enable it.',
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurface,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ] else if (filteredEntries.isEmpty) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Column(
                      children: [
                        Icon(
                          CupertinoIcons.checkmark_shield_fill,
                          size: 38,
                          color: AppColors.success,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _monitorSearchQuery.isNotEmpty
                              ? 'No matching items'
                              : 'No issues in this category',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ] else ...[
                // Column headers
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Item',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 82,
                        child: Text(
                          'Status',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (!isTight)
                        SizedBox(
                          width: 96,
                          child: Text(
                            'Score',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      SizedBox(
                        width: 108,
                        child: Text(
                          'Action',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: MacosUiTokens.hairline(isDark)),
                for (final item in filteredEntries)
                  InkWell(
                    onTap: () => openRecord(item.uuid),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 10,
                        horizontal: 4,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: MacosUiTokens.hairline(isDark),
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              borderRadius: AppRadius.radiusSm,
                              color: item.color,
                            ),
                            child: Icon(
                              item.icon,
                              size: 16,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  formatRecordTitle(item.title),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                Text(
                                  item.subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 82,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: item.color.withValues(
                                    alpha: isDark ? 0.22 : 0.14,
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.sm,
                                  ),
                                ),
                                child: Text(
                                  item.statusLabel,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: isDark
                                        ? item.color.withValues(alpha: 0.95)
                                        : item.color,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (!isTight)
                            SizedBox(
                              width: 96,
                              child: item.strengthLevel != null
                                  ? Padding(
                                      padding: const EdgeInsets.only(right: 16),
                                      child: MacosStrengthSegments(
                                        score: item.strengthLevel!,
                                        compact: true,
                                      ),
                                    )
                                  : Text(
                                      '—',
                                      style: TextStyle(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                            ),
                          SizedBox(
                            width: 108,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: item.primaryAction
                                  ? FilledButton(
                                      onPressed: () => openRecord(item.uuid),
                                      style: FilledButton.styleFrom(
                                        backgroundColor: accent,
                                        foregroundColor: AppPalette.on(accent),
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: AppRadius.radiusSm,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                        minimumSize: const Size(0, 30),
                                      ),
                                      child: Text(
                                        item.actionLabel,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    )
                                  : MacosGlassPillButton(
                                      label: item.actionLabel,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 5,
                                      ),
                                      onPressed: () => openRecord(item.uuid),
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildMonitorTab() {
    final health = _passwordHealth;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // The monitor audits live records only; with nothing in the vault
    // there is no score to invent — say so instead of showing a fake 100.
    final hasRecords = ref.watch(recordsProvider).isNotEmpty;

    final score = _computeHealthScore(
      health,
      _staleLogins.length,
      _expiring.length,
    );
    final scoreLabel = score >= 85
        ? 'Excellent Security'
        : score >= 65
        ? 'Good Protection'
        : score >= 45
        ? 'Needs Attention'
        : 'Vulnerable Vault';

    final scoreColor = score >= 85
        ? AppColors.success
        : score >= 65
        ? AppColors.good
        : score >= 45
        ? AppColors.warningStrong
        : scheme.error;

    final totalIssues = _uniqueFlaggedUuids(health).length;

    final isDesktopShell =
        (isDesktopUi) || MediaQuery.sizeOf(context).width >= 768;

    if (isMacOSUi) {
      return _buildMacosUiRefMonitorTab(
        context: context,
        health: health,
        hasRecords: hasRecords,
        score: score,
        scoreLabel: scoreLabel,
        scoreColor: scoreColor,
        totalIssues: totalIssues,
      );
    }

    final topOffset = isDesktopShell ? 12.0 : floatingHeaderTopOffset(context);

    return PopScope(
      canPop: _monitorCategory == null && !_monitorSearchExpanded,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          if (_monitorSearchExpanded || _monitorSearchQuery.isNotEmpty) {
            _clearMonitorSearch();
          } else if (_monitorCategory != null) {
            setState(() {
              _monitorCategory = null;
              _selectedMonitorRecordUuid = null;
            });
          }
        }
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: !hasRecords
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.health_and_safety_outlined,
                            size: 56,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Nothing to monitor yet',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Add logins to your vault and the monitor will '
                            'score password health, flag weak and reused '
                            'credentials, and track expiring items.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : _loadingMonitor && health == null
                ? const Center(child: RoundedSpinner())
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final maxW = constraints.maxWidth;
                      final isWide = maxW >= 900;
                      final isTablet = maxW >= 600;
                      final hPad = isTablet ? 24.0 : 16.0;
                      final bottomPad = isWide ? 32.0 : 96.0;

                      if (_monitorCategory != null) {
                        return _buildMonitorCategoryDetails(
                          context: context,
                          category: _monitorCategory!,
                          health: health,
                          maxW: maxW,
                          hPad: hPad,
                          topPad: topOffset,
                          bottomPad: bottomPad,
                        );
                      }

                      final strongCount =
                          (health != null && health.scoreCounts.length >= 5)
                          ? (health.scoreCounts[3] + health.scoreCounts[4])
                          : 0;

                      final heroCard = Card(
                        elevation: 0,
                        margin: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.radiusLg,
                          side: BorderSide(
                            color: scoreColor.withValues(alpha: 0.25),
                            width: 1.2,
                          ),
                        ),
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: AppRadius.radiusLg,
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                scoreColor.withValues(alpha: 0.08),
                                scheme.surface.withValues(alpha: 0.0),
                              ],
                            ),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 22,
                          ),
                          child: Row(
                            children: [
                              Stack(
                                alignment: Alignment.center,
                                children: [
                                  SizedBox(
                                    width: 92,
                                    height: 92,
                                    child: RoundedSpinner(
                                      value: (score / 100.0).clamp(0.0, 1.0),
                                      strokeWidth: 9,
                                      strokeCap: StrokeCap.round,
                                      backgroundColor:
                                          scheme.surfaceContainerHighest,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        scoreColor,
                                      ),
                                    ),
                                  ),
                                  Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '$score',
                                        style: theme.textTheme.headlineMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w800,
                                              color: scoreColor,
                                              height: 1.0,
                                            ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '/ 100',
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(width: 24),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: scoreColor.withValues(
                                          alpha: 0.14,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          AppRadius.lg,
                                        ),
                                      ),
                                      child: Text(
                                        scoreLabel,
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                              color: scoreColor,
                                            ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      health == null || health.total == 0
                                          ? 'Add logins to your vault to monitor password health and weak credentials.'
                                          : '${health.total} accounts monitored · '
                                                '${totalIssues == 0 ? "All clear, no risks detected." : "$totalIssues items need attention."}',
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );

                      final metricGrid = _MonitorGrid(
                        leakedCount: _breachedRecords.length,
                        weakCount: health?.weak.length ?? 0,
                        reusedCount: health?.reusedCount ?? 0,
                        staleCount: _staleLogins.length,
                        expiringCardsCount: _expiring.length,
                        noTwoFactorCount: health?.noTwoFactor ?? 0,
                        strongCount: strongCount,
                        onSelectCategory: (cat) {
                          _clearMonitorSearch();
                          setState(() {
                            _monitorCategory = cat;
                            _selectedMonitorRecordUuid = null;
                          });
                        },
                      );

                      return SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          hPad,
                          topOffset,
                          hPad,
                          bottomPad,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight:
                                (constraints.maxHeight - topOffset - bottomPad)
                                    .clamp(0.0, double.infinity),
                          ),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 920),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  heroCard,
                                  const SizedBox(height: 18),
                                  metricGrid,
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (!isDesktopShell)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _buildMonitorFloatingHeader(context, health),
            ),
        ],
      ),
    );
  }

  void _clearMonitorSearch() {
    _monitorSearchController.clear();
    _monitorSearchFocusNode.unfocus();
    if (_monitorSearchExpanded || _monitorSearchQuery.isNotEmpty) {
      setState(() {
        _monitorSearchExpanded = false;
        _monitorSearchQuery = '';
      });
    }
  }

  Widget _buildMonitorFloatingHeader(
    BuildContext context,
    rust.PasswordHealth? health,
  ) {
    final category = _monitorCategory;
    final supportsSearch =
        category != null && category != _MonitorCategory.noTwoFactor;
    final isExpanded =
        supportsSearch &&
        (_monitorSearchExpanded || _monitorSearchQuery.isNotEmpty);

    if (!isExpanded) {
      return FloatingPillHeader(
        title: category == null
            ? 'Security Monitor'
            : _monitorCategoryTitle(category, health),
        showBackButton: category != null,
        backTooltip: 'Back to Security Monitor',
        onBack: () {
          _clearMonitorSearch();
          setState(() {
            _monitorCategory = null;
            _selectedMonitorRecordUuid = null;
          });
        },
        trailing: supportsSearch
            ? FloatingGlassIconButton(
                icon: Icons.search_rounded,
                tooltip: 'Search list',
                onTap: () {
                  setState(() => _monitorSearchExpanded = true);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _monitorSearchFocusNode.requestFocus();
                  });
                },
              )
            : null,
      );
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final field = Container(
      height: 44,
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.10),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
            blurRadius: skipBlur ? 4 : 14,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: TextField(
        controller: _monitorSearchController,
        focusNode: _monitorSearchFocusNode,
        textAlignVertical: TextAlignVertical.center,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: isDark ? Colors.white : AppColors.mainBlack,
        ),
        onChanged: (q) {
          noteUserInteraction?.call();
          setState(() => _monitorSearchQuery = q);
        },
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          fillColor: Colors.transparent,
          hintText: 'Search ${_monitorCategoryTitle(category, health)}…',
          hintStyle: TextStyle(
            fontSize: 14,
            color: isDark
                ? Colors.white.withValues(alpha: 0.50)
                : Colors.black.withValues(alpha: 0.45),
          ),
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 20,
            color: isDark ? Colors.white70 : Colors.black87,
          ),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 10,
          ),
          suffixIcon: _monitorSearchQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear_rounded, size: 18),
                  color: isDark ? Colors.white70 : Colors.black87,
                  padding: EdgeInsets.zero,
                  onPressed: () {
                    _monitorSearchController.clear();
                    setState(() => _monitorSearchQuery = '');
                  },
                )
              : null,
        ),
      ),
    );

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: [
            FloatingGlassIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: 'Close search',
              onTap: _clearMonitorSearch,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.lg),
                child: skipBlur
                    ? field
                    : BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                        child: field,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _monitorCategoryTitle(
    _MonitorCategory category,
    rust.PasswordHealth? health,
  ) => switch (category) {
    _MonitorCategory.leaked => 'Leaked Passwords (${_breachedRecords.length})',
    _MonitorCategory.weak => 'Weak Passwords (${health?.weak.length ?? 0})',
    _MonitorCategory.reused => 'Reused Passwords (${health?.reusedCount ?? 0})',
    _MonitorCategory.stale => 'Long Time No Change (${_staleLogins.length})',
    _MonitorCategory.expiring => 'Expiring Soon (${_expiring.length})',
    _MonitorCategory.noTwoFactor => 'Without 2FA (${health?.noTwoFactor ?? 0})',
  };

  Widget _buildMonitorCategoryDetails({
    required BuildContext context,
    required _MonitorCategory category,
    required rust.PasswordHealth? health,
    required double maxW,
    required double hPad,
    required double topPad,
    required double bottomPad,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDesktopShell =
        (isDesktopUi) || MediaQuery.sizeOf(context).width >= 768;
    final isSplit =
        (isDesktopShell || maxW >= 720) &&
        category != _MonitorCategory.noTwoFactor;

    void openRecord(String uuid) {
      if (isSplit) {
        setState(() => _selectedMonitorRecordUuid = uuid);
      } else {
        context.push('/vault/record/$uuid');
      }
    }

    final monitorQuery = _monitorSearchQuery.trim().toLowerCase();
    bool matchesText(List<String> fields) {
      if (monitorQuery.isEmpty) return true;
      for (final f in fields) {
        if (f.toLowerCase().contains(monitorQuery)) return true;
      }
      return false;
    }

    final leakedItems = _breachedRecords
        .where(
          (item) => matchesText([
            formatRecordTitle(item.title),
            item.title,
            item.username,
          ]),
        )
        .toList();

    final weakItems = (health?.weak ?? const <rust.PasswordHealthItem>[])
        .where(
          (item) => matchesText([
            formatRecordTitle(item.title),
            item.title,
            item.username,
            item.crackTime,
          ]),
        )
        .toList();

    final reusedGroups = <List<rust.PasswordHealthItem>>[
      if (health != null)
        for (final group in health.reused)
          if (group.items
                  .where(
                    (item) => matchesText([
                      formatRecordTitle(item.title),
                      item.title,
                      item.username,
                    ]),
                  )
                  .toList()
              case final matched when matched.isNotEmpty)
            matched,
    ];

    final staleItems = _staleLogins
        .where(
          (item) => matchesText([
            formatRecordTitle(item.title),
            item.title,
            item.username,
            item.primaryUri ?? '',
          ]),
        )
        .toList();

    final expiringItems = _expiring
        .where(
          (item) => matchesText([
            formatRecordTitle(item.title),
            item.title,
            _expiryKindLabel(item.kind),
            item.expiresOn,
          ]),
        )
        .toList();

    Widget buildListColumn({required bool singleColumn}) {
      return switch (category) {
        _MonitorCategory.leaked =>
          _breachedRecords.isEmpty
              ? _buildCategoryEmpty(
                  context,
                  _lastBreachScan == null
                      ? 'Run a breach scan to check your passwords privately.'
                      : 'No leaked passwords found.',
                )
              : leakedItems.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title: 'Leaked Passwords (${leakedItems.length})',
                        subtitle: 'Found in public data breaches (k-Anonymity)',
                        icon: Icons.gpp_bad_outlined,
                        tone: scheme.error,
                      ),
                    for (final item in leakedItems)
                      _MonitorRow(
                        icon: Icons.gpp_bad_outlined,
                        tone: scheme.error,
                        title: formatRecordTitle(item.title),
                        subtitle:
                            '${item.username.isNotEmpty ? "${item.username} · " : ""}seen in ${_formatBreachCount(item.breachCount)} breaches',
                        selected:
                            isSplit && _selectedMonitorRecordUuid == item.uuid,
                        onTap: () => openRecord(item.uuid),
                      ),
                  ],
                ),
        _MonitorCategory.weak =>
          health == null || health.weak.isEmpty
              ? _buildCategoryEmpty(context, 'No weak passwords found.')
              : weakItems.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title: 'Weak Passwords (${weakItems.length})',
                        subtitle: 'Guessable or easily crackable in minutes',
                        icon: Icons.warning_amber_rounded,
                        tone: scheme.error,
                      ),
                    if (singleColumn)
                      for (final item in weakItems)
                        _MonitorRow(
                          icon: Icons.gpp_bad_outlined,
                          tone: scheme.error,
                          title: formatRecordTitle(item.title),
                          subtitle:
                              '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Crackable in seconds"}',
                          subtitleColor: scheme.error,
                          selected: _selectedMonitorRecordUuid == item.uuid,
                          onTap: () => openRecord(item.uuid),
                        )
                    else
                      _ResponsiveMonitorCards(
                        children: [
                          for (final item in weakItems)
                            _MonitorRow(
                              margin: EdgeInsets.zero,
                              icon: Icons.gpp_bad_outlined,
                              tone: scheme.error,
                              title: formatRecordTitle(item.title),
                              subtitle:
                                  '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Crackable in seconds"}',
                              subtitleColor: scheme.error,
                              selected: _selectedMonitorRecordUuid == item.uuid,
                              onTap: () => openRecord(item.uuid),
                            ),
                        ],
                      ),
                  ],
                ),
        _MonitorCategory.reused =>
          health == null || health.reused.isEmpty
              ? _buildCategoryEmpty(context, 'No reused passwords found.')
              : reusedGroups.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title:
                            'Reused Passwords (${reusedGroups.fold<int>(0, (sum, g) => sum + g.length)} entries)',
                        subtitle: 'Accounts sharing the exact same password',
                        icon: Icons.copy_all_outlined,
                        tone: AppColors.attention,
                      ),
                    for (final groupItems in reusedGroups)
                      Card(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.radiusMd,
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  _ToneAvatar(
                                    icon: Icons.copy_all_outlined,
                                    tone: AppColors.attention,
                                    size: 36,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      'Shared by ${groupItems.length} accounts:',
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: AppColors.attention,
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              const Divider(height: 1),
                              for (final item in groupItems)
                                ListTile(
                                  dense: true,
                                  selected:
                                      _selectedMonitorRecordUuid == item.uuid,
                                  selectedTileColor: scheme.primary.withValues(
                                    alpha: 0.10,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: AppRadius.radiusSm,
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  leading: _ToneAvatar(
                                    icon: Icons.link_outlined,
                                    tone: AppColors.attention,
                                    size: 32,
                                  ),
                                  title: Text(
                                    formatRecordTitle(item.title),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: item.username.isNotEmpty
                                      ? Text(
                                          item.username,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        )
                                      : null,
                                  trailing: Icon(
                                    Icons.chevron_right,
                                    size: 18,
                                    color: scheme.outline,
                                  ),
                                  onTap: () => openRecord(item.uuid),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        _MonitorCategory.stale =>
          _staleLogins.isEmpty
              ? _buildCategoryEmpty(context, 'No stale passwords found.')
              : staleItems.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title: 'Long Time No Change (${staleItems.length})',
                        subtitle: 'Passwords unchanged for over 90 days',
                        icon: Icons.history_outlined,
                        tone: AppColors.warningStrong,
                      ),
                    if (singleColumn)
                      for (final item in staleItems)
                        _MonitorRow(
                          icon: Icons.history_outlined,
                          tone: AppColors.warningStrong,
                          title: formatRecordTitle(item.title),
                          subtitle: item.username.isNotEmpty
                              ? item.username
                              : 'Password not rotated recently',
                          selected: _selectedMonitorRecordUuid == item.uuid,
                          onTap: () => openRecord(item.uuid),
                        )
                    else
                      _ResponsiveMonitorCards(
                        children: [
                          for (final item in staleItems)
                            _MonitorRow(
                              margin: EdgeInsets.zero,
                              icon: Icons.history_outlined,
                              tone: AppColors.warningStrong,
                              title: formatRecordTitle(item.title),
                              subtitle: item.username.isNotEmpty
                                  ? item.username
                                  : 'Password not rotated recently',
                              selected: _selectedMonitorRecordUuid == item.uuid,
                              onTap: () => openRecord(item.uuid),
                            ),
                        ],
                      ),
                  ],
                ),
        _MonitorCategory.expiring =>
          _expiring.isEmpty
              ? _buildCategoryEmpty(context, 'No expiring cards or documents.')
              : expiringItems.isEmpty
              ? _buildCategoryEmpty(context, 'No matching items.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSplit)
                      _SectionTitle(
                        title: 'Expiring Soon (${expiringItems.length})',
                        subtitle: 'Cards and documents needing renewal',
                        icon: Icons.event_busy_outlined,
                        tone: AppColors.warningStrong,
                      ),
                    if (singleColumn)
                      for (final item in expiringItems)
                        _MonitorRow(
                          icon: switch (item.kind) {
                            'card' => Icons.credit_card,
                            'passport' => Icons.flight_outlined,
                            _ => Icons.directions_car_outlined,
                          },
                          tone: AppColors.warningStrong,
                          title: formatRecordTitle(item.title),
                          subtitle:
                              '${_expiryKindLabel(item.kind)} · '
                              '${item.daysLeft < 0 ? 'expired' : 'expires'} '
                              '${item.expiresOn}'
                              '${item.daysLeft < 0 ? '' : ' (${item.daysLeft} days)'}',
                          subtitleColor: AppColors.warningStrong,
                          subtitleWeight: FontWeight.w600,
                          selected: _selectedMonitorRecordUuid == item.uuid,
                          onTap: () => openRecord(item.uuid),
                        )
                    else
                      _ResponsiveMonitorCards(
                        children: [
                          for (final item in expiringItems)
                            _MonitorRow(
                              margin: EdgeInsets.zero,
                              icon: switch (item.kind) {
                                'card' => Icons.credit_card,
                                'passport' => Icons.flight_outlined,
                                _ => Icons.directions_car_outlined,
                              },
                              tone: AppColors.warningStrong,
                              title: formatRecordTitle(item.title),
                              subtitle:
                                  '${_expiryKindLabel(item.kind)} · '
                                  '${item.daysLeft < 0 ? 'expired' : 'expires'} '
                                  '${item.expiresOn}'
                                  '${item.daysLeft < 0 ? '' : ' (${item.daysLeft} days)'}',
                              subtitleColor: AppColors.warningStrong,
                              subtitleWeight: FontWeight.w600,
                              selected: _selectedMonitorRecordUuid == item.uuid,
                              onTap: () => openRecord(item.uuid),
                            ),
                        ],
                      ),
                  ],
                ),
        _MonitorCategory.noTwoFactor =>
          (health?.noTwoFactor ?? 0) == 0
              ? _buildCategoryEmpty(context, 'All logins have 2FA configured.')
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _SectionTitle(
                      title: 'Without 2FA (${health!.noTwoFactor})',
                      subtitle: 'Logins lacking time-based one-time password security',
                      icon: Icons.shield_outlined,
                      tone: scheme.outline,
                    ),
                    Card(
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Row(
                          children: [
                            _ToneAvatar(
                              icon: Icons.shield_outlined,
                              tone: scheme.outline,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Text(
                                '${health.noTwoFactor} accounts rely purely on single-factor passwords. '
                                'Link an authenticator key to critical accounts to prevent account takeover.',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
      };
    }

    if (isSplit) {
      final isDark = theme.brightness == Brightness.dark;
      final listWidth = maxW < 720 ? 250.0 : (maxW >= 1000 ? 340.0 : 280.0);
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: listWidth,
            child: ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: Container(
                  decoration: BoxDecoration(
                    color: isDark
                        ? AppPalette.surfaceDark.withValues(alpha: 0.65)
                        : AppPalette.canvasLight.withValues(alpha: 0.72),
                    border: Border(
                      right: BorderSide(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.08)
                            : Colors.black.withValues(alpha: 0.06),
                        width: 0.8,
                      ),
                    ),
                  ),
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(12, 8, 12, bottomPad),
                    child: buildListColumn(singleColumn: true),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: _selectedMonitorRecordUuid != null
                  ? RecordDetailScreen(
                      key: const ValueKey('desktop_monitor_detail'),
                      uuid: _selectedMonitorRecordUuid!,
                      embedded: true,
                      onClose: () =>
                          setState(() => _selectedMonitorRecordUuid = null),
                    )
                  : KeyedSubtree(
                      key: const ValueKey('desktop_monitor_empty'),
                      child: _buildDesktopEmptyDetail(context, scheme),
                    ),
            ),
          ),
        ],
      );
    }

    // Mobile single-column monitor category lists: use a lazy ListView.builder
    // so vaults with hundreds of weak/reused/stale entries only build the rows
    // visible in the viewport (avoiding a 170+ ms open freeze & scroll jank).
    final mobilePadding = EdgeInsets.fromLTRB(hPad, topPad, hPad, bottomPad);
    switch (category) {
      case _MonitorCategory.leaked when leakedItems.isNotEmpty:
        return ListView.builder(
          padding: mobilePadding,
          itemCount: leakedItems.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Leaked Passwords (${leakedItems.length})',
                subtitle: 'Found in public data breaches (k-Anonymity)',
                icon: Icons.gpp_bad_outlined,
                tone: scheme.error,
              );
            }
            final item = leakedItems[i - 1];
            return KeyedSubtree(
              key: ValueKey(item.uuid),
              child: _MonitorRow(
                icon: Icons.gpp_bad_outlined,
                tone: scheme.error,
                title: formatRecordTitle(item.title),
                subtitle:
                    '${item.username.isNotEmpty ? "${item.username} · " : ""}seen in ${_formatBreachCount(item.breachCount)} breaches',
                selected: false,
                onTap: () => openRecord(item.uuid),
              ),
            );
          },
        );
      case _MonitorCategory.weak when health != null && health.weak.isNotEmpty:
        final items = health.weak;
        return ListView.builder(
          padding: mobilePadding,
          itemCount: items.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Weak Passwords (${items.length})',
                subtitle: 'Guessable or easily crackable in minutes',
                icon: Icons.warning_amber_rounded,
                tone: scheme.error,
              );
            }
            final item = items[i - 1];
            return KeyedSubtree(
              key: ValueKey(item.uuid),
              child: _MonitorRow(
                icon: Icons.gpp_bad_outlined,
                tone: scheme.error,
                title: formatRecordTitle(item.title),
                subtitle:
                    '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Crackable in seconds"}',
                subtitleColor: scheme.error,
                selected: _selectedMonitorRecordUuid == item.uuid,
                onTap: () => openRecord(item.uuid),
              ),
            );
          },
        );
      case _MonitorCategory.reused
          when health != null && health.reused.isNotEmpty:
        final groups = health.reused;
        return ListView.builder(
          padding: mobilePadding,
          itemCount: groups.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Reused Passwords (${health.reusedCount} entries)',
                subtitle: 'Accounts sharing the exact same password',
                icon: Icons.copy_all_outlined,
                tone: AppColors.attention,
              );
            }
            final group = groups[i - 1];
            return Card(
              margin: const EdgeInsets.symmetric(vertical: 4),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _ToneAvatar(
                          icon: Icons.copy_all_outlined,
                          tone: AppColors.attention,
                          size: 36,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Shared by ${group.items.length} accounts:',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: AppColors.attention,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Divider(height: 1),
                    for (final item in group.items)
                      ListTile(
                        dense: true,
                        selected: _selectedMonitorRecordUuid == item.uuid,
                        selectedTileColor: scheme.primary.withValues(
                          alpha: 0.10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.radiusSm,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 6,
                        ),
                        leading: _ToneAvatar(
                          icon: Icons.link_outlined,
                          tone: AppColors.attention,
                          size: 32,
                        ),
                        title: Text(
                          formatRecordTitle(item.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: item.username.isNotEmpty
                            ? Text(
                                item.username,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              )
                            : null,
                        trailing: Icon(
                          Icons.chevron_right,
                          size: 18,
                          color: scheme.outline,
                        ),
                        onTap: () => openRecord(item.uuid),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      case _MonitorCategory.stale when _staleLogins.isNotEmpty:
        final items = _staleLogins;
        return ListView.builder(
          padding: mobilePadding,
          itemCount: items.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Long Time No Change (${items.length})',
                subtitle: 'Passwords unchanged for over 90 days',
                icon: Icons.history_outlined,
                tone: AppColors.warningStrong,
              );
            }
            final item = items[i - 1];
            return KeyedSubtree(
              key: ValueKey(item.uuid),
              child: _MonitorRow(
                icon: Icons.history_outlined,
                tone: AppColors.warningStrong,
                title: formatRecordTitle(item.title),
                subtitle: item.username.isNotEmpty
                    ? item.username
                    : 'Password not rotated recently',
                selected: _selectedMonitorRecordUuid == item.uuid,
                onTap: () => openRecord(item.uuid),
              ),
            );
          },
        );
      case _MonitorCategory.expiring when _expiring.isNotEmpty:
        final items = _expiring;
        return ListView.builder(
          padding: mobilePadding,
          itemCount: items.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return _SectionTitle(
                title: 'Expiring Soon (${items.length})',
                subtitle: 'Cards and documents needing renewal',
                icon: Icons.event_busy_outlined,
                tone: AppColors.warningStrong,
              );
            }
            final item = items[i - 1];
            return KeyedSubtree(
              key: ValueKey(item.uuid),
              child: _MonitorRow(
                icon: switch (item.kind) {
                  'card' => Icons.credit_card,
                  'passport' => Icons.flight_outlined,
                  _ => Icons.directions_car_outlined,
                },
                tone: AppColors.warningStrong,
                title: formatRecordTitle(item.title),
                subtitle:
                    '${_expiryKindLabel(item.kind)} · '
                    '${item.daysLeft < 0 ? 'expired' : 'expires'} '
                    '${item.expiresOn}'
                    '${item.daysLeft < 0 ? '' : ' (${item.daysLeft} days)'}',
                subtitleColor: AppColors.warningStrong,
                subtitleWeight: FontWeight.w600,
                selected: _selectedMonitorRecordUuid == item.uuid,
                onTap: () => openRecord(item.uuid),
              ),
            );
          },
        );
      default:
        return SingleChildScrollView(
          padding: mobilePadding,
          child: buildListColumn(singleColumn: false),
        );
    }
  }

  Widget _buildCategoryEmpty(BuildContext context, String message) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.check_circle_outline_rounded,
              size: 40,
              color: AppColors.success,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Nothing needs attention in this category.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The label a reminder row shows for an expiring item's kind.
  static String _expiryKindLabel(String kind) => switch (kind) {
    'card' => 'Card',
    'passport' => 'Passport',
    'license' => 'Driver\'s licence',
    _ => 'Document',
  };

  int _computeHealthScore(
    rust.PasswordHealth? health,
    int staleCount,
    int expiringCardsCount,
  ) {
    if (health == null || health.total == 0) return 100;
    double totalWeight = 0;
    for (int i = 0; i < health.scoreCounts.length; i++) {
      totalWeight += health.scoreCounts[i] * (i / 4.0);
    }
    double avgStrengthScore = (totalWeight / health.total) * 100;

    double reusePenalty = (health.reused.length * 8.0).clamp(0.0, 25.0);
    double weakPenalty = (health.weak.length * 10.0).clamp(0.0, 30.0);
    double stalePenalty = (staleCount * 2.0).clamp(0.0, 15.0);
    double cardPenalty = (expiringCardsCount * 5.0).clamp(0.0, 10.0);
    double noTwoFactorPenalty = (health.noTwoFactor * 1.5).clamp(0.0, 15.0);

    double finalScore =
        avgStrengthScore -
        reusePenalty -
        weakPenalty -
        stalePenalty -
        cardPenalty -
        noTwoFactorPenalty;
    return finalScore.clamp(10, 100).round();
  }

  // ── 3. GENERATOR TAB ───────────────────────────────────────────────────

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
    final accent = MacosUiTokens.accent(isDark);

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
              onTap: () => setState(() => _currentTab = _HomeTab.vault),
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
    final accent = MacosUiTokens.accent(isDark);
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
            setState(() {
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
                  ? MacosUiTokens.selectedPillFill(isDark)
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
      SettingsCategory.autofill => const AutofillSettingsScreen(
        showAppBar: false,
      ),
      SettingsCategory.browserExtension => const BrowserExtensionSettingsScreen(
        showAppBar: false,
      ),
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

// ── SUBWIDGETS ───────────────────────────────────────────────────────────────

/// The vault tab's expiry alert: one tap takes the user to the monitor,
/// where the items themselves are listed.
/// A compact notice/warning surfaced via the mobile home notification pill
/// and floating notice card.
class _HomeNotice {
  final String id;
  final String title;
  final String? subtitle;
  final IconData icon;
  final Color color;
  final String actionLabel;
  final VoidCallback onAction;

  const _HomeNotice({
    required this.id,
    required this.title,
    this.subtitle,
    required this.icon,
    required this.color,
    required this.actionLabel,
    required this.onAction,
  });
}

class _MonitorGrid extends StatelessWidget {
  final int leakedCount;
  final int weakCount;
  final int reusedCount;
  final int staleCount;
  final int expiringCardsCount;
  final int noTwoFactorCount;
  final int strongCount;
  final ValueChanged<_MonitorCategory> onSelectCategory;

  const _MonitorGrid({
    required this.leakedCount,
    required this.weakCount,
    required this.reusedCount,
    required this.staleCount,
    required this.expiringCardsCount,
    required this.noTwoFactorCount,
    required this.strongCount,
    required this.onSelectCategory,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final items = [
      (
        _MonitorCategory.leaked,
        'Leaked Passwords',
        'Seen in breaches',
        leakedCount,
        Icons.gpp_bad_outlined,
        leakedCount > 0 ? scheme.error : AppColors.success,
      ),
      (
        _MonitorCategory.weak,
        'Weak Passwords',
        'Easy to guess',
        weakCount,
        Icons.warning_amber_rounded,
        weakCount > 0 ? scheme.error : AppColors.success,
      ),
      (
        _MonitorCategory.reused,
        'Reused Passwords',
        'Shared credentials',
        reusedCount,
        Icons.copy_all_outlined,
        reusedCount > 0 ? AppColors.attention : AppColors.success,
      ),
      (
        _MonitorCategory.stale,
        'Stale (>90 days)',
        'Needs rotation',
        staleCount,
        Icons.history_outlined,
        staleCount > 0 ? AppColors.warningStrong : AppColors.success,
      ),
      (
        _MonitorCategory.expiring,
        'Expiring Cards',
        'Needs renewal',
        expiringCardsCount,
        Icons.credit_card_off_outlined,
        expiringCardsCount > 0 ? AppColors.warningStrong : AppColors.success,
      ),
      (
        _MonitorCategory.noTwoFactor,
        'Without 2FA',
        'Single-factor logins',
        noTwoFactorCount,
        Icons.shield_outlined,
        noTwoFactorCount > 0 ? scheme.outline : AppColors.success,
      ),
      (
        null,
        'Strong Logins',
        'Well protected',
        strongCount,
        Icons.verified_user_outlined,
        AppColors.success,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 600 ? 3 : 2;
        const spacing = 14.0;
        final itemWidth =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final (category, label, hint, count, icon, tone) in items)
              SizedBox(
                width: itemWidth,
                child: Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: AppRadius.radiusMd,
                    side: BorderSide(
                      color: tone.withValues(alpha: 0.18),
                      width: 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: category == null
                        ? null
                        : () => onSelectCategory(category),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              _ToneAvatar(icon: icon, tone: tone, size: 36),
                              if (category != null)
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 20,
                                  color: scheme.onSurfaceVariant.withValues(
                                    alpha: 0.65,
                                  ),
                                )
                              else
                                Icon(
                                  Icons.check_circle_rounded,
                                  size: 18,
                                  color: AppColors.success.withValues(
                                    alpha: 0.85,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '$count',
                            style: TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.w800,
                              color: tone,
                              height: 1.0,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            label,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            hint,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Arranges Security Monitor cards in a responsive multi-column grid on
/// tablet and desktop so rows never stretch awkwardly across wide screens.
class _ResponsiveMonitorCards extends StatelessWidget {
  final List<Widget> children;

  const _ResponsiveMonitorCards({required this.children});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final columns = w >= 600 ? 2 : 1;
        const spacing = 12.0;
        final itemWidth = (w - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: 10,
          children: [
            for (final child in children)
              SizedBox(width: itemWidth, child: child),
          ],
        );
      },
    );
  }
}

/// The tinted chip that gives a monitor row a face instead of a bare
/// leading blank, so the card reads as an object rather than a line of text.
class _ToneAvatar extends StatelessWidget {
  final IconData icon;
  final Color tone;
  final double size;
  const _ToneAvatar({required this.icon, required this.tone, this.size = 40});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.14),
        borderRadius: AppRadius.radiusSm,
      ),
      child: Icon(icon, size: size * 0.5, color: tone),
    );
  }
}

/// One flagged record on the Monitor: what it is, what is wrong with it and
/// where to go to fix it — a card with a face, not text with an arrow.
class _MonitorRow extends StatelessWidget {
  final IconData icon;
  final Color tone;
  final String title;
  final String subtitle;
  final Color? subtitleColor;
  final FontWeight? subtitleWeight;
  final EdgeInsetsGeometry margin;
  final bool selected;
  final VoidCallback onTap;

  const _MonitorRow({
    required this.icon,
    required this.tone,
    required this.title,
    required this.subtitle,
    this.subtitleColor,
    this.subtitleWeight,
    this.margin = const EdgeInsets.symmetric(vertical: 4),
    this.selected = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: margin,
      color: selected ? scheme.primary.withValues(alpha: 0.12) : null,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.radiusMd,
        side: selected
            ? BorderSide(color: scheme.primary.withValues(alpha: 0.45))
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: AppRadius.radiusMd,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              _ToneAvatar(icon: icon, tone: tone),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: subtitleColor ?? scheme.onSurfaceVariant,
                        fontWeight: subtitleWeight,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right, size: 20, color: scheme.outline),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color tone;

  const _SectionTitle({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.tone,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 19, color: tone),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

const _addTypeOptions = <_AddTypeOption>[
  _AddTypeOption(type: 'login', label: 'Login', icon: Icons.password_rounded),
  _AddTypeOption(
    type: 'card',
    label: 'Payment Card',
    icon: Icons.credit_card_rounded,
  ),
  _AddTypeOption(
    type: 'identity',
    label: 'Identity',
    icon: Icons.badge_rounded,
  ),
  _AddTypeOption(
    type: 'authenticator',
    label: 'Authenticator (2FA)',
    icon: Icons.lock_clock_rounded,
  ),
  _AddTypeOption(
    type: 'wifi',
    label: 'Wi-Fi',
    icon: Icons.wifi_password_rounded,
  ),
  _AddTypeOption(
    type: 'sshKey',
    label: 'SSH Key',
    icon: Icons.terminal_rounded,
  ),
  _AddTypeOption(
    type: 'apiCredential',
    label: 'API',
    icon: Icons.webhook_rounded,
  ),
  _AddTypeOption(
    type: 'secureNote',
    label: 'Secure Note',
    icon: Icons.note_alt_rounded,
  ),
  _AddTypeOption(type: 'database', label: 'Database', icon: Icons.dns_rounded),
];

class _AddTypeOption {
  final String type;
  final String label;
  final IconData icon;

  const _AddTypeOption({
    required this.type,
    required this.label,
    required this.icon,
  });

  /// Neutral: types are told apart by icon (see [AppColors.forRecordType]).
  Color tone(bool isDark) => AppPalette.ink(isDark);
}

class _DesktopAddPanel extends StatefulWidget {
  final double width;
  final double maxHeight;
  final String? initialFolderUuid;

  const _DesktopAddPanel({
    required this.width,
    required this.maxHeight,
    required this.initialFolderUuid,
  });

  @override
  State<_DesktopAddPanel> createState() => _DesktopAddPanelState();
}

class _DesktopAddPanelState extends State<_DesktopAddPanel> {
  String? _selectedType;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Material(
      color: Colors.transparent,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: _maybeBlur(
          sigma: 24,
          child: Container(
            width: widget.width,
            constraints: BoxConstraints(maxHeight: widget.maxHeight),
            decoration: BoxDecoration(
              color: isDark
                  ? AppPalette.surfaceDark.withValues(alpha: 0.94)
                  : Colors.white.withValues(alpha: 0.96),
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.black.withValues(alpha: 0.10),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.38 : 0.14),
                  blurRadius: 28,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: _selectedType == null
                ? _buildTypeSelector(context, isDark)
                : SizedBox(
                    width: widget.width,
                    height: widget.maxHeight,
                    child: RecordEditScreen(
                      key: ValueKey(_selectedType),
                      uuid: null,
                      initialKind: _selectedType,
                      initialFolderUuid: widget.initialFolderUuid,
                      embedded: true,
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildTypeSelector(BuildContext context, bool isDark) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.add_circle_outline_rounded,
                size: 19,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Add to Vault',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'Select an item type',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Close',
                visualDensity: VisualDensity.compact,
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 19),
              ),
            ],
          ),
          const SizedBox(height: 12),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 3,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.0,
            children: [
              for (final option in _addTypeOptions)
                _AddOptionCard(
                  icon: option.icon,
                  title: option.label,
                  tone: option.tone(isDark),
                  onTap: () => setState(() => _selectedType = option.type),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AddOptionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final Color tone;
  final VoidCallback onTap;

  const _AddOptionCard({
    required this.icon,
    required this.title,
    required this.tone,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Material(
        color: isDark
            ? Colors.white.withValues(alpha: 0.055)
            : Colors.black.withValues(alpha: 0.035),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.black.withValues(alpha: 0.07),
            width: 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          splashColor: tone.withValues(alpha: 0.16),
          highlightColor: tone.withValues(alpha: 0.08),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        tone.withValues(alpha: isDark ? 0.26 : 0.20),
                        tone.withValues(alpha: isDark ? 0.10 : 0.06),
                      ],
                    ),
                    border: Border.all(
                      color: tone.withValues(alpha: isDark ? 0.40 : 0.30),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: tone.withValues(alpha: isDark ? 0.22 : 0.14),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Center(child: Icon(icon, color: tone, size: 24)),
                ),
                const SizedBox(height: 8),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                    letterSpacing: -0.2,
                    height: 1.15,
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.94)
                        : Colors.black.withValues(alpha: 0.88),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One record on the dashboard's Recent strip: a compact card answering
/// "where is the thing I just used" without opening a list page.
class _RecentCard extends StatelessWidget {
  final rust.RecordListItem record;
  final ColorScheme scheme;
  const _RecentCard({required this.record, required this.scheme});

  @override
  Widget build(BuildContext context) {
    final isCard = record.recordType == 'card';
    final subtitle = isCard
        ? (record.cardBrand ?? 'Payment card')
        : record.username.trim().isNotEmpty
        ? record.username
        : _recordTypeLabel(record.recordType);
    final tone = scheme.onSurface;
    final icon = switch (record.recordType) {
      'card' => Icons.credit_card_outlined,
      'identity' => Icons.badge_outlined,
      'authenticator' => Icons.pin_outlined,
      'secure_note' => Icons.sticky_note_2_outlined,
      'ssh_key' => Icons.terminal_outlined,
      'wifi' => Icons.wifi_outlined,
      'database' => Icons.storage_outlined,
      'api_credential' => Icons.api_outlined,
      'passkey' => Icons.vpn_key_outlined,
      _ => Icons.key_outlined,
    };

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skipBlur = !kIsWeb && Platform.isAndroid;
    final card = Container(
      decoration: BoxDecoration(
        color: isDark
            ? AppPalette.surfaceDark.withValues(alpha: skipBlur ? 0.94 : 0.82)
            : Colors.white.withValues(alpha: skipBlur ? 0.96 : 0.90),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.16)
              : Colors.black.withValues(alpha: 0.09),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.06),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: () => context.push('/vault/record/${record.uuid}'),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              children: [
                if (record.recordType == 'login')
                  VaultFavicon(
                    url: record.primaryUri,
                    title: record.title,
                    size: 36,
                  )
                else
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: tone.withValues(alpha: isDark ? 0.20 : 0.14),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: tone.withValues(alpha: isDark ? 0.30 : 0.18),
                        width: 1,
                      ),
                    ),
                    child: Icon(icon, color: tone, size: 18),
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        formatRecordTitle(
                          record.title,
                          fallback: _recordTypeLabel(record.recordType),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : AppColors.mainBlack,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.55)
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return SizedBox(
      width: 168,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: skipBlur
            ? card
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: card,
              ),
      ),
    );
  }

  static String _recordTypeLabel(String type) => switch (type) {
    'secure_note' => 'Secure note',
    'ssh_key' => 'SSH key',
    'api_credential' => 'API credential',
    'authenticator' => 'Authenticator',
    'passkey' => 'Passkey',
    _ => 'Login',
  };
}

class _DesktopCompactGenerator extends StatefulWidget {
  const _DesktopCompactGenerator();

  @override
  State<_DesktopCompactGenerator> createState() =>
      _DesktopCompactGeneratorState();
}

class _DesktopCompactGeneratorState extends State<_DesktopCompactGenerator> {
  int _length = 20;
  bool _pinMode = false;
  bool _upper = true;
  bool _lower = true;
  bool _digits = true;
  bool _symbols = true;
  bool _excludeAmbiguous = false;
  String _generated = '';
  bool _loading = false;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    setState(() => _loading = true);
    try {
      final pw = await VaultService.instance.generatePassword(
        rust.PasswordGeneratorOptions(
          length: _length,
          useUppercase: _pinMode ? false : _upper,
          useLowercase: _pinMode ? false : _lower,
          useDigits: _pinMode ? true : _digits,
          useSymbols: _pinMode ? false : _symbols,
          excludeAmbiguous: _pinMode ? false : _excludeAmbiguous,
        ),
      );
      if (mounted) {
        setState(() {
          _generated = pw;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _copy({bool closeAfter = false}) {
    if (_generated.isEmpty) return;
    ClipboardService.instance.copyWithAutoClear(_generated);
    setState(() => _copied = true);
    if (closeAfter) {
      Navigator.of(context).pop();
      return;
    }
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _setMode({required bool pin}) {
    if (_pinMode == pin) return;
    setState(() {
      _pinMode = pin;
      if (pin) {
        _length = _length.clamp(4, 12);
        if (_length > 8) _length = 6;
      } else {
        if (_length < 8) _length = 20;
      }
    });
    _generate();
  }

  void _toggleClass({
    bool? upper,
    bool? lower,
    bool? digits,
    bool? symbols,
    bool? ambiguous,
  }) {
    final nextUpper = upper ?? _upper;
    final nextLower = lower ?? _lower;
    final nextDigits = digits ?? _digits;
    final nextSymbols = symbols ?? _symbols;
    if (!nextUpper && !nextLower && !nextDigits && !nextSymbols) return;

    setState(() {
      _pinMode = false;
      _upper = nextUpper;
      _lower = nextLower;
      _digits = nextDigits;
      _symbols = nextSymbols;
      if (ambiguous != null) _excludeAmbiguous = ambiguous;
    });
    _generate();
  }

  int get _poolSize {
    if (_pinMode) return 10;
    int pool = 0;
    if (_upper) pool += _excludeAmbiguous ? 24 : 26;
    if (_lower) pool += _excludeAmbiguous ? 24 : 26;
    if (_digits) pool += _excludeAmbiguous ? 8 : 10;
    if (_symbols) pool += _excludeAmbiguous ? 31 : 32;
    return pool;
  }

  double get _entropyBits {
    final pool = _poolSize;
    if (pool <= 0 || _length <= 0) return 0.0;
    return _length * (math.log(pool) / math.ln2);
  }

  int get _strengthScore {
    final bits = _entropyBits;
    if (bits < 40) return 0;
    if (bits < 55) return 1;
    if (bits < 75) return 2;
    if (bits < 95) return 3;
    return 4;
  }

  List<TextSpan> _syntaxColoredSpans(
    String value,
    Color textColor,
    Color digitColor,
    Color symbolColor,
  ) {
    final spans = <TextSpan>[];
    for (final rune in value.runes) {
      final ch = String.fromCharCode(rune);
      final isDigit = rune >= 48 && rune <= 57;
      final isLetter =
          (rune >= 65 && rune <= 90) || (rune >= 97 && rune <= 122);
      spans.add(
        TextSpan(
          text: ch,
          style: TextStyle(
            color: isDigit ? digitColor : (isLetter ? textColor : symbolColor),
          ),
        ),
      );
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final scheme = theme.colorScheme;
    final accent = MacosUiTokens.accent(isDark);
    final symbolColor = isDark
        ? const Color(0xFFF59E0B)
        : AppPalette.amberLight;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Syntax-colored Password Preview Box + Regenerate circle button
        Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
          decoration: BoxDecoration(
            color: MacosUiTokens.pillFill(isDark),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: MacosUiTokens.paneBorder(isDark)),
          ),
          child: Row(
            children: [
              Expanded(
                child: _loading
                    ? const SizedBox(
                        height: 22,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: RoundedSpinner(strokeWidth: 2),
                          ),
                        ),
                      )
                    : SelectableText.rich(
                        TextSpan(
                          style: TextStyle(
                            fontFamily: AppFonts.macOsMono,
                            fontFamilyFallback: AppFonts.monoFallback,
                            fontSize: 16.5,
                            height: 1.3,
                            fontWeight: FontWeight.w500,
                          ),
                          children: _syntaxColoredSpans(
                            _generated,
                            scheme.onSurface,
                            accent,
                            symbolColor,
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 10),
              Tooltip(
                message: 'Regenerate',
                child: InkWell(
                  onTap: _loading ? null : _generate,
                  customBorder: const RoundedRectangleBorder(
                    borderRadius: AppRadius.radiusSm,
                  ),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      borderRadius: AppRadius.radiusSm,
                      color: MacosUiTokens.pillFill(isDark),
                      border: Border.all(
                        color: MacosUiTokens.paneBorder(isDark),
                      ),
                    ),
                    child: Icon(
                      CupertinoIcons.refresh,
                      size: 16,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 2. 5-segment strength bar
        MacosStrengthSegments(score: _strengthScore, compact: true),
        const SizedBox(height: 12),

        // 3. Mode chips (Random | PIN)
        Row(
          children: [
            MacosChoiceChip(
              label: 'Random',
              selected: !_pinMode,
              onTap: () => _setMode(pin: false),
            ),
            const SizedBox(width: 6),
            MacosChoiceChip(
              label: 'PIN',
              selected: _pinMode,
              onTap: () => _setMode(pin: true),
            ),
            const Spacer(),
            Text(
              '${_entropyBits.round()} bits',
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: 10),

        // 4. Inline Length slider + bold value
        Row(
          children: [
            Text(
              'Length',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: accent,
                  thumbColor: accent,
                  trackHeight: 3.5,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 7,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 14,
                  ),
                ),
                child: Slider(
                  value: _length.toDouble().clamp(
                    _pinMode ? 4.0 : 8.0,
                    _pinMode ? 12.0 : 64.0,
                  ),
                  min: _pinMode ? 4 : 8,
                  max: _pinMode ? 12 : 64,
                  divisions: _pinMode ? 8 : 56,
                  onChanged: (v) {
                    setState(() => _length = v.round());
                    _generate();
                  },
                ),
              ),
            ),
            SizedBox(
              width: 24,
              child: Text(
                '$_length',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ],
        ),

        if (!_pinMode) ...[
          const SizedBox(height: 6),
          // 5. Character set chips (A–Z | a–z | 0–9 | !@#)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              MacosChoiceChip(
                label: 'A–Z',
                selected: _upper,
                onTap: () => _toggleClass(upper: !_upper),
              ),
              MacosChoiceChip(
                label: 'a–z',
                selected: _lower,
                onTap: () => _toggleClass(lower: !_lower),
              ),
              MacosChoiceChip(
                label: '0–9',
                selected: _digits,
                onTap: () => _toggleClass(digits: !_digits),
              ),
              MacosChoiceChip(
                label: '!@#',
                selected: _symbols,
                onTap: () => _toggleClass(symbols: !_symbols),
              ),
            ],
          ),
        ],

        const SizedBox(height: 14),

        // 6. Footer: Circular Copy + Primary pill "Copy & Close"
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Tooltip(
              message: _copied ? 'Copied' : 'Copy',
              child: InkWell(
                onTap: _copy,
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
                  child: Icon(
                    _copied
                        ? CupertinoIcons.checkmark
                        : CupertinoIcons.doc_on_doc,
                    size: 16,
                    color: _copied ? AppColors.success : scheme.onSurface,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton(
              onPressed: () => _copy(closeAfter: true),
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
              child: Text(
                _copied ? 'Copied!' : 'Copy Password',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _VaultRecordCard extends StatelessWidget {
  final rust.RecordListItem record;
  final ColorScheme scheme;
  final VoidCallback onTap;

  const _VaultRecordCard({
    required this.record,
    required this.scheme,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isCard = record.recordType == 'card';
    final subtitle = isCard
        ? (record.cardBrand ?? 'Payment card')
        : record.username.trim().isNotEmpty
        ? record.username
        : _recordTypeLabel(record.recordType);
    final icon = switch (record.recordType) {
      'card' => Icons.credit_card_outlined,
      'identity' => Icons.badge_outlined,
      'authenticator' => Icons.pin_outlined,
      'secure_note' => Icons.sticky_note_2_outlined,
      'ssh_key' => Icons.terminal_outlined,
      'wifi' => Icons.wifi_outlined,
      'database' => Icons.storage_outlined,
      'api_credential' => Icons.api_outlined,
      'passkey' => Icons.vpn_key_outlined,
      _ => Icons.key_outlined,
    };
    final tone = scheme.onSurface;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isAndroid = !kIsWeb && Platform.isAndroid;

    return Card(
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      color: Colors.transparent,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          color: isDark
              ? AppPalette.surfaceDark.withValues(
                  alpha: isAndroid ? 0.96 : 0.88,
                )
              : Colors.white.withValues(alpha: isAndroid ? 0.98 : 0.94),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.16)
                : Colors.black.withValues(alpha: 0.09),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.07),
              blurRadius: isAndroid ? 4 : 16,
              offset: Offset(0, isAndroid ? 1 : 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Row(
                children: [
                  if (record.recordType != 'login')
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: tone.withValues(alpha: 0.14),
                      child: Icon(icon, color: tone),
                    )
                  else
                    VaultFavicon(
                      url: record.primaryUri,
                      title: record.title,
                      size: 48,
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          formatRecordTitle(
                            record.title,
                            fallback: _recordTypeLabel(record.recordType),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        if ((record.primaryUri ?? record.primaryUri ?? '')
                                .trim()
                                .isNotEmpty &&
                            !isCard) ...[
                          const SizedBox(height: 3),
                          Builder(
                            builder: (_) {
                              final uriInfo = formatUriDisplay(
                                (record.primaryUri ?? record.primaryUri)!,
                              );
                              return Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (uriInfo.isApp) ...[
                                    Icon(
                                      uriInfo.isAndroidApp
                                          ? Icons.android_rounded
                                          : Icons.phone_iphone_rounded,
                                      size: 13,
                                      color: scheme.outline,
                                    ),
                                    const SizedBox(width: 4),
                                  ] else if (uriInfo.isInsecureHttp) ...[
                                    const Tooltip(
                                      message: 'Insecure HTTP link',
                                      child: Icon(
                                        Icons.lock_open_rounded,
                                        size: 13,
                                        color: AppColors.warningStrong,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  Flexible(
                                    child: Text(
                                      uriInfo.display,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(color: scheme.outline),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                        // The live 2FA code lives in the row itself: reaching it
                        // through the detail screen is exactly the friction this
                        // list should not have. Tap copies; the ring counts the
                        // current step down.
                        if (hasTwoFactor(record)) ...[
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.06)
                                  : Colors.black.withValues(alpha: 0.04),
                              borderRadius: BorderRadius.circular(AppRadius.md),
                              border: Border.all(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.10)
                                    : Colors.black.withValues(alpha: 0.06),
                                width: 1,
                              ),
                            ),
                            child: TotpListCode(uuid: record.uuid),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (hasFavorite(record) || hasPasskey(record) || isCard) ...[
                    const SizedBox(width: 8),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (hasFavorite(record))
                          const Icon(
                            Icons.star_rounded,
                            size: 20,
                            color: AppColors.favorite,
                          ),
                        if (hasPasskey(record))
                          const Padding(
                            padding: EdgeInsets.only(top: 2),
                            child: Icon(
                              Icons.vpn_key_outlined,
                              size: 16,
                              color: AppColors.passkey,
                            ),
                          ),
                        if (isCard)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              Icons.credit_card_outlined,
                              size: 16,
                              color: scheme.secondary,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _recordTypeLabel(String type) => switch (type) {
    'secure_note' => 'Secure note',
    'ssh_key' => 'SSH key',
    'api_credential' => 'API credential',
    'authenticator' => 'Authenticator',
    'passkey' => 'Passkey',
    _ => 'Login',
  };
}

class _TypeCountCard extends StatelessWidget {
  final String label;
  final int count;
  final IconData icon;
  final Color tone;
  final VoidCallback onTap;

  const _TypeCountCard({
    required this.label,
    required this.count,
    required this.icon,
    required this.tone,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isAndroid = !kIsWeb && Platform.isAndroid;

    return Card(
      elevation: 0,
      color: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          color: isDark
              ? AppPalette.surfaceDark.withValues(
                  alpha: isAndroid ? 0.96 : 0.88,
                )
              : Colors.white.withValues(alpha: isAndroid ? 0.98 : 0.94),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.16)
                : Colors.black.withValues(alpha: 0.09),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.38 : 0.07),
              blurRadius: isAndroid ? 4 : 18,
              offset: Offset(0, isAndroid ? 1 : 4),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.center,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: tone.withValues(alpha: isDark ? 0.20 : 0.12),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        border: Border.all(
                          color: tone.withValues(alpha: isDark ? 0.30 : 0.18),
                          width: 1,
                        ),
                      ),
                      child: Icon(icon, color: tone, size: 18),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$count',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.5,
                        color: isDark ? Colors.white : AppColors.mainBlack,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.2,
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.70)
                            : Colors.black.withValues(alpha: 0.65),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final bool isFiltered;

  /// True while the vault holds no folder at all: there is nowhere to put an
  /// item yet, so the one action worth offering is making a folder.
  final bool needsFolder;
  final VoidCallback onAdd;
  final VoidCallback onCreateFolder;

  const _EmptyState({
    required this.isFiltered,
    required this.needsFolder,
    required this.onAdd,
    required this.onCreateFolder,
  });

  @override
  Widget build(BuildContext context) {
    final tone = Theme.of(context).colorScheme.onSurfaceVariant;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          needsFolder
              ? Icon(Icons.create_new_folder_outlined, size: 72, color: tone)
              : AppLogo(size: 64, color: tone),
          const SizedBox(height: 16),
          Text(
            isFiltered
                ? 'No results found.'
                : needsFolder
                ? 'No folders yet.'
                : 'No items yet.',
            style: TextStyle(fontSize: 18, color: tone),
          ),
          if (needsFolder && !isFiltered) ...[
            const SizedBox(height: 8),
            Text(
              'Add a folder to start filling your vault.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: tone),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onCreateFolder,
              icon: const Icon(Icons.add),
              label: const Text('Add folder'),
            ),
          ] else if (!isFiltered) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add your first item'),
            ),
          ],
        ],
      ),
    );
  }
}

class _RecordWarningInfo {
  final int severity; // 3=weak/critical, 2=reused/expiring, 1=old
  final IconData icon;
  final String tooltip;

  const _RecordWarningInfo({
    required this.severity,
    required this.icon,
    required this.tooltip,
  });

  Color color(bool isDark) {
    return switch (severity) {
      3 => isDark ? AppPalette.redDark : AppPalette.redLight,
      2 => isDark ? const Color(0xFFF59E0B) : AppPalette.amberLight,
      _ => isDark ? Color(0xFF9A9AA0) : const Color(0xFF6B6B70),
    };
  }
}
