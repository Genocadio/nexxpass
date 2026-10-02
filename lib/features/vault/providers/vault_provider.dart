import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/rust/api/core.dart' as rust;

/// All decrypted record summaries in memory. Cleared on lock.
final recordsProvider = StateProvider<List<rust.RecordListItem>>((ref) => []);

/// The active search query (empty means no filter).
final searchQueryProvider = StateProvider<String>((ref) => '');

/// The record type the floating dock is filtering on: `'login'`, `'card'`
/// or `'identity'`; null shows everything. The dock no longer offers a 2FA
/// filter (codes live with their records now), but `'authenticator'` still
/// narrows to code-carrying rows if something sets it directly.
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
      // Logins includes standalone authenticators: 2FA and logins are listed
      // together now, and an authenticator is still an account you sign in
      // to. A direct `'authenticator'` filter (no longer offered by the dock)
      // means "show everything with a code" — standalone authenticators
      // *and* logins with a linked key. Other filters stay type-exact.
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
