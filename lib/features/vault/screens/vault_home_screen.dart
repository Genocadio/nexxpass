import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/vault_errors.dart';
import '../../../core/rust/api/core.dart' as rust;
import '../../../services/clipboard_service.dart';
import '../../../services/favicon_cache.dart';
import '../../../services/totp_service.dart';
import '../../../services/vault_service.dart';
import '../../../widgets/totp_ticker.dart';
import '../../../app/tokens.dart';
import '../../../widgets/vault_favicon.dart';
import '../../autofill/autofill_bridge.dart';
import '../../autofill/autofill_platform_service.dart';
import '../../password_generator/screens/password_generator_screen.dart';
import '../../settings/providers/settings_provider.dart';
import '../../settings/screens/settings_screen.dart';
import '../providers/vault_provider.dart';

/// Navigation tabs on the home screen single dock.
enum _HomeTab { vault, monitor, generator, settings }

class VaultHomeScreen extends ConsumerStatefulWidget {
  const VaultHomeScreen({super.key});

  @override
  ConsumerState<VaultHomeScreen> createState() => _VaultHomeScreenState();
}

class _VaultHomeScreenState extends ConsumerState<VaultHomeScreen> {
  final _searchController = TextEditingController();
  _HomeTab _currentTab = _HomeTab.vault;

  /// Loading state for the vault list.
  bool _loading = true;

  /// Monitor state.
  rust.PasswordHealth? _passwordHealth;
  bool _loadingMonitor = false;
  List<rust.RecordListItem> _staleLogins = [];

  /// Cards, passports and licences expiring within 30 days (expired ones
  /// included) — computed in Rust from the encrypted payloads.
  List<rust.ExpiringItem> _expiring = [];

  /// The folder tree behind the vault tab's chips, and the folder currently
  /// being browsed (`null` = every live record).
  List<rust.Folder> _folders = [];
  final Set<String> _favoriteFolderUuids = {};
  String? _currentFolder;

