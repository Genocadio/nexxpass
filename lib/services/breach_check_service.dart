import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/rust/api/core.dart' as rust;
import 'vault_service.dart';

/// A vault login whose password appeared in one or more public data breaches.
class BreachedRecord {
  final String uuid;
  final String title;
  final String username;
  final int breachCount;

  const BreachedRecord({
    required this.uuid,
    required this.title,
    required this.username,
    required this.breachCount,
  });
}

/// Summary of a client-side k-Anonymity breach scan.
class BreachScanResult {
  final List<BreachedRecord> breached;
  final int checkedLogins;
  final int uniquePasswords;
  final int networkPrefixesFetched;
  final int failedPrefixes;
  final DateTime scannedAt;

  const BreachScanResult({
    required this.breached,
    required this.checkedLogins,
    required this.uniquePasswords,
    required this.networkPrefixesFetched,
    required this.failedPrefixes,
    required this.scannedAt,
  });

  bool get hadNetworkErrors => failedPrefixes > 0;
}

typedef BreachRangeFetcher = Future<String> Function(String prefix);

/// Zero-knowledge password breach scanner using the Have I Been Pwned (HIBP)
/// Pwned Passwords Range API (k-Anonymity).
///
/// Security, privacy & resource-efficiency properties:
/// - Passwords are hashed locally with SHA-1 in memory; neither plaintext
///   passwords nor full hashes ever leave the device.
/// - Only the first 5 uppercase hex characters of each SHA-1 hash are sent to
///   `https://api.pwnedpasswords.com/range/<prefix>` with `Add-Padding: true`.
/// - Suffix matching happens strictly on-device.
/// - Incremental persistent hash cache (`hash -> {c: count, t: checkedAtMs}`
///   with 8-hour TTL = 3x daily) ensures:
///   1) App unlock shows known breach warnings immediately (0 network calls
///      when within the 8-hour window).
///   2) Adding/editing 1 password checks only that 1 new hash (~150ms).
///   3) Background periodic checks silently refresh hashes older than 8 hours
///      (3 times daily).
class BreachCheckService {
  BreachCheckService({
    this.rangeFetcher,
    this.maxConcurrency = 5,
    this.backgroundConcurrency = 3,
    this.prefixCacheTtl = const Duration(hours: 8),
    this.hashCacheTtl = const Duration(hours: 8),
    this.persistCache = true,
  });

  static final BreachCheckService instance = BreachCheckService();

  static const String _hibpRangeEndpoint =
      'https://api.pwnedpasswords.com/range/';
  static const Duration _requestTimeout = Duration(seconds: 10);
  static const String _prefsHashCacheKey = 'nexxpass_breach_hash_cache_v1';
  static const String _prefsLastScanKey = 'nexxpass_breach_last_scan_ms_v1';

  final BreachRangeFetcher? rangeFetcher;
  final int maxConcurrency;
  final int backgroundConcurrency;
  final Duration prefixCacheTtl;
  final Duration hashCacheTtl;
  final bool persistCache;

  // prefix (5 hex chars) -> (suffix -> breach count)
  final Map<String, ({DateTime fetchedAt, Map<String, int> suffixes})>
  _prefixCache = {};

  // full SHA-1 hex (local only, never transmitted) -> (count, checkedAtMs)
  final Map<String, ({int count, int checkedAtMs})> _hashCache = {};
  bool _hashCacheLoaded = false;
  DateTime? _lastScanAt;

  DateTime? get lastScanAt => _lastScanAt;

  /// Computes the uppercase SHA-1 hex digest of [password] locally.
  static String sha1Hex(String password) {
    return sha1.convert(utf8.encode(password)).toString().toUpperCase();
  }

  /// Parses an HIBP `/range/<prefix>` response body into `suffix -> count`,
  /// discarding padded zero-count entries (`Add-Padding: true`).
  static Map<String, int> parseRangeResponse(String body) {
    final map = <String, int>{};
    for (final rawLine in body.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final sep = line.indexOf(':');
      if (sep <= 0 || sep >= line.length - 1) continue;
      final suffix = line.substring(0, sep).trim().toUpperCase();
      final count = int.tryParse(line.substring(sep + 1).trim()) ?? 0;
      if (count > 0 && suffix.isNotEmpty) {
        map[suffix] = count;
      }
    }
    return map;
  }

  Future<void> _ensureHashCacheLoaded() async {
    if (_hashCacheLoaded) return;
    _hashCacheLoaded = true;
    if (!persistCache) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastMs = prefs.getInt(_prefsLastScanKey);
      if (lastMs != null && lastMs > 0) {
        _lastScanAt = DateTime.fromMillisecondsSinceEpoch(lastMs);
      }
      final raw = prefs.getString(_prefsHashCacheKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final maxAgeMs = hashCacheTtl.inMilliseconds * 2;
      for (final entry in decoded.entries) {
        final val = entry.value;
        if (val is Map) {
          final count = (val['c'] as num?)?.toInt() ?? 0;
          final checkedAtMs = (val['t'] as num?)?.toInt() ?? 0;
          if (checkedAtMs > 0 && (nowMs - checkedAtMs) < maxAgeMs) {
            _hashCache[entry.key.toString()] = (
              count: count,
              checkedAtMs: checkedAtMs,
            );
          }
        }
      }
    } catch (_) {
      // Best-effort cache restore; never blocks scanning.
    }
  }

