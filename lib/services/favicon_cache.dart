import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Silent, disk-backed website-icon cache.
///
/// Design goals:
///  - **Download once, load forever.** An icon lands in
///    `<support>/favicons/<fnv1a(domain)>.png` and is served from disk
///    afterwards: after the file exists, the first frame uses `Image.file`
///    with no network round-trip — an icon never needs a refresh to appear.
///  - **Background, no announcement.** Fetches are fire-and-forget,
///    single-flight work items. Completion bumps [revision] so listening
///    widgets repaint by themselves; there is no spinner, snackbar or user
///    action anywhere on this path.
///  - **Failures stay quiet.** A domain that fails keeps showing its
///    monogram and is not retried until the next [warm] (a list load or a
///    pull-to-refresh), so an offline device is not hammered.
///
/// Files are named by a 64-bit FNV-1a hash of the domain rather than the
/// domain itself, so a directory listing does not spell out which sites the
/// vault holds. (The icon bitmap is a public brand asset; the *name* is the
/// part that would otherwise leak.)
class FaviconCache {
  FaviconCache._();
  static final FaviconCache instance = FaviconCache._();

  /// Bumped whenever something a listener may be waiting for changes: a
  /// download landed, or an already-on-disk icon was discovered.
  final ValueNotifier<int> revision = ValueNotifier(0);

  /// Domain → file path, a memo of disk state.
  final Map<String, String> _paths = {};

  /// Domains that failed this session; cleared by [warm].
  final Set<String> _failed = {};

  /// Domains queued or currently downloading (single-flight).
  final Set<String> _known = {};
  final List<String> _pending = [];
  int _active = 0;

  /// Cached application support directory path so `_fileFor` does not invoke
  /// the `path_provider` platform channel for every domain.
  Future<String>? _cachedSupportDirPath;

  /// Shared keep-alive HTTP client for favicon fetches, avoiding a fresh TLS
  /// handshake per domain.
  HttpClient? _httpClient;

  /// Coalesces rapid revision notifications when many icons resolve together on
  /// unlock so listening widgets do not rebuild N times in a row.
  Timer? _notifyTimer;
  bool _notifyPending = false;

  /// Upper bound on simultaneous sockets so a 500-record vault opening does
  /// not open 500 connections.
  static const int _maxConcurrent = 4;

  /// Where the icons live; null → `getApplicationSupportDirectory()`.
  @visibleForTesting
  String? baseDirOverride;

  /// Replaces the network fetch (returns the icon bytes, or null on
  /// failure). Null → the real HTTPS download.
  @visibleForTesting
  Future<List<int>?> Function(String domain)? fetcher;

