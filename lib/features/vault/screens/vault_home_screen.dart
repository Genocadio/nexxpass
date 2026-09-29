import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../providers/vault_provider.dart';
import '../../../services/vault_service.dart';
import '../../../features/authentication/providers/auth_provider.dart';
import '../../../widgets/vault_favicon.dart';
import '../../autofill/autofill_bridge.dart';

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
      final drainedCount = await processPendingAutofillSaves();
      final records = await VaultService.instance.listRecords();
      if (mounted) {
        ref.read(recordsProvider.notifier).state = records;
        if (drainedCount > 0) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Saved $drainedCount credential${drainedCount > 1 ? "s" : ""} captured from autofill.',
              ),
            ),
          );
        }
      }
    } catch (_) {}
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
                hintText: 'Search passwords…',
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
                        return ListTile(
                          leading: VaultFavicon(
                            url: null,
                            title: rec.title,
                            size: 40,
                          ),
                          title: Text(rec.title),
                          subtitle: Text(rec.username),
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
        label: const Text('Add password'),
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
            isFiltered ? 'No results found.' : 'No passwords yet.',
            style: const TextStyle(fontSize: 18, color: Colors.grey),
          ),
          if (!isFiltered) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add your first password'),
            ),
          ],
        ],
      ),
    );
  }
}
