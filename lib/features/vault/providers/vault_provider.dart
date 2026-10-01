import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/rust/api/core.dart' as rust;

/// All decrypted record summaries in memory. Cleared on lock.
final recordsProvider = StateProvider<List<rust.RecordListItem>>((ref) => []);

/// The active search query (empty means no filter).
final searchQueryProvider = StateProvider<String>((ref) => '');

/// The record type the floating dock is filtering on: `'login'`, `'card'`,
/// `'identity'` or `'authenticator'`; null shows everything.
final recordTypeFilterProvider = StateProvider<String?>((ref) => null);

/// Whether a list row carries 2FA — a standalone authenticator, or any other
/// record with a linked key.
bool hasTwoFactor(rust.RecordListItem r) =>
    r.recordType == 'authenticator' || r.hasTotp;

/// Filtered records: the dock's type filter and the search query, ANDed.
final filteredRecordsProvider = Provider<List<rust.RecordListItem>>((ref) {
  final records = ref.watch(recordsProvider);
  final query = ref.watch(searchQueryProvider).toLowerCase().trim();
  final type = ref.watch(recordTypeFilterProvider);

  return records.where((r) {
    if (type != null) {
      // The 2FA filter means "show everything with a code": standalone
      // authenticators *and* logins with a linked key. The Logins filter is
      // where a 2FA entry lives, too — a standalone authenticator is still an
      // account you sign in to, and the 2FA filter is what narrows the list
      // down to just the code-carrying entries. Other filters stay type-exact.
      final matches = switch (type) {
        'authenticator' => hasTwoFactor(r),
        'login' => r.recordType == 'login' || r.recordType == 'authenticator',
        _ => r.recordType == type,
      };
      if (!matches) return false;
    }
    if (query.isEmpty) return true;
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