  Future<void> _saveHashCache() async {
    if (!persistCache) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = <String, Map<String, int>>{
        for (final e in _hashCache.entries)
          e.key: {'c': e.value.count, 't': e.value.checkedAtMs},
      };
      await prefs.setString(_prefsHashCacheKey, jsonEncode(encoded));
      if (_lastScanAt != null) {
        await prefs.setInt(
          _prefsLastScanKey,
          _lastScanAt!.millisecondsSinceEpoch,
        );
      }
    } catch (_) {
      // Best-effort persistence.
    }
  }

  /// Checks a single [password] against HIBP using k-Anonymity.
  /// Returns the number of times it appeared in known breaches (0 if clean).
  Future<int> checkPassword(
    String password, {
    bool forceRefresh = false,
  }) async {
    if (password.isEmpty) return 0;
    await _ensureHashCacheLoaded();
    final hash = sha1Hex(password);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cached = _hashCache[hash];
    if (!forceRefresh &&
        cached != null &&
        (nowMs - cached.checkedAtMs) < hashCacheTtl.inMilliseconds) {
      return cached.count;
    }

    final prefix = hash.substring(0, 5);
    final suffix = hash.substring(5);
    final suffixes = await _lookupPrefix(prefix, forceRefresh: forceRefresh);
    final count = suffixes[suffix] ?? 0;
    _hashCache[hash] = (count: count, checkedAtMs: nowMs);
    await _saveHashCache();
    return count;
  }

  /// Scans all login [records] in the currently unlocked vault.
  ///
  /// When [forceRefresh] is `false` (default for automatic background checks),
  /// passwords whose hash was already verified within [hashCacheTtl] (7 days)
  /// are resolved straight from the local cache with **0 network requests** —
  /// only newly added, modified, or expired hashes hit the network.
  ///
  /// When [background] is `true`, uses lower concurrency ([backgroundConcurrency])
  /// and yields briefly between local decryptions so the UI stays 60fps.
  Future<BreachScanResult> scanRecords(
    List<rust.RecordListItem> records, {
    Future<rust.Record> Function(String uuid)? recordLoader,
    void Function(int completedPrefixes, int totalPrefixes)? onProgress,
    bool forceRefresh = false,
    bool background = false,
  }) async {
    await _ensureHashCacheLoaded();
    final loader = recordLoader ?? VaultService.instance.getRecord;
    final loginRecords = records.where((r) {
      if (r.archived) return false;
      return r.recordType == 'login' || r.recordType.isEmpty;
    }).toList();

    // Map unique SHA-1 hash -> list of records sharing that password.
    final recordsByHash = <String, List<rust.RecordListItem>>{};
    var checkedLogins = 0;

    for (var i = 0; i < loginRecords.length; i++) {
      final item = loginRecords[i];
      try {
        final full = await loader(item.uuid);
        final pw = full.password;
        if (pw.isEmpty) continue;
        checkedLogins++;
        final hash = sha1Hex(pw);
        recordsByHash
            .putIfAbsent(hash, () => <rust.RecordListItem>[])
            .add(item);
      } catch (_) {
        // Skip records that cannot be decrypted/read individually.
      }
      // Yield periodically during background scans to keep scrolling smooth.
      if (background && (i + 1) % 25 == 0) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    if (recordsByHash.isEmpty) {
      final now = DateTime.now();
      _lastScanAt = now;
      return BreachScanResult(
        breached: const [],
        checkedLogins: checkedLogins,
        uniquePasswords: 0,
        networkPrefixesFetched: 0,
        failedPrefixes: 0,
        scannedAt: now,
      );
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final ttlMs = hashCacheTtl.inMilliseconds;
    final breached = <BreachedRecord>[];
    final staleHashesByPrefix = <String, List<String>>{};

    // Resolve fresh cached hashes immediately (0 network work); queue only
    // new, changed, or TTL-expired hashes for k-Anonymity prefix lookup.
    for (final hash in recordsByHash.keys) {
      final cached = _hashCache[hash];
      final isFresh =
          !forceRefresh &&
          cached != null &&
          (nowMs - cached.checkedAtMs) < ttlMs;
      if (isFresh) {
        if (cached.count > 0) {
          for (final rec in recordsByHash[hash]!) {
            breached.add(
              BreachedRecord(
                uuid: rec.uuid,
                title: rec.title,
                username: rec.username,
                breachCount: cached.count,
              ),
            );
          }
        }
      } else {
        final prefix = hash.substring(0, 5);
        staleHashesByPrefix.putIfAbsent(prefix, () => <String>[]).add(hash);
      }
    }

    final prefixes = staleHashesByPrefix.keys.toList();
    final totalPrefixes = prefixes.length;
    var completedPrefixes = 0;
    var failedPrefixes = 0;
    var networkPrefixesFetched = 0;

    if (totalPrefixes > 0) {
      var cursor = 0;
      final concurrency = background ? backgroundConcurrency : maxConcurrency;
      final workerCount = concurrency.clamp(1, totalPrefixes);
      final workers = List.generate(workerCount, (_) async {
        while (true) {
          final idx = cursor++;
          if (idx >= totalPrefixes) break;
          final prefix = prefixes[idx];
          try {
            final hadPrefixCached =
                !forceRefresh && _hasFreshPrefixCache(prefix);
            final suffixes = await _lookupPrefix(
              prefix,
              forceRefresh: forceRefresh,
            );
            if (!hadPrefixCached) networkPrefixesFetched++;

            for (final hash in staleHashesByPrefix[prefix]!) {
              final suffix = hash.substring(5);
              final count = suffixes[suffix] ?? 0;
              _hashCache[hash] = (count: count, checkedAtMs: nowMs);
              if (count > 0) {
                for (final rec in recordsByHash[hash]!) {
                  breached.add(
                    BreachedRecord(
                      uuid: rec.uuid,
                      title: rec.title,
                      username: rec.username,
                      breachCount: count,
                    ),
                  );
                }
              }
            }
          } catch (_) {
            failedPrefixes++;
            // Fall back to any previously known cached count if offline.
            for (final hash in staleHashesByPrefix[prefix]!) {
              final prev = _hashCache[hash];
              if (prev != null && prev.count > 0) {
                for (final rec in recordsByHash[hash]!) {
                  breached.add(
                    BreachedRecord(
                      uuid: rec.uuid,
                      title: rec.title,
                      username: rec.username,
                      breachCount: prev.count,
                    ),
                  );
                }
              }
            }
          } finally {
            completedPrefixes++;
            onProgress?.call(completedPrefixes, totalPrefixes);
          }
        }
      });

      await Future.wait(workers);
    }

    // Prune hashes for passwords that no longer exist in the vault.
    if (failedPrefixes == 0) {
      _hashCache.removeWhere((h, _) => !recordsByHash.containsKey(h));
    }

    breached.sort((a, b) => b.breachCount.compareTo(a.breachCount));
    final scannedAt = DateTime.now();
    _lastScanAt = scannedAt;
    if (totalPrefixes > 0 || failedPrefixes == 0) {
      await _saveHashCache();
    }

    return BreachScanResult(
      breached: breached,
      checkedLogins: checkedLogins,
      uniquePasswords: recordsByHash.length,
      networkPrefixesFetched: networkPrefixesFetched,
      failedPrefixes: failedPrefixes,
      scannedAt: scannedAt,
    );
  }

  /// Clears in-memory prefix cache (e.g. on vault lock).
  /// Keeps persistent hash cache so next unlock shows warnings instantaneously.
  void clearCache() {
    _prefixCache.clear();
  }

  bool _hasFreshPrefixCache(String prefix) {
    final cached = _prefixCache[prefix];
    return cached != null &&
        DateTime.now().difference(cached.fetchedAt) < prefixCacheTtl;
  }

  Future<Map<String, int>> _lookupPrefix(
    String prefix, {
    bool forceRefresh = false,
  }) async {
    final now = DateTime.now();
    final cached = _prefixCache[prefix];
    if (!forceRefresh &&
        cached != null &&
        now.difference(cached.fetchedAt) < prefixCacheTtl) {
      return cached.suffixes;
    }

    final body = await (rangeFetcher != null
        ? rangeFetcher!(prefix)
        : _fetchHibpRange(prefix));
    final parsed = parseRangeResponse(body);
    _prefixCache[prefix] = (fetchedAt: now, suffixes: parsed);
    return parsed;
  }

  static Future<String> _fetchHibpRange(String prefix) async {
    final client = HttpClient()..connectionTimeout = _requestTimeout;
    try {
      final uri = Uri.parse('$_hibpRangeEndpoint$prefix');
      final request = await client.getUrl(uri).timeout(_requestTimeout);
      request.headers.set('Add-Padding', 'true');
      request.headers.set('User-Agent', 'NexxPass-BreachMonitor');
      final response = await request.close().timeout(_requestTimeout);
      if (response.statusCode != 200) {
        throw HttpException(
          'HIBP range lookup failed with HTTP ${response.statusCode}',
          uri: uri,
        );
      }
      return await response
          .transform(utf8.decoder)
          .join()
          .timeout(_requestTimeout);
    } finally {
      client.close(force: true);
    }
  }
}
