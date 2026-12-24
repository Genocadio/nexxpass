import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/constants/settings_store.dart';
import 'vault_service.dart';

/// Which items the person actually uses, on this device only.
///
/// Suggestions put the usual item first: the login last used on this site,
/// then the ones used often and lately. Uses are kept by the Rust core in a
/// table sealed under the vault key, apart from the records, so noting a use
/// never changes an item, its edit time, or what sync sends. Nothing here is
/// synced or exported.
///
/// A use is a deliberate act: filling from the browser, copying a password,
/// username or code, opening the site, signing in with a passkey. Looking at
/// an item is not a use.
///
/// Reads come from a snapshot kept in memory while the vault is open (loaded
/// once, updated on each use), so ordering a suggestion list costs no trip to
/// the core. Each use is written through at once: a crash loses nothing.
/// The snapshot is dropped when the vault locks.
class UsageService {
  UsageService._();

  static UsageService _instance = UsageService._();
  static UsageService get instance => _instance;

  @visibleForTesting
  static set instance(UsageService service) => _instance = service;

  @visibleForTesting
  factory UsageService.forTest() => UsageService._();

  /// Score halves every 30 days (matches `vault/usage.rs`).
  static const Duration halfLife = Duration(days: 30);

  /// Uses of one item this close together count once (matches the core).
  static const Duration sameUseWindow = Duration(seconds: 60);

  Map<String, UsageStat>? _snapshot;
  Future<Map<String, UsageStat>>? _loading;
  Future<void> _writes = Future<void>.value();
  int _generation = 0;

  /// Bumped whenever the uses change, so a list of recent items can redraw.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  void _changed() => changes.value++;

  /// The clock (tests set it).
  DateTime Function() clock = DateTime.now;

  bool get enabled => SettingsStore.trackUsage;

  /// Forget the in-memory snapshot (the vault locked). Stored uses stay.
  void reset() {
    _generation++;
    _snapshot = null;
    _loading = null;
    _changed();
  }

  /// Notes one use of [uuid], from [host] when it came from a site. Safe to
  /// call without awaiting: failures are swallowed, since usage only orders
  /// suggestions and must never break a fill or a copy.
  Future<void> recordUse(String uuid, {String? host}) async {
    if (!enabled || uuid.isEmpty) return;
    final vault = VaultService.instance;
    // Async: another isolate (Android's autofill engine) may hold the
    // unlocked session while this isolate's cached flag still says locked.
    if (!await vault.isUnlockedAsync()) return;
    final cleanHost = _cleanHost(host);
    _bump(uuid, cleanHost);
    _changed();
    final gen = _generation;
    // Serialized so two quick uses can't race on the sealed book.
    _writes = _writes.then((_) async {
      if (gen != _generation) return;
      try {
        await vault.recordUsage(uuid, host: cleanHost);
      } catch (e) {
        debugPrint('UsageService: could not note a use ($e)');
      }
    });
    return _writes;
  }

  /// Every used item, keyed by uuid. Empty when tracking is off or locked.
  Future<Map<String, UsageStat>> stats() async {
    if (!enabled) return const {};
    final cached = _snapshot;
    if (cached != null) return cached;
    final vault = VaultService.instance;
    if (!await vault.isUnlockedAsync()) return const {};
    final gen = _generation;
    final loading = _loading ??= () async {
      try {
        final list = await vault.listUsage();
        final at = clock();
        return {
          for (final u in list)
            u.uuid: UsageStat(
              lastUsedAt: DateTime.fromMillisecondsSinceEpoch(
                u.lastUsedAt * 1000,
              ),
              lastHost: u.lastHost,
              useCount: u.useCount,
              score: u.score,
              scoreAt: at,
            ),
        };
      } catch (e) {
        debugPrint('UsageService: could not read usage ($e)');
        return <String, UsageStat>{};
      }
    }();
    final loaded = await loading;
    if (gen != _generation) return const {};
    _loading = null;
    return _snapshot ??= loaded;
  }

