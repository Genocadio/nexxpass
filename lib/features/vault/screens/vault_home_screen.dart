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
import '../../../widgets/vault_favicon.dart';
import '../../autofill/autofill_bridge.dart';
import '../../autofill/autofill_platform_service.dart';
import '../../password_generator/screens/password_generator_screen.dart';
import '../../settings/providers/settings_provider.dart';
import '../../settings/screens/settings_screen.dart';
import '../providers/vault_provider.dart';

/// Navigation tabs on the home screen single dock.
enum _HomeTab {
  vault,
  monitor,
  generator,
  settings,
}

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
  String? _currentFolder;

  @override
  void initState() {
    super.initState();
    _loadRecords();
    _loadFolders();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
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

  Future<void> _renameFolder(rust.Folder folder) async {
    final controller = TextEditingController(text: folder.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename folder'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Folder name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (value) => Navigator.of(ctx).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      await VaultService.instance.updateFolder(
        uuid: folder.uuid,
        name: name,
        parentUuid: folder.parentUuid,
      );
      await _loadFolders();
    } on VaultError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(e.userMessage)));
      }
    }
  }

  Future<void> _deleteFolder(rust.Folder folder) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${folder.name}"?'),
        content: const Text(
          'Its subfolders and every record inside move up to the parent '
          'folder. Nothing is deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete folder'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await VaultService.instance.deleteFolder(folder.uuid);
      await _loadFolders();
      await _refreshList();
    } on VaultError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(e.userMessage)));
      }
    }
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
    final result = await resolveAutofillSave(conflict.capture, action: decision);
    if (result['success'] != true) {
      await _requeueConflict(conflict);
    }
  }

  Future<void> _requeueConflict(AutofillSaveConflict conflict) async {
    try {
      await AutofillPlatformService.instance
          .addPendingSave(jsonEncode(conflict.capture));
    } catch (_) {}
  }



  void _showAddSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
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
                  style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
              ),
              _AddOptionTile(
                icon: Icons.key_outlined,
                title: 'Login',
                subtitle: 'Username, password and 2FA key',
                tone: Theme.of(ctx).colorScheme.primary,
                onTap: () {
                  Navigator.of(ctx).pop();
                  context.push('/vault/new?type=login');
                },
              ),
              _AddOptionTile(
                icon: Icons.credit_card_outlined,
                title: 'Payment Card',
                subtitle: 'Credit, debit and virtual cards',
                tone: Theme.of(ctx).colorScheme.secondary,
                onTap: () {
                  Navigator.of(ctx).pop();
                  context.push('/vault/new?type=card');
                },
              ),
              _AddOptionTile(
                icon: Icons.badge_outlined,
                title: 'Identity',
                subtitle: 'Name, address, phone and IDs',
                tone: Theme.of(ctx).colorScheme.tertiary,
                onTap: () {
                  Navigator.of(ctx).pop();
                  context.push('/vault/new?type=identity');
                },
              ),
              _AddOptionTile(
                icon: Icons.pin_outlined,
                title: 'Authenticator (2FA)',
                subtitle: 'Time-based one-time password code',
                tone: Colors.amber.shade700,
                onTap: () {
                  Navigator.of(ctx).pop();
                  context.push('/vault/new?type=authenticator');
                },
              ),
            ],
          ),
        ),
      ),
    );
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
        if (urgent.isNotEmpty)
          _ExpiryBanner(
            items: urgent,
            onTap: () {
              setState(() => _currentTab = _HomeTab.monitor);
              _loadMonitorData(ref.read(recordsProvider));
            },
          ),
        if (_folders.isNotEmpty || _currentFolder != null) _buildFolderRow(scheme),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadRecords,
            child: records.isEmpty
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
                                    activeType != null ||
                                    _currentFolder != null,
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
                                child: Icon(Icons.pin_outlined, color: scheme.onTertiaryContainer),
                              )
                            : isCard
                                ? CircleAvatar(
                                    backgroundColor: scheme.secondaryContainer,
                                    child: Icon(Icons.credit_card, color: scheme.onSecondaryContainer),
                                  )
                                : VaultFavicon(
                                    url: rec.url,
                                    title: rec.title,
                                    size: 40,
                                  ),
                        title: Text(rec.title),
                        subtitle: Text(
                          isCard ? (rec.cardBrand ?? 'Payment card') : rec.username,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (hasFavorite(rec)) ...[
                              const Icon(Icons.star, size: 18, color: Colors.amber),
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

  Widget _buildSearchField() {
    return TextField(
      controller: _searchController,
      onChanged: (q) => ref.read(searchQueryProvider.notifier).state = q,
      decoration: InputDecoration(
        hintText: 'Search your vault…',
        prefixIcon: const Icon(Icons.search),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(30)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
        ref.read(recordTypeFilterProvider.notifier).state =
            val == 'all' ? null : val;
      },
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
              Icon(Icons.star_outline, size: 18, color: Colors.amber),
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
              ? Border.all(color: scheme.primary.withValues(alpha: 0.5), width: 1.5)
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

  /// Folder chips for the vault tab: All, Up (when nested), the current
  /// folder with rename/delete, its subfolders, and a create shortcut.
  Widget _buildFolderRow(ColorScheme scheme) {
    final current = _folderById(_currentFolder);
    final children = _folders
        .where((f) => f.parentUuid == _currentFolder && f.uuid != _currentFolder)
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: FilterChip(
              avatar: const Icon(Icons.folder_copy_outlined, size: 18),
              label: const Text('All'),
              selected: _currentFolder == null,
              onSelected: (_) => setState(() => _currentFolder = null),
            ),
          ),
          if (current != null) ...[
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ActionChip(
                avatar: const Icon(Icons.arrow_upward, size: 18),
                label: const Text('Up'),
                onPressed: () =>
                    setState(() => _currentFolder = current.parentUuid),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Chip(
                avatar: const Icon(Icons.folder_open, size: 18),
                label: Text(_folderPath(current)),
                backgroundColor: scheme.secondaryContainer,
              ),
            ),
            PopupMenuButton<String>(
              tooltip: 'Folder actions',
              icon: const Icon(Icons.more_vert, size: 18),
              onSelected: (value) {
                if (value == 'rename') _renameFolder(current);
                if (value == 'delete') _deleteFolder(current);
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'rename', child: Text('Rename')),
                PopupMenuItem(value: 'delete', child: Text('Delete folder')),
              ],
            ),
          ],
          for (final child in children)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ActionChip(
                avatar: const Icon(Icons.folder_outlined, size: 18),
                label: Text(child.name),
                onPressed: () => setState(() => _currentFolder = child.uuid),
              ),
            ),
          ActionChip(
            avatar: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: const Text('New'),
            onPressed: _createFolderFromHome,
          ),
        ],
      ),
    );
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
          decoration: const InputDecoration(
            labelText: 'Folder name',
            border: OutlineInputBorder(),
          ),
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

  // ── 2. MONITOR TAB ───────────────────────────────────────────────────────

  Widget _buildMonitorTab() {
    final health = _passwordHealth;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final allRecords = ref.watch(recordsProvider);

    final score = _computeHealthScore(health, _staleLogins.length, _expiring.length);
    final scoreLabel = score >= 85
        ? 'Excellent Security'
        : score >= 65
            ? 'Good Protection'
            : score >= 45
                ? 'Needs Attention'
                : 'Vulnerable Vault';

    final scoreColor = score >= 85
        ? Colors.green
        : score >= 65
            ? Colors.teal
            : score >= 45
                ? Colors.amber.shade800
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
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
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
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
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
                                  backgroundColor: scheme.surfaceContainerHighest,
                                  valueColor: AlwaysStoppedAnimation<Color>(scoreColor),
                                ),
                              ),
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '$score',
                                    style: theme.textTheme.headlineMedium?.copyWith(
                                      fontWeight: FontWeight.bold,
                                      color: scoreColor,
                                    ),
                                  ),
                                  Text('/100', style: theme.textTheme.labelSmall),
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
                                  style: theme.textTheme.titleMedium?.copyWith(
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
                                  style: theme.textTheme.bodySmall?.copyWith(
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
                          title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            '${item.username.isNotEmpty ? "${item.username} · " : ""}${item.crackTime.isNotEmpty ? item.crackTime : "Crackable in seconds"}',
                            style: TextStyle(color: scheme.error, fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => context.push('/vault/record/${item.uuid}'),
                        ),
                      ),
                    const SizedBox(height: 12),
                  ],

                  // 2. Reused Passwords / Duplicates Section
                  if (health != null && health.reused.isNotEmpty) ...[
                    _SectionTitle(
                      title: 'Reused Passwords (${health.reusedCount} entries)',
                      subtitle: 'Accounts sharing the exact same password',
                      icon: Icons.copy_all_outlined,
                      tone: Colors.deepOrange,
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
                                style: theme.textTheme.labelMedium?.copyWith(color: Colors.deepOrange),
                              ),
                              const Divider(height: 12),
                              for (final item in group.items)
                                ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(item.title),
                                  subtitle: item.username.isNotEmpty ? Text(item.username) : null,
                                  trailing: const Icon(Icons.chevron_right, size: 18),
                                  onTap: () => context.push('/vault/record/${item.uuid}'),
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
                      tone: Colors.indigo,
                    ),
                    for (final item in _staleLogins)
                      Card(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        child: ListTile(
                          title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            item.username.isNotEmpty ? item.username : 'Password not rotated recently',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => context.push('/vault/record/${item.uuid}'),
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
                      tone: Colors.amber.shade900,
                    ),
                    for (final item in _expiring)
                      Card(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        child: ListTile(
                          leading: Icon(
                            switch (item.kind) {
                              'card' => Icons.credit_card,
                              'passport' => Icons.flight_outlined,
                              _ => Icons.directions_car_outlined,
                            },
                            color: Colors.amber,
                          ),
                          title: Text(item.title),
                          subtitle: Text(
                            '${_expiryKindLabel(item.kind)} · '
                            '${item.daysLeft < 0 ? 'expired' : 'expires'} '
                            '${item.expiresOn}'
                            '${item.daysLeft < 0 ? '' : ' (${item.daysLeft} days)'}',
                            style: TextStyle(
                              color: Colors.amber.shade900,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => context.push('/vault/record/${item.uuid}'),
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
                          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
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

  int _computeHealthScore(rust.PasswordHealth? health, int staleCount, int expiringCardsCount) {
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

    double finalScore = avgStrengthScore - reusePenalty - weakPenalty - stalePenalty - cardPenalty - noTwoFactorPenalty;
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
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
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
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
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
        borderRadius: BorderRadius.circular(32),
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
        borderRadius: BorderRadius.circular(20),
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
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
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
        reusedCount > 0 ? Colors.deepOrange : scheme.primary,
      ),
      (
        'Stale (>90 days)',
        '$staleCount',
        Icons.history_outlined,
        staleCount > 0 ? Colors.indigo : scheme.primary,
      ),
      (
        'Expiring Cards',
        '$expiringCardsCount',
        Icons.credit_card_off_outlined,
        expiringCardsCount > 0 ? Colors.amber.shade900 : scheme.primary,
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
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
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
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                ),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AddOptionTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color tone;
  final VoidCallback onTap;

  const _AddOptionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.tone,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: tone.withValues(alpha: 0.15),
        child: Icon(icon, color: tone),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      onTap: onTap,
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
    final ringColor = _progress < 0.2 ? Colors.red : scheme.primary;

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
              color: _copied ? Colors.green : scheme.onSurfaceVariant,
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
          const Icon(Icons.lock_open_outlined, size: 72, color: Colors.grey),
          const SizedBox(height: 16),
          Text(
            isFiltered ? 'No results found.' : 'No items yet.',
            style: const TextStyle(fontSize: 18, color: Colors.grey),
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
