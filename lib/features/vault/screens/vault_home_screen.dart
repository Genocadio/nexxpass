import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../providers/vault_provider.dart';
import '../../../services/vault_service.dart';
import '../../../features/authentication/providers/auth_provider.dart';
import '../../../widgets/vault_favicon.dart';
import '../../autofill/autofill_bridge.dart';
import '../../autofill/autofill_platform_service.dart';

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
    try {
      context.go('/unlock');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final records = ref.watch(filteredRecordsProvider);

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
                hintText: 'Search logins and cards…',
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
                    isFiltered: _searchController.text.isNotEmpty,
                    onAdd: () => context.push('/vault/new'),
                  )
                : RefreshIndicator(
                    onRefresh: _loadRecords,
                    child: ListView.builder(
                      padding: const EdgeInsets.only(top: 8, bottom: 80),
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
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () =>
                              context.push('/vault/record/${rec.uuid}'),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.push('/vault/new'),
        icon: const Icon(Icons.add),
        label: const Text('Add item'),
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