  /// Items used most often and lately, best first.
  Future<List<String>> mostUsed({int limit = 10}) async {
    final all = await stats();
    final at = clock();
    final ranked = all.entries.toList()
      ..sort((a, b) => b.value.scoreOn(at).compareTo(a.value.scoreOn(at)));
    return ranked.take(limit).map((e) => e.key).toList();
  }

  /// Items by last use, newest first.
  Future<List<String>> recentlyUsed({int limit = 10}) async {
    final all = await stats();
    final ranked = all.entries.toList()
      ..sort((a, b) => b.value.lastUsedAt.compareTo(a.value.lastUsedAt));
    return ranked.take(limit).map((e) => e.key).toList();
  }

  /// Drops usage of items that no longer exist.
  Future<void> prune(Iterable<String> liveUuids) async {
    final vault = VaultService.instance;
    if (!vault.isUnlocked()) return;
    final live = liveUuids.toSet();
    _snapshot?.removeWhere((id, _) => !live.contains(id));
    _changed();
    try {
      await vault.pruneUsage(live.toList());
    } catch (e) {
      debugPrint('UsageService: could not prune usage ($e)');
    }
  }

  /// "Clear usage history".
  Future<void> clear() async {
    _generation++;
    _snapshot = <String, UsageStat>{};
    _loading = null;
    _changed();
    await _writes;
    await VaultService.instance.clearUsage();
  }

  void _bump(String uuid, String? host) {
    final snap = _snapshot;
    if (snap == null) return; // loaded fresh (with this use) on next read
    final at = clock();
    final prev = snap[uuid];
    if (prev == null) {
      snap[uuid] = UsageStat(
        lastUsedAt: at,
        lastHost: host ?? '',
        useCount: 1,
        score: 1,
        scoreAt: at,
      );
      return;
    }
    final repeat =
        at.difference(prev.countedAt) < sameUseWindow &&
        !at.isBefore(prev.countedAt);
    snap[uuid] = UsageStat(
      lastUsedAt: at.isAfter(prev.lastUsedAt) ? at : prev.lastUsedAt,
      lastHost: (host == null || host.isEmpty) ? prev.lastHost : host,
      useCount: repeat ? prev.useCount : prev.useCount + 1,
      score: repeat ? prev.scoreOn(at) : prev.scoreOn(at) + 1,
      scoreAt: at,
      countedAt: repeat ? prev.countedAt : at,
    );
  }

  static String? _cleanHost(String? host) {
    final h = host?.trim().toLowerCase();
    if (h == null || h.isEmpty) return null;
    final uri = Uri.tryParse(h.contains('://') ? h : 'https://$h');
    final out = uri?.host ?? '';
    return out.isEmpty ? null : out;
  }
}

/// One item's usage on this device.
@immutable
class UsageStat {
  const UsageStat({
    required this.lastUsedAt,
    required this.lastHost,
    required this.useCount,
    required this.score,
    required this.scoreAt,
    DateTime? countedAt,
  }) : _countedAt = countedAt;

  final DateTime lastUsedAt;

  /// Site of the last use, empty when not from a site.
  final String lastHost;
  final int useCount;
  final double score;

  /// When [score] was measured.
  final DateTime scoreAt;
  final DateTime? _countedAt;

  /// When the last counted use happened (for the once-a-minute rule).
  DateTime get countedAt => _countedAt ?? lastUsedAt;

  /// The score faded to [at]: halves every [UsageService.halfLife].
  double scoreOn(DateTime at) {
    final elapsed = at.difference(scoreAt);
    if (elapsed <= Duration.zero || score <= 0) return score < 0 ? 0 : score;
    final halves = elapsed.inSeconds / UsageService.halfLife.inSeconds;
    return score * math.pow(0.5, halves);
  }
}
