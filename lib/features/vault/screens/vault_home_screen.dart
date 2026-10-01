import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../providers/vault_provider.dart';
import '../../../services/favicon_cache.dart';
import '../../../services/vault_service.dart';
import '../../../features/authentication/providers/auth_provider.dart';
import '../../../widgets/vault_favicon.dart';
import '../../autofill/autofill_bridge.dart';
import '../../autofill/autofill_platform_service.dart';
import '../../settings/providers/settings_provider.dart';

class VaultHomeScreen extends ConsumerStatefulWidget {
  const VaultHomeScreen({super.key});

  @override
  ConsumerState<VaultHomeScreen> createState() => _VaultHomeScreenState();
}

class _VaultHomeScreenState extends ConsumerState<VaultHomeScreen> {
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadRecords();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadRecords() async {
    try {
      final pending = await processPendingAutofillSaves();
      // A capture that collides with an already-saved record is never written
      // silently: ask the user whether to update it in place first.
      for (final conflict in pending.conflicts) {
        if (!mounted) {
          await _requeueConflict(conflict);
          continue;
        }
        await _confirmConflict(conflict);
      }
      final records = await VaultService.instance.listRecords();
      if (mounted) {
        ref.read(recordsProvider.notifier).state = records;
        // Warm the icon cache from here so every download happens in the
        // background, silently — rows render from disk once it lands, with
        // no refresh and no announcement.
        if (ref.read(websiteIconsEnabledProvider)) {
          FaviconCache.instance.warm(
            records
                .map((r) => extractDomain(null, title: r.title))
                .whereType<String>()
                .toSet(),
          );
        }
        if (pending.savedCount > 0) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Saved ${pending.savedCount} credential${pending.savedCount > 1 ? "s" : ""} captured from autofill.',
              ),
            ),
          );
        }
      }
    } catch (_) {}
  }

  /// Offers Update / Save as new / Discard for a captured credential whose site
  /// already has a record, and only writes once the user has chosen.
  Future<void> _confirmConflict(AutofillSaveConflict conflict) async {
    final existingTitle = conflict.existing['title'] ?? '';
    final existingUsername = conflict.existing['username'] ?? '';
    final isCard = conflict.existing['recordType'] == 'card';
    // A card is identified by its number, which the collision check already
    // compared; there is no username to quote back to the user.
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
    final result =
        await resolveAutofillSave(conflict.capture, action: decision);
    if (result['success'] != true) {
      // Write failed (vault locked again mid-drain, …): keep the capture so
      // it can be confirmed on a later visit instead of losing it.
      await _requeueConflict(conflict);
    }
  }

  Future<void> _requeueConflict(AutofillSaveConflict conflict) async {
    try {
      await AutofillPlatformService.instance
          .addPendingSave(jsonEncode(conflict.capture));
    } catch (_) {
      // Best-effort: re-queueing must never break the vault screen.
    }
  }

  Future<void> _lock() async {
    try {
      await VaultService.instance.lockVault();
    } catch (_) {
      // Lock must not crash even if Rust throws.
    }
    if (!mounted) return;
    ref.read(isUnlockedProvider.notifier).state = false;
    ref.read(recordsProvider.notifier).state = [];
    ref.read(searchQueryProvider.notifier).state = '';
    ref.read(recordTypeFilterProvider.notifier).state = null;
    try {
      context.go('/unlock');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final records = ref.watch(filteredRecordsProvider);
    final activeType = ref.watch(recordTypeFilterProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('NexxPass'),
        actions: [
          IconButton(
            icon: const Icon(Icons.lock_outline),
            tooltip: 'Lock vault',
            onPressed: _lock,
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Settings',
            onPressed: () => context.push('/settings'),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: TextField(
              controller: _searchController,
              onChanged: (q) =>
                  ref.read(searchQueryProvider.notifier).state = q,
              decoration: InputDecoration(
                hintText: 'Search your vault…',
                prefixIcon: const Icon(Icons.search),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(30)),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
            ),
          ),
          Expanded(
            child: records.isEmpty
                ? _EmptyState(
                    isFiltered: _searchController.text.isNotEmpty ||
                        activeType != null,
                    onAdd: () => context.push('/vault/new'),
                  )
                : RefreshIndicator(
                    onRefresh: _loadRecords,
                    child: ListView.builder(
                      // Room for the floating dock plus its margin at the
                      // bottom of every page of the list.
                      padding: const EdgeInsets.only(top: 8, bottom: 104),
                      itemCount: records.length,
                      itemBuilder: (context, i) {
                        final rec = records[i];
                        final isCard = rec.recordType == 'card';
                        // An authenticator is a 2FA entry, not a credential:
                        // its own icon keeps it visually distinct from logins
                        // (its subtitle is the Rust-projected "Issuer
                        // (account)" label, so `username` needs no branch).
                        final isAuthenticator =
                            rec.recordType == 'authenticator';
                        return ListTile(
                          leading: isAuthenticator
                              ? CircleAvatar(
                                  backgroundColor: Theme.of(context)
                                      .colorScheme
                                      .tertiaryContainer,
                                  child: Icon(
                                    Icons.pin_outlined,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onTertiaryContainer,
                                  ),
                                )
                              : isCard
                              ? CircleAvatar(
                                  backgroundColor: Theme.of(context)
                                      .colorScheme
                                      .secondaryContainer,
                                  child: Icon(
                                    Icons.credit_card,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSecondaryContainer,
                                  ),
                                )
                              : VaultFavicon(
                                  url: null,
                                  title: rec.title,
                                  size: 40,
                                ),
                          title: Text(rec.title),
                          // A card has no username, and its number is
                          // deliberately absent from the list summary, so the
                          // brand is the only useful subtitle available here.
                          subtitle: Text(
                              isCard ? (rec.cardBrand ?? 'Payment card') : rec.username),
                          // 2FA reads on every entry that has it — a linked
                          // login wears the same badge as a standalone
                          // authenticator, so enabled entries never hide
                          // under a different type.
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (hasTwoFactor(rec))
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: Tooltip(
                                    message: '2FA enabled',
                                    child: Icon(
                                      Icons.pin_outlined,
                                      size: 18,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .tertiary,
                                    ),
                                  ),
                                ),
                              const Icon(Icons.chevron_right),
                            ],
                          ),
                          onTap: () =>
                              context.push('/vault/record/${rec.uuid}'),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: _FilterDock(
        selected: activeType,
        onToggle: (type) =>
            ref.read(recordTypeFilterProvider.notifier).state =
                ref.read(recordTypeFilterProvider) == type ? null : type,
        onAdd: () => context.push('/vault/new'),
      ),
    );
  }
}

/// The floating dock: type filters plus the add button.
///
/// Single-select — tapping the active type clears it (back to showing
/// everything), so there is no separate "All" button to hunt for. Icons keep
/// the dock narrow enough for a 360dp screen while the label under each icon
/// names the type outright.
class _FilterDock extends StatelessWidget {
  const _FilterDock({
    required this.selected,
    required this.onToggle,
    required this.onAdd,
  });

  final String? selected;
  final ValueChanged<String> onToggle;
  final VoidCallback onAdd;

  static const List<(String, String, IconData)> _filters = [
    ('login', 'Logins', Icons.key_outlined),
    ('card', 'Cards', Icons.credit_card_outlined),
    ('identity', 'Identities', Icons.badge_outlined),
    ('authenticator', '2FA', Icons.pin_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 6,
      color: scheme.surfaceContainerHigh,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (type, label, icon) in _filters) ...[
              _DockButton(
                label: label,
                icon: icon,
                selected: selected == type,
                onTap: () => onToggle(type),
              ),
              const SizedBox(width: 2),
            ],
            const SizedBox(width: 4),
            Container(width: 1, height: 28, color: scheme.outlineVariant),
            const SizedBox(width: 4),
            FloatingActionButton.small(
              heroTag: 'filter-dock-add',
              onPressed: onAdd,
              tooltip: 'Add item',
              child: const Icon(Icons.add),
            ),
          ],
        ),
      ),
    );
  }
}

/// One dock filter button: icon over label, tinted while its type is active.
class _DockButton extends StatelessWidget {
  const _DockButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground =
        selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
    return Tooltip(
      message: selected ? 'Show all items' : 'Show $label only',
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: selected ? scheme.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: foreground),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: foreground,
                ),
              ),
            ],
          ),
        ),
      ),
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
              label: const Text('Add your first login or card'),
            ),
          ],
        ],
      ),
    );
  }
}
