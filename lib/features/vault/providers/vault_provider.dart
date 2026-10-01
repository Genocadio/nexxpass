import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/rust/api/core.dart' as rust;

/// All decrypted record summaries in memory. Cleared on lock.
final recordsProvider = StateProvider<List<rust.RecordListItem>>((ref) => []);

/// The active search query (empty means no filter).
final searchQueryProvider = StateProvider<String>((ref) => '');

/// Filtered records based on search query.
final filteredRecordsProvider = Provider<List<rust.RecordListItem>>((ref) {
  final records = ref.watch(recordsProvider);
  final query = ref.watch(searchQueryProvider).toLowerCase().trim();
  if (query.isEmpty) return records;
  return records.where((r) {
    return r.title.toLowerCase().contains(query) ||
        r.username.toLowerCase().contains(query) ||
        // A card's username is empty, so the brand is the only list-visible
        // field left to search on.
        (r.cardBrand ?? '').toLowerCase().contains(query);
  }).toList();
});

/// Whether the vault exists on disk.
final vaultExistsProvider = StateProvider<bool>((ref) => false);

/// Whether a vault operation (load, etc.) is in progress.
final vaultLoadingProvider = StateProvider<bool>((ref) => false);

/// Error from the last vault operation, if any.
final vaultErrorProvider = StateProvider<String?>((ref) => null);