  /// Forget everything between tests.
  @visibleForTesting
  void reset() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _notifyPending = false;
    _paths.clear();
    _failed.clear();
    _known.clear();
    _pending.clear();
    _active = 0;
    _cachedSupportDirPath = null;
    _httpClient?.close(force: true);
    _httpClient = null;
    baseDirOverride = null;
    fetcher = null;
  }

  /// A path already known to be on disk, or null. Synchronous on purpose:
  /// this is called from `build()`, which must not await.
  String? cachedPath(String domain) => _paths[domain];

  /// Queue a silent resolve (disk probe, then download if needed).
  ///
  /// Idempotent, never throws, and safe to call from `build()`: the body only
  /// touches synchronous guards before handing the work to the pump.
  void request(String domain) {
    if (domain.isEmpty ||
        _paths.containsKey(domain) ||
        _failed.contains(domain) ||
        _known.contains(domain)) {
      return;
    }
    _known.add(domain);
    _pending.add(domain);
    _pump();
  }

  /// Pre-fetch every domain of a record list in the background, and retry
  /// anything that failed earlier in the session — reaching this again means
  /// the list was (re)loaded, i.e. an unlock or a pull-to-refresh.
  void warm(Iterable<String> domains) {
    _failed.clear();
    for (final domain in domains) {
      request(domain);
    }
  }

  /// Completes once every queued item has settled (or a safety timeout
  /// passes). Tests call this inside `tester.runAsync` to let real disk I/O
  /// finish before asserting.
  Future<void> idle() async {
    for (var i = 0; i < 500 && (_active > 0 || _pending.isNotEmpty); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    _flushRevisionNow();
  }

  void _pump() {
    while (_active < _maxConcurrent && _pending.isNotEmpty) {
      final domain = _pending.removeAt(0);
      _active++;
      _resolve(domain).whenComplete(() {
        _active--;
        _pump();
      });
    }
  }

  Future<void> _resolve(String domain) async {
    try {
      final path = await _fileFor(domain);
      final file = File(path);
      if (await file.exists()) {
        _remember(domain, path);
        return;
      }
      final bytes = await (fetcher ?? _fetchFromWeb)(domain);
      if (bytes == null || bytes.isEmpty) {
        _failed.add(domain);
        return;
      }
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
      _remember(domain, path);
    } catch (_) {
      // Offline, blocked, unmocked platform channel…: the monogram stands in
      // and nothing is surfaced to the user.
      _failed.add(domain);
    } finally {
      _known.remove(domain);
    }
  }

  void _remember(String domain, String path) {
    final isNew = _paths[domain] != path;
    _paths[domain] = path;
    if (isNew) {
      _scheduleRevisionNotify();
    }
  }

  void _scheduleRevisionNotify() {
    _notifyPending = true;
    // If nothing else is in flight, flush right away; otherwise coalesce bursts
    // into a single UI repaint every 120 ms.
    if (_active <= 1 && _pending.isEmpty) {
      _flushRevisionNow();
      return;
    }
    _notifyTimer ??= Timer(const Duration(milliseconds: 120), () {
      _flushRevisionNow();
    });
  }

  void _flushRevisionNow() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    if (!_notifyPending) return;
    _notifyPending = false;
    revision.value++;
  }

  Future<String> _fileFor(String domain) async {
    final base = baseDirOverride ?? await _supportDirPath();
    return fileFor(base, domain);
  }

  /// The file [domain]'s icon lives at under [baseDir]. Test-visible so a
  /// test can pre-seed the disk without performing a download.
  @visibleForTesting
  static String fileFor(String baseDir, String domain) =>
      '$baseDir/favicons/${_hashDomain(domain)}.png';

  Future<String> _supportDirPath() {
    return _cachedSupportDirPath ??= getApplicationSupportDirectory()
        .then((dir) => dir.path)
        .catchError((Object error, StackTrace stack) {
          _cachedSupportDirPath = null;
          Error.throwWithStackTrace(error, stack);
        });
  }

  HttpClient _client() {
    return _httpClient ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = _maxConcurrent;
  }

  /// The real download: Google's s2 favicon endpoint at the same 128px the
  /// widget has always requested.
  Future<List<int>?> _fetchFromWeb(String domain) async {
    final request = await _client().getUrl(
      Uri.parse('https://www.google.com/s2/favicons?domain=$domain&sz=128'),
    );
    final response = await request.close();
    if (response.statusCode != 200) {
      await response.drain<void>();
      return null;
    }
    return await consolidateHttpClientResponseBytes(response);
  }

  /// Stable 64-bit FNV-1a of the domain, as a 16-char hex file name.
  ///
  /// Deterministic across launches (so the file is found again) without
  /// spelling the domain out on disk. Dart VM ints wrap like this on every
  /// platform NexxPass targets, so the unsigned view is well-defined.
  static String _hashDomain(String domain) {
    var hash = 0xcbf29ce484222325; // FNV-1a 64-bit offset basis
    for (final unit in domain.codeUnits) {
      hash = (hash ^ unit) * 0x100000001b3; // FNV-1a 64-bit prime
    }
    return hash.toUnsigned(64).toRadixString(16).padLeft(16, '0');
  }
}
