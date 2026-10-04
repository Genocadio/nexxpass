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

/// Reserved tag marking a starred entry.
///
/// Stored in the existing `tags` list (purely additive — no migration), the
/// same choice the vault format made for `totp_secret`. Rust owns the
/// constant (`FAVORITE_TAG`); this copy exists only so the UI can read and
/// write the tag without a bridge round-trip, and must stay in sync.
const favoriteTag = 'fav';

/// Whether a list row is starred — favorites are offered first wherever
/// several entries could serve one app, identity or card.
bool hasFavorite(rust.RecordListItem r) => r.tags.contains(favoriteTag);

/// Whether a list row carries 2FA — a standalone authenticator, or any other
/// record with a linked key.
bool hasTwoFactor(rust.RecordListItem r) =>
    r.recordType == 'authenticator' || r.hasTotp;

/// Filtered records: the dock's type filter and the search query, ANDed —
/// then starred first.
final filteredRecordsProvider = Provider<List<rust.RecordListItem>>((ref) {
  final records = ref.watch(recordsProvider);
  final query = ref.watch(searchQueryProvider).toLowerCase().trim();
  final type = ref.watch(recordTypeFilterProvider);

  final filtered = records.where((r) {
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
        (r.cardBrand ?? '').toLowerCase().contains(query) ||
        // The site itself: "github" has to find the record you saved for
        // github.com even when its title is something else entirely.
        (r.url ?? '').toLowerCase().contains(query) ||
        // Notes and tags are part of the list projection now, so searching
        // "recovery" finds the entry whose notes say so. The reserved star
        // tag is skipped: searching "fav" must not dump every starred row.
        (r.notes ?? '').toLowerCase().contains(query) ||
        r.tags
            .where((tag) => tag != favoriteTag)
            .any((tag) => tag.toLowerCase().contains(query));
  }).toList();

  // Starred first, everything else in its original (recency) order — a
  // stable partition, never a full re-sort, so the list below the stars
  // doesn't dance around. The star lifts an entry within its search results
  // too, but only within them: this runs after the filter, so a star can
  // never surface a record the query didn't match — mirroring Rust's
  // "the star breaks ties, it never outranks a real match" rule.
  final favorites = <rust.RecordListItem>[];
  final rest = <rust.RecordListItem>[];
  for (final r in filtered) {
    (hasFavorite(r) ? favorites : rest).add(r);
  }
  return [...favorites, ...rest];
});

/// Whether a vault exists on disk, seeded once during bootstrap (and bumped
/// to `true` right after a vault is created).
///
/// `null` means "not probed yet": the router redirect treats that as "let it
/// through", exactly what the old async probe did when it failed, so an
/// unseeded container can never trap the user on onboarding. Keeping it here
/// is what lets the redirect stay **synchronous** — an async redirect made
/// every navigation await a disk probe.
final vaultExistsProvider = StateProvider<bool?>((ref) => null);


