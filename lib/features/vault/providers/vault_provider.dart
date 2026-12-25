import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/rust_api.dart' as rust;
import '../../../services/vault_service.dart';

/// All decrypted record summaries in memory. Cleared on lock.
final recordsProvider = StateProvider<List<rust.RecordListItem>>((ref) => []);

/// Incremented whenever a folder is created, renamed, moved, starred, or
/// deleted outside `VaultHomeScreen` so the folder tree reloads only on real
/// folder mutations rather than on every record list change.
final foldersRevisionProvider = StateProvider<int>((ref) => 0);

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

/// Reserved tag marking a row carrying a passkey credential.
const passkeyTag = 'passkey';

/// Whether a list row is starred — favorites are offered first wherever
/// several entries could serve one app, identity or card.
bool hasFavorite(rust.RecordListItem r) => r.tags.contains(favoriteTag);

/// Whether a list row carries 2FA — a standalone authenticator, or any other
/// record with a linked key.
bool hasTwoFactor(rust.RecordListItem r) =>
    r.recordType == 'authenticator' || r.hasTotp;

/// Whether a list row carries a passkey — a standalone passkey record, or any
/// login entry with an attached passkey credential.
bool hasPasskey(rust.RecordListItem r) =>
    r.recordType == 'passkey' || r.tags.contains(passkeyTag);

/// Authenticator secrets for the rows currently showing a code, keyed by
/// record uuid.
///
/// The list projection carries `hasTotp` but deliberately *not* the secret: a
/// read that decrypts every record's authenticator key to render a summary is
/// a poor trade when only the rows on screen need one. So a row that shows a
/// code fetches its own secret once through [ensureTotpSecret], and
/// [finishVaultLock] empties the map so nothing outlives the session.
///
/// The value is the *stored* form (a bare base32 key or an `otpauth://` URI),
/// which is what [TotpService.generate] takes — the same thing the detail
/// screen already hands its code tile. An empty string is a cached "this row
/// has no usable secret" so such a row does not refetch on every rebuild.
final totpSecretsProvider = StateProvider<Map<String, String>>((_) => {});

final Map<String, Completer<void>> _inFlightTotpFetches = {};
final Set<String> _pendingTotpBatch = {};
bool _totpBatchScheduled = false;

int _totpSessionGeneration = 0;

/// Clears any in-flight or pending batched TOTP secret fetches and invalidates
/// any batches in flight so their results will not be written to state.
void clearPendingTotpBatch() {
  _totpSessionGeneration++;
  _totpBatchScheduled = false;
  _pendingTotpBatch.clear();
  _inFlightTotpFetches.clear();
}

/// Loads [uuid]'s authenticator secret into [totpSecretsProvider] if it is
/// not cached yet, so the row can generate its code without a second call.
///
/// Takes the ref's `read` (a `WidgetRef` and a `Ref` tear off to the same
/// shape) for the same reason [finishVaultLock] does: the caller keeps its own
/// concerns.
///
/// Requests in flight are deduped, and multiple row requests arriving within the
/// same frame/microtask are coalesced into a single concurrent batch that updates
/// [totpSecretsProvider] once, avoiding repeated rebuilds and popup jank.
Future<void> ensureTotpSecret(
  T Function<T>(ProviderListenable<T>) read,
  String uuid,
) async {
  if (read(totpSecretsProvider).containsKey(uuid)) return;
  if (_inFlightTotpFetches.containsKey(uuid)) {
    await _inFlightTotpFetches[uuid]!.future;
    return;
  }

  final completer = Completer<void>();
  _inFlightTotpFetches[uuid] = completer;
  _pendingTotpBatch.add(uuid);

  if (!_totpBatchScheduled) {
    _totpBatchScheduled = true;
    scheduleMicrotask(() async {
      _totpBatchScheduled = false;
      final batchUuids = _pendingTotpBatch.toList();
      _pendingTotpBatch.clear();

      if (batchUuids.isEmpty) return;

      final generation = _totpSessionGeneration;
      final results = await Future.wait(
        batchUuids.map((id) async {
          try {
            final record = await VaultService.instance.getRecord(id);
            return MapEntry(id, record.totpSecret ?? '');
          } catch (_) {
            return null;
          }
        }),
      );

      // If lock landed while fetching, discard results and do not write to state.
      if (generation != _totpSessionGeneration) {
        for (final id in batchUuids) {
          final c = _inFlightTotpFetches.remove(id);
          if (c != null && !c.isCompleted) {
            c.complete();
          }
        }
        return;
      }

      final current = read(totpSecretsProvider);
      final updates = <String, String>{};
      for (final entry in results) {
        if (entry != null) {
          updates[entry.key] = entry.value;
        }
      }
      read(totpSecretsProvider.notifier).state = {...current, ...updates};

      for (final id in batchUuids) {
        final c = _inFlightTotpFetches.remove(id);
        if (c != null && !c.isCompleted) {
          c.complete();
        }
      }
    });
  }

  await completer.future;
}