  @override
  void initState() {
    super.initState();
    _loadRecords();
    _loadFolders();
    // Ensure a default 'personal' folder exists and migrate existing entries.
    _ensurePersonalFolder();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// Ensures a default 'personal' folder exists and migrate existing entries.
  Future<void> _ensurePersonalFolder() async {
    // First load folders to have up-to-date list
    await _loadFolders();

    // Check if a 'personal' folder already exists.
    String? personalFolderUuid;
    try {
      final personalFolder = _folders.firstWhere(
        (f) => f.name.toLowerCase() == 'personal',
      );
      personalFolderUuid = personalFolder.uuid;
    } catch (_) {
      // Not found, continue to create
    }

    if (personalFolderUuid == null) {
      // Create the 'personal' folder at root level.
      personalFolderUuid = await VaultService.instance.addFolder(
        name: 'Personal',
        parentUuid: null,
      );
      await _loadFolders();
      if (mounted) setState(() => _currentFolder = personalFolderUuid);
    }

    // Migrate existing records without folder to personal folder
    await _migrateRecordsToPersonalFolder(personalFolderUuid);
    await _refreshList();
  }

  Future<void> _migrateRecordsToPersonalFolder(
    String personalFolderUuid,
  ) async {
    final records = await VaultService.instance.listRecords();
    for (final record in records) {
      if (record.folderUuid == null) {
        // Update record to assign to personal folder
        final fullRecord = await VaultService.instance.getRecord(record.uuid);
        final updatedRecord = rust.Record(
          uuid: fullRecord.uuid,
          title: fullRecord.title,
          username: fullRecord.username,
          password: fullRecord.password,
          url: fullRecord.url,
          notes: fullRecord.notes,
          totpSecret: fullRecord.totpSecret,
          tags: fullRecord.tags,
          createdAt: fullRecord.createdAt,
          updatedAt: fullRecord.updatedAt,
          recordType: fullRecord.recordType,
          card: fullRecord.card,
          identity: fullRecord.identity,
          uris: fullRecord.uris,
          folderUuid: personalFolderUuid,
          attachments: fullRecord.attachments,
          trashedAt: fullRecord.trashedAt,
        );
        await VaultService.instance.updateRecord(updatedRecord);
      }
    }
  }

  Future<void> _loadRecords() async {
    _setLoading(true);
    var savedCount = 0;
    var conflicts = <AutofillSaveConflict>[];
    try {
      final pending = await processPendingAutofillSaves();
      savedCount = pending.savedCount;
      conflicts = pending.conflicts;
      await _refreshList();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text("Couldn't load your vault. Pull down to retry."),
            ),
          );
      }
    } finally {
      _setLoading(false);
    }

    for (final conflict in conflicts) {
      if (!mounted) {
        await _requeueConflict(conflict);
        continue;
      }
      await _confirmConflict(conflict);
    }
    if (!mounted) return;
    if (conflicts.isNotEmpty) {
      try {
        await _refreshList();
      } catch (_) {}
    }
    if (!mounted || savedCount == 0) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Saved $savedCount credential${savedCount > 1 ? "s" : ""} captured from autofill.',
          ),
        ),
      );
  }

  Future<void> _refreshList() async {
    final records = await VaultService.instance.listRecords();
    if (!mounted) return;
    ref.read(recordsProvider.notifier).state = records;
    // Folders may have been created, moved or deleted since the last load.
    _loadFolders();
    if (ref.read(websiteIconsEnabledProvider)) {
      FaviconCache.instance.warm(
        records
            .map((r) => extractDomain(r.url, title: r.title))
            .whereType<String>()
            .toSet(),
      );
    }
    _loadMonitorData(records);
  }

  void _setLoading(bool value) {
    if (!mounted || _loading == value) return;
    setState(() => _loading = value);
  }

  Future<void> _loadMonitorData(List<rust.RecordListItem> records) async {
    if (_loadingMonitor) return;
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

      if (mounted) {
        setState(() {
          _passwordHealth = health;
          _staleLogins = stale;
          _expiring = expiring;
          _loadingMonitor = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingMonitor = false);
    }
  }

  /// Refreshes the folder tree. Called on load and after the editor may have
  /// created, renamed or deleted a folder.
  Future<void> _loadFolders() async {
    try {
      final folders = await VaultService.instance.listFolders();
      if (!mounted) return;
      setState(() {
        _folders = folders;
        // A folder deleted elsewhere must not leave the tab pointing at it.
        if (_currentFolder != null &&
            !folders.any((f) => f.uuid == _currentFolder)) {
          _currentFolder = null;
        }
      });
    } catch (_) {
      // A v1 vault has no folders yet; the chip row simply stays absent.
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
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text('Discard'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'new'),
            child: const Text('Save as new'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'update'),
            child: const Text('Update'),
          ),
        ],
      ),
    );
    if (decision == null || decision == 'discard') return;
    final result = await resolveAutofillSave(
      conflict.capture,
      action: decision,
    );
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

  void _showAddSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 12),
                child: Text(
                  'Add to Vault',
                  style: Theme.of(ctx).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 3,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: .78,
                children: [
                  _AddOptionCard(
                    icon: Icons.key_outlined,
                    title: 'Login',
                    tone: Theme.of(ctx).colorScheme.primary,
                    onTap: () => _openNewRecord(ctx, 'login'),
                  ),
                  _AddOptionCard(
                    icon: Icons.credit_card_outlined,
                    title: 'Payment Card',
                    tone: Theme.of(ctx).colorScheme.secondary,
                    onTap: () => _openNewRecord(ctx, 'card'),
                  ),
                  _AddOptionCard(
                    icon: Icons.badge_outlined,
                    title: 'Identity',
                    tone: Theme.of(ctx).colorScheme.tertiary,
                    onTap: () => _openNewRecord(ctx, 'identity'),
                  ),
                  _AddOptionCard(
                    icon: Icons.pin_outlined,
                    title: 'Authenticator (2FA)',
                    tone: AppColors.authenticator,
                    onTap: () => _openNewRecord(ctx, 'authenticator'),
                  ),
                  _AddOptionCard(
                    icon: Icons.wifi_outlined,
                    title: 'Wi-Fi',
                    tone: AppColors.wifi,
                    onTap: () => _openNewRecord(ctx, 'wifi'),
                  ),
                  _AddOptionCard(
                    icon: Icons.terminal_outlined,
                    title: 'SSH Key',
                    tone: AppColors.sshKey,
                    onTap: () => _openNewRecord(ctx, 'sshKey'),
                  ),
                  _AddOptionCard(
                    icon: Icons.api_outlined,
                    title: 'API',
                    tone: AppColors.api,
                    onTap: () => _openNewRecord(ctx, 'apiCredential'),
                  ),
                  _AddOptionCard(
                    icon: Icons.sticky_note_2_outlined,
                    title: 'Secure Note',
                    tone: AppColors.secureNote,
                    onTap: () => _openNewRecord(ctx, 'secureNote'),
                  ),
                  _AddOptionCard(
                    icon: Icons.storage_outlined,
                    title: 'Database',
                    tone: AppColors.database,
                    onTap: () => _openNewRecord(ctx, 'database'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openNewRecord(BuildContext sheetContext, String type) {
    Navigator.of(sheetContext).pop();
    final folderParam = _currentFolder != null
        ? '?folder=$_currentFolder&type=$type'
        : '?type=$type';
    context.push('/vault/new$folderParam');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      body: switch (_currentTab) {
        _HomeTab.vault => _buildVaultTab(),
        _HomeTab.monitor => _buildMonitorTab(),
        _HomeTab.generator => _buildGeneratorTab(),
        _HomeTab.settings => _buildSettingsTab(),
      },
      bottomNavigationBar: SafeArea(
        bottom: true,
        child: _SingleDock(
          currentTab: _currentTab,
          onTabChanged: (tab) {
            setState(() => _currentTab = tab);
            if (tab == _HomeTab.monitor) {
              _loadMonitorData(ref.read(recordsProvider));
            }
          },
          onAdd: _showAddSheet,
        ),
      ),
    );
  }

  // ── 1. VAULT TAB ─────────────────────────────────────────────────────────

  Widget _buildVaultTab() {
    final allRecords = ref.watch(filteredRecordsProvider);
    final records = _currentFolder == null
        ? allRecords
        : allRecords.where((r) => r.folderUuid == _currentFolder).toList();
    final activeType = ref.watch(recordTypeFilterProvider);
    final scheme = Theme.of(context).colorScheme;
    final urgent = _expiring.where((e) => e.daysLeft <= 30).toList();

    return Column(
      children: [
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Expanded(child: _buildSearchField()),
                const SizedBox(width: 8),
                _buildFilterDropdown(activeType, scheme),
                IconButton(
                  tooltip: 'Recently deleted',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    await context.push('/trash');
                    if (mounted) await _refreshList();
                  },
                ),
              ],
            ),
          ),
        ),
        _buildActiveFolderPill(scheme),
        if (urgent.isNotEmpty)
          _ExpiryBanner(
            items: urgent,
            onTap: () {
              setState(() => _currentTab = _HomeTab.monitor);
              _loadMonitorData(ref.read(recordsProvider));
            },
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadRecords,
            child: _currentFolder == null
                ? _buildRootContent(records, scheme)
                : records.isEmpty
                ? LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      child: SizedBox(
                        height: constraints.maxHeight,
                        child: _loading
                            ? const Center(child: CircularProgressIndicator())
                            : _EmptyState(
                                isFiltered:
                                    _searchController.text.trim().isNotEmpty ||
                                    activeType != null,
                                onAdd: () => context.push('/vault/new'),
                              ),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(top: 4, bottom: 96),
                    itemCount: records.length,
                    itemBuilder: (context, i) {
                      final rec = records[i];
                      final isCard = rec.recordType == 'card';
                      final isAuthenticator = rec.recordType == 'authenticator';
                      return ListTile(
                        leading: isAuthenticator
                            ? CircleAvatar(
                                backgroundColor: scheme.tertiaryContainer,
                                child: Icon(
                                  Icons.pin_outlined,
                                  color: scheme.onTertiaryContainer,
                                ),
                              )
                            : isCard
                            ? CircleAvatar(
                                backgroundColor: scheme.secondaryContainer,
                                child: Icon(
                                  Icons.credit_card,
                                  color: scheme.onSecondaryContainer,
                                ),
                              )
                            : VaultFavicon(
                                url: rec.url,
                                title: rec.title,
                                size: 40,
                              ),
                        title: Text(rec.title),
                        subtitle: Text(
                          isCard
                              ? (rec.cardBrand ?? 'Payment card')
                              : rec.username,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (hasFavorite(rec)) ...[
                              const Icon(
                                Icons.star,
                                size: 18,
                                color: AppColors.favorite,
                              ),
                              const SizedBox(width: 4),
                            ],
                            if (hasTwoFactor(rec)) ...[
                              _TotpClockButton(uuid: rec.uuid),
                              const SizedBox(width: 4),
                            ],
                            const Icon(Icons.chevron_right),
                          ],
                        ),
                        onTap: () => context.push('/vault/record/${rec.uuid}'),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildActiveFolderPill(ColorScheme scheme) {
    final folder = _folderById(_currentFolder);
    final label = folder == null ? 'All folders' : _folderPath(folder);
    final count = ref
        .watch(filteredRecordsProvider)
        .where(
          (record) =>
              _currentFolder == null || record.folderUuid == _currentFolder,
        )
        .length;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Center(
        child: ActionChip(
          avatar: const Icon(Icons.folder_outlined, size: 18),
          label: Text('$label  ·  $count'),
          onPressed: _showFolderMenu,
        ),
      ),
    );
  }

  Widget _buildRootContent(
    List<rust.RecordListItem> records,
    ColorScheme scheme,
  ) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 96),
      children: [
        _buildFolderGrid(),
        if (records.isNotEmpty)
          ...records.map(
            (rec) => ListTile(
              leading: VaultFavicon(url: rec.url, title: rec.title, size: 40),
              title: Text(rec.title),
              subtitle: Text(
                rec.username,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/vault/record/${rec.uuid}'),
            ),
          ),
      ],
    );
  }

  Widget _buildSearchField() {
    final scheme = Theme.of(context).colorScheme;
    return TextField(
      controller: _searchController,
      onChanged: (q) => ref.read(searchQueryProvider.notifier).state = q,
      decoration: InputDecoration(
        hintText: 'Search your vault…',
        prefixIcon: const Icon(Icons.search),
        border: AppShapes.search,
        enabledBorder: AppShapes.search,
        focusedBorder: AppShapes.searchFocused(scheme),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 12,
        ),
        suffixIcon: _searchController.text.isNotEmpty
            ? IconButton(
                icon: const Icon(Icons.clear),
                onPressed: () {
                  _searchController.clear();
                  ref.read(searchQueryProvider.notifier).state = '';
                },
              )
            : null,
      ),
    );
  }

  Widget _buildFilterDropdown(String? activeType, ColorScheme scheme) {
    return PopupMenuButton<String>(
      tooltip: 'Filter records',
      initialValue: activeType ?? 'all',
      onSelected: (val) {
        ref.read(recordTypeFilterProvider.notifier).state = val == 'all'
            ? null
            : val;
      },
      itemBuilder: (context) => const [
        PopupMenuItem(
          value: 'all',
          child: Row(
            children: [
              Icon(Icons.apps_outlined, size: 18),
              SizedBox(width: 10),
              Text('All'),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'favorite',
          child: Row(
            children: [
              Icon(Icons.star_outline, size: 18, color: AppColors.favorite),
              SizedBox(width: 10),
              Text('Favorites'),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'login',
          child: Row(
            children: [
              Icon(Icons.key_outlined, size: 18),
              SizedBox(width: 10),
              Text('Logins'),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'card',
          child: Row(
            children: [
              Icon(Icons.credit_card_outlined, size: 18),
              SizedBox(width: 10),
              Text('Cards'),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'identity',
          child: Row(
            children: [
              Icon(Icons.badge_outlined, size: 18),
              SizedBox(width: 10),
              Text('Identities'),
            ],
          ),
        ),
      ],
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: activeType != null
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          shape: BoxShape.circle,
          border: activeType != null
              ? Border.all(
                  color: scheme.primary.withValues(alpha: 0.5),
                  width: 1.5,
                )
              : null,
        ),
        child: Center(
          child: Icon(
            activeType == 'favorite'
                ? Icons.star
                : activeType == 'login'
                ? Icons.key
                : activeType == 'card'
                ? Icons.credit_card
                : activeType == 'identity'
                ? Icons.badge
                : Icons.filter_list,
            size: 20,
            color: activeType != null
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  /// Folder grid view shown when All is selected.
  Widget _buildFolderGrid() {
    final allRecords = ref.watch(filteredRecordsProvider);
    final typeCounts = <String, int>{};
    for (final record in allRecords) {
      final type = record.recordType.isEmpty ? 'login' : record.recordType;
      typeCounts[type] = (typeCounts[type] ?? 0) + 1;
    }
    final typeMeta = <String, (String, IconData, Color)>{
      'login': (
        'Logins',
        Icons.key_outlined,
        Theme.of(context).colorScheme.primary,
      ),
      'card': (
        'Cards',
        Icons.credit_card_outlined,
        Theme.of(context).colorScheme.secondary,
      ),
      'identity': (
        'Identities',
        Icons.badge_outlined,
        Theme.of(context).colorScheme.tertiary,
      ),
      'authenticator': ('2FA', Icons.pin_outlined, AppColors.authenticator),
      'secure_note': (
        'Secure notes',
        Icons.sticky_note_2_outlined,
        AppColors.secureNote,
      ),
      'ssh_key': ('SSH keys', Icons.terminal_outlined, AppColors.sshKey),
      'wifi': ('Wi-Fi', Icons.wifi_outlined, AppColors.wifi),
      'database': ('Databases', Icons.storage_outlined, AppColors.database),
      'api_credential': ('API', Icons.api_outlined, AppColors.api),
    };

    return ListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
      children: [
        Text(
          'Your vault',
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 10),
        GridView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            childAspectRatio: .9,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
          ),
          children: typeMeta.entries.map((entry) {
            final meta = entry.value;
            return _TypeCountCard(
              label: meta.$1,
              count: typeCounts[entry.key] ?? 0,
              icon: meta.$2,
              tone: meta.$3,
              onTap: () =>
                  ref.read(recordTypeFilterProvider.notifier).state = entry.key,
            );
          }).toList(),
        ),
      ],
    );
  }

  Future<void> _toggleFolderFavorite(rust.Folder folder) async {
    final favorite = !_favoriteFolderUuids.contains(folder.uuid);
    try {
      await VaultService.instance.setFolderFavorite(
        uuid: folder.uuid,
        favorite: favorite,
      );
      if (!mounted) return;
      setState(() {
        if (favorite) {
          _favoriteFolderUuids.add(folder.uuid);
        } else {
          _favoriteFolderUuids.remove(folder.uuid);
        }
      });
    } on VaultError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(e.userMessage)));
      }
    }
  }

  /// Creates a folder nested under the one currently being browsed.
  Future<void> _createFolderFromHome() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New folder'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Folder name'),
          onSubmitted: (value) => Navigator.of(ctx).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      final uuid = await VaultService.instance.addFolder(
        name: name,
        parentUuid: _currentFolder,
      );
      await _loadFolders();
      if (mounted) setState(() => _currentFolder = uuid);
    } on VaultError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(e.userMessage)));
      }
    }
  }

  Future<void> _showFolderMenu() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.folder_copy_outlined),
              title: const Text('All folders'),
              trailing: _currentFolder == null ? const Icon(Icons.check) : null,
              onTap: () {
                setState(() => _currentFolder = null);
                Navigator.pop(sheetContext);
              },
            ),
            if (_folders.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('No folders yet'),
              ),
            for (final folder
                in (_folders.toList()..sort((a, b) {
                  final aFavorite = _favoriteFolderUuids.contains(a.uuid);
                  final bFavorite = _favoriteFolderUuids.contains(b.uuid);
                  if (aFavorite != bFavorite) return aFavorite ? -1 : 1;
                  return _folderPath(a)
                      .toLowerCase()
                      .compareTo(_folderPath(b).toLowerCase());
                })))
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(_folderPath(folder)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: _favoriteFolderUuids.contains(folder.uuid)
                          ? 'Remove folder favorite'
                          : 'Favorite folder',
                      icon: Icon(
                        _favoriteFolderUuids.contains(folder.uuid)
                            ? Icons.star
                            : Icons.star_outline,
                        color: _favoriteFolderUuids.contains(folder.uuid)
                            ? AppColors.favorite
                            : null,
                      ),
                      onPressed: () => _toggleFolderFavorite(folder),
                    ),
                    if (_currentFolder == folder.uuid) const Icon(Icons.check),
                  ],
                ),
                onTap: () {
                  setState(() => _currentFolder = folder.uuid);
                  Navigator.pop(sheetContext);
                },
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.create_new_folder_outlined),
              title: const Text('Create new folder'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await _createFolderFromHome();
              },
            ),
          ],
        ),
      ),
    );
  }

  // ── 2. MONITOR TAB ───────────────────────────────────────────────────────

  Widget _buildMonitorTab() {
    final health = _passwordHealth;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final allRecords = ref.watch(recordsProvider);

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

    return Column(
      children: [
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Security Monitor',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                IconButton.filledTonal(
                  icon: const Icon(Icons.refresh),
                  tooltip: 'Re-audit',
                  onPressed: () => _loadMonitorData(allRecords),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: _loadingMonitor && health == null
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: () => _loadMonitorData(allRecords),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                    children: [
                      // Overall Health Score Hero
                      Card(
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                          borderRadius: AppRadius.radiusLg,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Row(
                            children: [
                              Stack(
                                alignment: Alignment.center,
                                children: [
                                  SizedBox(
                                    width: 84,
                                    height: 84,
                                    child: CircularProgressIndicator(
                                      value: (score / 100.0).clamp(0.0, 1.0),
                                      strokeWidth: 8,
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
                                              fontWeight: FontWeight.bold,
                                              color: scoreColor,
                                            ),
                                      ),
                                      Text(
                                        '/100',
                                        style: theme.textTheme.labelSmall,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(width: 20),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      scoreLabel,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                            color: scoreColor,
                                          ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      health == null || health.total == 0
                                          ? 'Add logins to your vault to monitor password health and weak credentials.'
                                          : '${health.total} accounts monitored. '
                                                '${health.weak.length + health.reusedCount + _staleLogins.length + _expiring.length == 0 ? "No active security vulnerabilities detected." : "Review flagged items below to strengthen your vault."}',
                                      style: theme.textTheme.bodySmall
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
                      ),
                      const SizedBox(height: 16),

                      // Quick Metric Grid
                      _MonitorGrid(
                        weakCount: health?.weak.length ?? 0,
                        reusedCount: health?.reusedCount ?? 0,
                        staleCount: _staleLogins.length,
                        expiringCardsCount: _expiring.length,
                        noTwoFactorCount: health?.noTwoFactor ?? 0,
                      ),
                      const SizedBox(height: 16),

                      // 1. Weak Passwords Section
                      if (health != null && health.weak.isNotEmpty) ...[
                        _SectionTitle(
                          title: 'Weak Passwords (${health.weak.length})',
                          subtitle: 'Guessable or easily crackable in minutes',
                          icon: Icons.warning_amber_rounded,
                          tone: scheme.error,
                        ),
                        for (final item in health.weak)
                          Card(
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            child: ListTile(
                              title: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Crackable in seconds"}',
                                style: TextStyle(
                                  color: scheme.error,
                                  fontSize: 12,
                                ),
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () =>
                                  context.push('/vault/record/${item.uuid}'),
                            ),
                          ),
                        const SizedBox(height: 12),
                      ],

                      // 2. Reused Passwords / Duplicates Section
                      if (health != null && health.reused.isNotEmpty) ...[
                        _SectionTitle(
                          title:
                              'Reused Passwords (${health.reusedCount} entries)',
                          subtitle: 'Accounts sharing the exact same password',
                          icon: Icons.copy_all_outlined,
                          tone: AppColors.attention,
                        ),
                        for (final group in health.reused)
                          Card(
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Shared by ${group.items.length} accounts:',
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(color: AppColors.attention),
                                  ),
                                  const Divider(height: 12),
                                  for (final item in group.items)
                                    ListTile(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      title: Text(item.title),
                                      subtitle: item.username.isNotEmpty
                                          ? Text(item.username)
                                          : null,
                                      trailing: const Icon(
                                        Icons.chevron_right,
                                        size: 18,
                                      ),
                                      onTap: () => context.push(
                                        '/vault/record/${item.uuid}',
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                      ],

                      // 3. Stale Passwords (Long Time No Change)
                      if (_staleLogins.isNotEmpty) ...[
                        _SectionTitle(
                          title: 'Long Time No Change (${_staleLogins.length})',
                          subtitle: 'Passwords unchanged for over 90 days',
                          icon: Icons.history_outlined,
                          tone: AppColors.database,
                        ),
                        for (final item in _staleLogins)
                          Card(
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            child: ListTile(
                              title: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                item.username.isNotEmpty
                                    ? item.username
                                    : 'Password not rotated recently',
                                style: const TextStyle(fontSize: 12),
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () =>
                                  context.push('/vault/record/${item.uuid}'),
                            ),
                          ),
                        const SizedBox(height: 12),
                      ],

                      // 4. Expiring cards, passports and licences
                      if (_expiring.isNotEmpty) ...[
                        _SectionTitle(
                          title: 'Expiring Soon (${_expiring.length})',
                          subtitle: 'Cards and documents needing renewal',
                          icon: Icons.event_busy_outlined,
                          tone: AppColors.warningStrong,
                        ),
                        for (final item in _expiring)
                          Card(
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            child: ListTile(
                              leading: Icon(switch (item.kind) {
                                'card' => Icons.credit_card,
                                'passport' => Icons.flight_outlined,
                                _ => Icons.directions_car_outlined,
                              }, color: AppColors.favorite),
                              title: Text(item.title),
                              subtitle: Text(
                                '${_expiryKindLabel(item.kind)} · '
                                '${item.daysLeft < 0 ? 'expired' : 'expires'} '
                                '${item.expiresOn}'
                                '${item.daysLeft < 0 ? '' : ' (${item.daysLeft} days)'}',
                                style: TextStyle(
                                  color: AppColors.warningStrong,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () =>
                                  context.push('/vault/record/${item.uuid}'),
                            ),
                          ),
                        const SizedBox(height: 12),
                      ],

                      // 5. Without 2FA Alert
                      if (health != null && health.noTwoFactor > 0) ...[
                        _SectionTitle(
                          title: 'Without 2FA (${health.noTwoFactor})',
                          subtitle: 'Logins lacking time-based one-time password security',
                          icon: Icons.shield_outlined,
                          tone: scheme.outline,
                        ),
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              '${health.noTwoFactor} accounts rely purely on single-factor passwords. '
                              'Link an authenticator key to critical accounts to prevent account takeover.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
      ],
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
    return Column(
      children: [
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Text(
                  'Generator',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
        ),
        const Expanded(
          child: PasswordGeneratorScreen(
            showAppBar: false,
            padding: EdgeInsets.fromLTRB(16, 8, 16, 96),
          ),
        ),
      ],
    );
  }

  // ── 4. SETTINGS TAB ──────────────────────────────────────────────────────

  Widget _buildSettingsTab() {
    return Column(
      children: [
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Text(
                  'Settings',
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
        ),
        const Expanded(
          child: SettingsScreen(
            showAppBar: false,
            padding: EdgeInsets.fromLTRB(0, 8, 0, 96),
          ),
        ),
      ],
    );
  }
}

// ── SUBWIDGETS & SINGLE DOCK ─────────────────────────────────────────────────

class _SingleDock extends StatelessWidget {
  final _HomeTab currentTab;
  final ValueChanged<_HomeTab> onTabChanged;
  final VoidCallback onAdd;
  const _SingleDock({
    required this.currentTab,
    required this.onTabChanged,
    required this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      height: 64,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: AppRadius.pillAll,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.15),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          // 1. Vaults
          Expanded(
            child: _DockItem(
              icon: Icons.shield_outlined,
              activeIcon: Icons.shield,
              label: 'Vault',
              isSelected: currentTab == _HomeTab.vault,
              onTap: () => onTabChanged(_HomeTab.vault),
            ),
          ),
          // 2. Monitor
          Expanded(
            child: _DockItem(
              icon: Icons.speed_outlined,
              activeIcon: Icons.speed,
              label: 'Monitor',
              isSelected: currentTab == _HomeTab.monitor,
              onTap: () => onTabChanged(_HomeTab.monitor),
            ),
          ),
          // 3. Center Add Action Button
          Container(
            width: 48,
            height: 48,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            child: FloatingActionButton(
              heroTag: 'dock_add_button',
              elevation: 2,
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
              shape: const CircleBorder(),
              onPressed: onAdd,
              tooltip: 'Add item',
              child: const Icon(Icons.add, size: 26),
            ),
          ),
          // 4. Generator
          Expanded(
            child: _DockItem(
              icon: Icons.auto_fix_high_outlined,
              activeIcon: Icons.auto_fix_high,
              label: 'Generator',
              isSelected: currentTab == _HomeTab.generator,
              onTap: () => onTabChanged(_HomeTab.generator),
            ),
          ),
          // 5. Settings
          Expanded(
            child: _DockItem(
              icon: Icons.settings_outlined,
              activeIcon: Icons.settings,
              label: 'Settings',
              isSelected: currentTab == _HomeTab.settings,
              onTap: () => onTabChanged(_HomeTab.settings),
            ),
          ),
        ],
      ),
    );
  }
}

class _DockItem extends StatelessWidget {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _DockItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = isSelected ? scheme.primary : scheme.onSurfaceVariant;

    return Tooltip(
      message: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.radiusLg,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(isSelected ? activeIcon : icon, color: color, size: 22),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The vault tab's expiry alert: one tap takes the user to the monitor,
/// where the items themselves are listed.
class _ExpiryBanner extends StatelessWidget {
  final List<rust.ExpiringItem> items;
  final VoidCallback onTap;

  const _ExpiryBanner({required this.items, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final expired = items.where((i) => i.daysLeft < 0).length;
    final soon = items.length - expired;
    final parts = <String>[
      if (expired > 0) '$expired already expired',
      if (soon > 0) '$soon expiring within 30 days',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Material(
        color: theme.colorScheme.errorContainer,
        borderRadius: AppRadius.radiusMd,
        child: InkWell(
          borderRadius: AppRadius.radiusMd,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  Icons.event_busy_outlined,
                  color: theme.colorScheme.onErrorContainer,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '${items.length} card or document reminder${items.length == 1 ? '' : 's'}: '
                    '${parts.join(', ')}. Tap to review.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right,
                  color: theme.colorScheme.onErrorContainer,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MonitorGrid extends StatelessWidget {
  final int weakCount;
  final int reusedCount;
  final int staleCount;
  final int expiringCardsCount;
  final int noTwoFactorCount;

  const _MonitorGrid({
    required this.weakCount,
    required this.reusedCount,
    required this.staleCount,
    required this.expiringCardsCount,
    required this.noTwoFactorCount,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final items = [
      (
        'Weak Passwords',
        '$weakCount',
        Icons.warning_amber_rounded,
        weakCount > 0 ? scheme.error : scheme.primary,
      ),
      (
        'Reused Passwords',
        '$reusedCount',
        Icons.copy_all_outlined,
        reusedCount > 0 ? AppColors.attention : scheme.primary,
      ),
      (
        'Stale (>90 days)',
        '$staleCount',
        Icons.history_outlined,
        staleCount > 0 ? AppColors.database : scheme.primary,
      ),
      (
        'Expiring Cards',
        '$expiringCardsCount',
        Icons.credit_card_off_outlined,
        expiringCardsCount > 0 ? AppColors.warningStrong : scheme.primary,
      ),
      (
        'Without 2FA',
        '$noTwoFactorCount',
        Icons.shield_outlined,
        noTwoFactorCount > 0 ? scheme.outline : scheme.primary,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final itemWidth = (constraints.maxWidth - 12) / 2;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final (label, value, icon, tone) in items)
              SizedBox(
                width: itemWidth,
                child: Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(icon, size: 20, color: tone),
                        const SizedBox(height: 6),
                        Text(
                          value,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: tone,
                          ),
                        ),
                        Text(
                          label,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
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
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: tone),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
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
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.radiusMd,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: tone.withValues(alpha: 0.15),
                child: Icon(icon, color: tone),
              ),
              const SizedBox(height: 5),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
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
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.radiusMd,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: tone, size: 22),
              const SizedBox(height: 4),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: tone,
                ),
              ),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TotpClockButton extends StatefulWidget {
  final String uuid;
  const _TotpClockButton({required this.uuid});

  @override
  State<_TotpClockButton> createState() => _TotpClockButtonState();
}

class _TotpClockButtonState extends State<_TotpClockButton> {
  Timer? _confirmTimer;
  int _step = 30;
  bool _copied = false;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    _progress = _progressNow();
    TotpTicker.instance.addListener(_onTick);
  }

  @override
  void dispose() {
    TotpTicker.instance.removeListener(_onTick);
    _confirmTimer?.cancel();
    super.dispose();
  }

  void _onTick() {
    if (!mounted) return;
    final p = _progressNow();
    if ((p - _progress).abs() > 0.0005) {
      setState(() => _progress = p);
    }
  }

  double _progressNow() {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final stepMs = _step * 1000;
    final elapsedMs = nowMs % stepMs;
    return (stepMs - elapsedMs) / stepMs;
  }

  Future<void> _copyLiveCode() async {
    try {
      final rec = await VaultService.instance.getRecord(widget.uuid);
      final key = rec.totpSecret;
      if (key == null || key.isEmpty) return;
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final generated = await TotpService.instance.generate(key, nowSec);
      final code = generated.code;
      final step = generated.period;
      if (step != _step && mounted) {
        setState(() => _step = step);
      }
      ClipboardService.instance.copyWithAutoClear(code);
      if (!mounted) return;
      setState(() => _copied = true);
      _confirmTimer?.cancel();
      _confirmTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) setState(() => _copied = false);
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('2FA code copied.'),
            duration: Duration(seconds: 2),
          ),
        );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ringColor = _progress < 0.2 ? scheme.error : scheme.primary;

    return IconButton(
      icon: SizedBox(
        width: 28,
        height: 28,
        child: Stack(
          alignment: Alignment.center,
          children: [
            CircularProgressIndicator(
              value: _progress.clamp(0.0, 1.0),
              strokeWidth: 2.5,
              backgroundColor: scheme.surfaceContainerHighest,
              valueColor: AlwaysStoppedAnimation<Color>(ringColor),
            ),
            Icon(
              _copied ? Icons.check : Icons.schedule,
              size: 14,
              color: _copied ? AppColors.success : scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
      tooltip: 'Copy 2FA code',
      onPressed: _copyLiveCode,
    );
  }
}

class _EmptyState extends StatelessWidget {
  final bool isFiltered;
  final VoidCallback onAdd;

  const _EmptyState({required this.isFiltered, required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.lock_open_outlined,
            size: 72,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 16),
          Text(
            isFiltered ? 'No results found.' : 'No items yet.',
            style: TextStyle(
              fontSize: 18,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          if (!isFiltered) ...[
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