/// Whether a row belongs to a given dashboard card / list scope.
///
/// `null` means "everything". Logins includes standalone authenticators: 2FA
/// and logins are listed together now, and an authenticator is still an
/// account you sign in to. A direct `'authenticator'` scope means "show
/// everything with a code" — standalone authenticators *and* logins with a
/// linked key. A `'passkey'` scope means "show everything with a passkey" —
/// standalone passkeys and logins with an attached passkey.
bool matchesScope(rust.RecordListItem r, String? type) {
  if (type == null) return true;
  return switch (type) {
    'authenticator' => hasTwoFactor(r),
    'login' => r.recordType == 'login' || r.recordType == 'authenticator',
    'passkey' => hasPasskey(r),
    'favorite' => hasFavorite(r),
    _ => r.recordType == type,
  };
}

/// Filtered records: the active list scope and the search query, ANDed —
/// then starred first.
final filteredRecordsProvider = Provider<List<rust.RecordListItem>>((ref) {
  final records = ref.watch(recordsProvider);
  final query = ref.watch(searchQueryProvider).toLowerCase().trim();
  final type = ref.watch(recordTypeFilterProvider);

  final filtered = records.where((r) {
    if (!matchesScope(r, type)) return false;
    if (query.isEmpty) return true;
    return r.title.toLowerCase().contains(query) ||
        r.username.toLowerCase().contains(query) ||
        // A card's username is empty, so the brand is the only list-visible
        // field left to search on.
        (r.cardBrand ?? '').toLowerCase().contains(query) ||
        // The site itself: "github" has to find the record you saved for
        // github.com even when its title is something else entirely.
        (r.primaryUri ?? '').toLowerCase().contains(query) ||
        // Notes and tags are part of the list projection now, so searching
        // "recovery" finds the entry whose notes say so. The reserved star
        // and passkey tags are skipped: searching them must not dump every row.
        (r.notes ?? '').toLowerCase().contains(query) ||
        r.tags
            .where((tag) => tag != favoriteTag && tag != passkeyTag)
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

/// The generated [rust.Record] has no `copyWith`; this rebuilds one with a
/// different folder — the only field a move changes.
rust.Record withFolder(rust.Record record, String? folderUuid) => rust.Record(
  uuid: record.uuid,
  title: record.title,
  username: record.username,
  password: record.password,
  url: record.url,
  totpSecret: record.totpSecret,
  uris: record.uris,
  notes: record.notes,
  tags: record.tags,
  favorite: record.favorite,
  archived: record.archived,
  createdAt: record.createdAt,
  updatedAt: record.updatedAt,
  recordType: record.recordType,
  login: record.login,
  secureNote: record.secureNote,
  card: record.card,
  identity: record.identity,
  sshKey: record.sshKey,
  wifi: record.wifi,
  database: record.database,
  apiCredential: record.apiCredential,
  environment: record.environment,
  passkey: record.passkey,
  customFields: record.customFields,
  securityQuestions: record.securityQuestions,
  passwordHistory: record.passwordHistory,
  linkedRecords: record.linkedRecords,
  folderUuid: folderUuid,
  attachments: record.attachments,
  trashedAt: record.trashedAt,
);

/// The same record with a different URI list, every other field carried over.
rust.Record withUris(rust.Record record, List<rust.RecordUri> uris) =>
    rust.Record(
      uuid: record.uuid,
      title: record.title,
      username: record.username,
      password: record.password,
      url: record.url,
      totpSecret: record.totpSecret,
      uris: uris,
      notes: record.notes,
      tags: record.tags,
      favorite: record.favorite,
      archived: record.archived,
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      recordType: record.recordType,
      login: record.login,
      secureNote: record.secureNote,
      card: record.card,
      identity: record.identity,
      sshKey: record.sshKey,
      wifi: record.wifi,
      database: record.database,
      apiCredential: record.apiCredential,
      environment: record.environment,
      passkey: record.passkey,
      customFields: record.customFields,
      securityQuestions: record.securityQuestions,
      passwordHistory: record.passwordHistory,
      linkedRecords: record.linkedRecords,
      folderUuid: record.folderUuid,
      attachments: record.attachments,
      trashedAt: record.trashedAt,
    );

/// The same record with its passkey credential detached — the explicit "remove
/// passkey" action's write. Every other field is carried over verbatim:
/// detaching drops the credential and nothing else.
rust.Record withoutPasskey(rust.Record record) => rust.Record(
  uuid: record.uuid,
  title: record.title,
  username: record.username,
  password: record.password,
  url: record.url,
  totpSecret: record.totpSecret,
  uris: record.uris,
  notes: record.notes,
  tags: record.tags.where((t) => t != passkeyTag).toList(),
  favorite: record.favorite,
  archived: record.archived,
  createdAt: record.createdAt,
  updatedAt: record.updatedAt,
  recordType: record.recordType,
  login: record.login,
  secureNote: record.secureNote,
  card: record.card,
  identity: record.identity,
  sshKey: record.sshKey,
  wifi: record.wifi,
  database: record.database,
  apiCredential: record.apiCredential,
  environment: record.environment,
  passkey: null,
  customFields: record.customFields,
  securityQuestions: record.securityQuestions,
  passwordHistory: record.passwordHistory,
  linkedRecords: record.linkedRecords,
  folderUuid: record.folderUuid,
  attachments: record.attachments,
  trashedAt: record.trashedAt,
);

/// The same record with a different tag list — used only for the *optimistic*
/// copy a star paints before the vault confirms.
///
/// The durable write goes through `VaultService.updateRecordTags`, which
/// rewrites tags and nothing else inside Rust, so this helper can never be the
/// thing that loses data: at worst it makes the screen show a stale record for
/// one round-trip, and the caller re-reads the record to correct it. It still
/// carries every field because a helper that quietly dropped one would teach
/// the next caller that omitting fields is safe.
rust.Record withTags(rust.Record record, List<String> tags) => rust.Record(
  uuid: record.uuid,
  title: record.title,
  username: record.username,
  password: record.password,
  url: record.url,
  totpSecret: record.totpSecret,
  uris: record.uris,
  notes: record.notes,
  tags: tags,
  favorite: tags.contains(favoriteTag),
  archived: record.archived,
  createdAt: record.createdAt,
  updatedAt: record.updatedAt,
  recordType: record.recordType,
  login: record.login,
  secureNote: record.secureNote,
  card: record.card,
  identity: record.identity,
  sshKey: record.sshKey,
  wifi: record.wifi,
  database: record.database,
  apiCredential: record.apiCredential,
  environment: record.environment,
  passkey: record.passkey,
  customFields: record.customFields,
  securityQuestions: record.securityQuestions,
  passwordHistory: record.passwordHistory,
  linkedRecords: record.linkedRecords,
  folderUuid: record.folderUuid,
  attachments: record.attachments,
  trashedAt: record.trashedAt,
);

/// Where new records and restored/migrated ones land by default: the starred
/// folder if there is one, otherwise the oldest folder (the one the vault
/// was created with). `null` only when the vault has no folders at all.
String? defaultFolderUuid(List<rust.Folder> folders) {
  if (folders.isEmpty) return null;
  for (final folder in folders) {
    if (folder.favorite) return folder.uuid;
  }
  final sorted = folders.toList()
    ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  return sorted.first.uuid;
}

/// User-friendly presentation of a stored record URI (website domain or
/// human-readable Android/iOS app name).
class UriDisplayInfo {
  final String label;
  final String display;
  final bool isAndroidApp;
  final bool isIosApp;
  final bool isInsecureHttp;

  const UriDisplayInfo({
    required this.label,
    required this.display,
    this.isAndroidApp = false,
    this.isIosApp = false,
    this.isInsecureHttp = false,
  });

  bool get isApp => isAndroidApp || isIosApp;
}

const _knownAppNames = <String, String>{
  'com.google.android.gm': 'Gmail',
  'com.google.android.youtube': 'YouTube',
  'com.google.android.apps.docs': 'Google Docs',
  'com.google.android.apps.maps': 'Google Maps',
  'com.google.android.apps.photos': 'Google Photos',
  'com.google.android.keep': 'Google Keep',
  'com.twitter.android': 'X (Twitter)',
  'com.atebits.Tweetie2': 'X (Twitter)',
  'com.facebook.katana': 'Facebook',
  'com.facebook.orca': 'Messenger',
  'com.instagram.android': 'Instagram',
  'com.burbn.instagram': 'Instagram',
  'com.zhiliaoapp.musically': 'TikTok',
  'com.netflix.mediaclient': 'Netflix',
  'com.spotify.music': 'Spotify',
  'com.whatsapp': 'WhatsApp',
  'net.whatsapp.WhatsApp': 'WhatsApp',
  'com.ubercab': 'Uber',
  'com.amazon.mShop.android.shopping': 'Amazon Shopping',
  'com.microsoft.office.outlook': 'Outlook',
  'com.microsoft.teams': 'Microsoft Teams',
  'com.linkedin.android': 'LinkedIn',
  'com.reddit.frontpage': 'Reddit',
  'com.pinterest': 'Pinterest',
  'com.snapchat.android': 'Snapchat',
  'org.telegram.messenger': 'Telegram',
  'ph.telegra.Telegraph': 'Telegram',
  'com.Slack': 'Slack',
  'com.tinyspeck.chatlyio': 'Slack',
};

String _friendlyAppNameFromBundle(String rawId) {
  final id = rawId.trim();
  if (id.isEmpty) return 'App';
  final known = _knownAppNames[id] ?? _knownAppNames[id.toLowerCase()];
  if (known != null) return known;

  const dropPrefixes = {
    'com',
    'org',
    'net',
    'io',
    'app',
    'de',
    'uk',
    'me',
    'co',
    'in',
    'fr',
    'dev',
  };
  const dropSuffixes = {
    'android',
    'ios',
    'app',
    'mobile',
    'client',
    'mediaclient',
    'lite',
  };

  var parts = id
      .split('.')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  while (parts.length > 1 && dropPrefixes.contains(parts.first.toLowerCase())) {
    parts.removeAt(0);
  }
  while (parts.length > 1 && dropSuffixes.contains(parts.last.toLowerCase())) {
    parts.removeLast();
  }
  final filteredParts = parts
      .where((p) => p.toLowerCase() != 'android' && p.toLowerCase() != 'ios')
      .toList();
  if (filteredParts.isNotEmpty) {
    parts = filteredParts;
  }

  final words = parts
      .expand((p) => p.split(RegExp(r'[_-]+')))
      .where((w) => w.isNotEmpty)
      .map((w) => w[0].toUpperCase() + (w.length > 1 ? w.substring(1) : ''))
      .toList();
  return words.isEmpty ? id : words.join(' ');
}

UriDisplayInfo formatUriDisplay(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const UriDisplayInfo(label: 'Website', display: '');
  }
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('androidapp://') || lower.startsWith('android://')) {
    final authority = trimmed
        .substring(trimmed.indexOf('://') + 3)
        .split('/')
        .first;
    // `android://<cert digest>@<package>` ties the entry to the app's signing
    // key: show the app, not the digest.
    final at = authority.lastIndexOf('@');
    final pkg = at >= 0 ? authority.substring(at + 1) : authority;
    return UriDisplayInfo(
      label: at >= 0 ? 'Verified app' : 'App',
      display: _friendlyAppNameFromBundle(pkg),
      isAndroidApp: true,
    );
  }
  if (lower.startsWith('iosapp://') ||
      lower.startsWith('ios://') ||
      lower.startsWith('appleapp://')) {
    final bundle = trimmed
        .substring(trimmed.indexOf('://') + 3)
        .split('/')
        .first;
    return UriDisplayInfo(
      label: 'App',
      display: _friendlyAppNameFromBundle(bundle),
      isIosApp: true,
    );
  }

  final isInsecureHttp = lower.startsWith('http://');
  final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
  final uri = Uri.tryParse(withScheme);
  if (uri != null && uri.host.isNotEmpty) {
    var host = uri.host;
    if (host.startsWith('www.')) host = host.substring(4);
    return UriDisplayInfo(
      label: 'Website',
      display: host,
      isInsecureHttp: isInsecureHttp,
    );
  }
  return UriDisplayInfo(
    label: 'Website',
    display: trimmed,
    isInsecureHttp: isInsecureHttp,
  );
}

/// Formats a record's stored title for display: if the title is a raw URL or
/// mobile app URI (e.g. `https://www.example.com/` or `android://...`),
/// returns its clean domain or friendly app name.
String formatRecordTitle(String rawTitle, {String fallback = ''}) {
  final trimmed = rawTitle.trim();
  if (trimmed.isEmpty) return fallback;
  final lower = trimmed.toLowerCase();
  final looksLikeUri =
      lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('android://') ||
      lower.startsWith('androidapp://') ||
      lower.startsWith('ios://') ||
      lower.startsWith('iosapp://') ||
      lower.startsWith('appleapp://') ||
      lower.startsWith('www.');
  if (looksLikeUri) {
    final formatted = formatUriDisplay(trimmed).display;
    if (formatted.isNotEmpty) return formatted;
  }
  return trimmed;
}

/// Returns true if any of the record's primary URI, URL, or URI-shaped title
/// uses plain `http://`.
bool isInsecureRecordUri({String? primaryUri, String? url, String? title}) {
  for (final candidate in [primaryUri, url, title]) {
    if (candidate != null &&
        candidate.trim().toLowerCase().startsWith('http://')) {
      return true;
    }
  }
  return false;
}
