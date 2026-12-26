import 'dart:convert';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/rust_api.dart' as rust;
import '../../core/rust/frb_generated.dart';

/// Persistent local cache of item sync versions stored in the vault SQLite database.
///
/// Ensures optimistic concurrency control (base_version) matches the server's
/// expectation when editing or deleting existing records.
class SyncVersionStore {
  static final SyncVersionStore instance = SyncVersionStore._();
  SyncVersionStore._();

  static const String _storageKey = 'nexxpass_sync_item_versions';
  final Map<String, int> _versions = {};
  final Map<String, String> _attachmentManifestFingerprints = {};
  bool _loaded = false;
  bool _loadedFromRust = false;

  /// Initializes and preloads the version map into memory.
  Future<void> init() async {
    await _ensureLoaded();
  }

  Future<void> _ensureLoaded() async {
    if (_loaded && (!RustLib.instance.initialized || _loadedFromRust)) return;
    if (RustLib.instance.initialized) {
      try {
        final entries = await rust.syncVersionGetAll();
        for (final e in entries) {
          final v = e.version.toInt();
          final existing = _versions[e.itemId] ?? 0;
          if (v > existing) {
            _versions[e.itemId] = v;
          }
        }
        _loaded = true;
        _loadedFromRust = true;

        // Migrate legacy SharedPreferences versions to SQLite
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_storageKey);
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw) as Map<String, dynamic>;
          final rawVersions = decoded['versions'];
          final versions = rawVersions is Map<String, dynamic>
              ? rawVersions
              : decoded;
          final rawManifests = decoded['attachment_manifests'];
          if (rawManifests is Map<String, dynamic>) {
            for (final entry in rawManifests.entries) {
              if (entry.value is String) {
                _attachmentManifestFingerprints[entry.key] =
                    entry.value as String;
              }
            }
          }
          final toMigrate = <String, int>{};
          for (final entry in versions.entries) {
            if (entry.value is num) {
              final v = (entry.value as num).toInt();
              if (!_versions.containsKey(entry.key)) {
                toMigrate[entry.key] = v;
                _versions[entry.key] = v;
              }
            }
          }
          if (toMigrate.isNotEmpty) {
            await rust.syncVersionSetBatch(
              items: toMigrate.keys.toList(),
              versions: Int64List.fromList(toMigrate.values.toList()),
            );
          }
          await prefs.remove(_storageKey);
        }
        if (_attachmentManifestFingerprints.isNotEmpty) {
          await _persist();
        }
        return;
      } catch (_) {
        // Fallback for environments where the Rust bridge is uninitialized (e.g. unit tests)
      }
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        final rawVersions = decoded['versions'];
        final versions = rawVersions is Map<String, dynamic>
            ? rawVersions
            : decoded;
        final rawManifests = decoded['attachment_manifests'];
        if (rawManifests is Map<String, dynamic>) {
          for (final entry in rawManifests.entries) {
            if (entry.value is String) {
              _attachmentManifestFingerprints[entry.key] =
                  entry.value as String;
            }
          }
        }
        for (final entry in versions.entries) {
          if (entry.value is num) {
            _versions[entry.key] = (entry.value as num).toInt();
          }
        }
      }
    } catch (_) {}
    _loaded = true;
  }

  Future<List<Map<String, dynamic>>?> getAttachmentManifest(
    String itemId,
  ) async {
    await _ensureLoaded();
    final fingerprint = _attachmentManifestFingerprints[itemId];
    if (fingerprint == null) return null;
    try {
      final decoded = jsonDecode(fingerprint);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> setAttachmentManifest(
    String itemId,
    List<Map<String, dynamic>> manifest,
  ) async {
    await _ensureLoaded();
    _attachmentManifestFingerprints[itemId] = jsonEncode(
      manifest
          .map(
            (item) => {
              'attachment_id': item['attachment_id'],
              'size': item['size'],
            },
          )
          .toList(),
    );
    await _persist();
  }

  int getVersion(String itemId) {
    return _versions[itemId] ?? 0;
  }

  /// Re-reads one item's version from the vault after Rust moved it on (a
  /// deletion it recorded: `api/sync_local.rs`).
  Future<void> refreshFromVault(String itemId) async {
    if (!RustLib.instance.initialized) return;
    _versions[itemId] = (await rust.syncVersionGet(itemId: itemId)).toInt();
  }

  /// Synchronizes the in-memory version map after Rust commits a pull page
  /// directly to SQLite `sync_version_store`. Without this, subsequent edits,
  /// deletes, or reconciliations in the same session read stale versions and
  /// send wrong `base_version` values to the server.
  void applyInMemoryVersions(Map<String, int> versions) {
    for (final entry in versions.entries) {
      final existing = _versions[entry.key] ?? 0;
      if (entry.value > existing) {
        _versions[entry.key] = entry.value;
      }
    }
  }

  /// Reloads the in-memory version map from SQLite.
  Future<void> reload() async {
    _loaded = false;
    _loadedFromRust = false;
    _versions.clear();
    await _ensureLoaded();
  }

  Future<void> setVersion(String itemId, int version) async {
    await _ensureLoaded();
    final existing = _versions[itemId] ?? 0;
    if (version <= existing) return;
    _versions[itemId] = version;
    if (RustLib.instance.initialized) {
      try {
        await rust.syncVersionSet(itemId: itemId, version: version);
      } catch (_) {
        await _persist();
      }
    } else {
      await _persist();
    }
  }

  Future<void> setVersions(Map<String, int> versions) async {
    await _ensureLoaded();
    final monotonic = <String, int>{};
    for (final entry in versions.entries) {
      final existing = _versions[entry.key] ?? 0;
      if (entry.value > existing) {
        monotonic[entry.key] = entry.value;
      }
    }
    if (monotonic.isEmpty) return;
    _versions.addAll(monotonic);
    if (RustLib.instance.initialized) {
      try {
        await rust.syncVersionSetBatch(
          items: monotonic.keys.toList(),
          versions: Int64List.fromList(monotonic.values.toList()),
        );
      } catch (_) {
        await _persist();
      }
    } else {
      await _persist();
    }
  }

  Future<void> removeVersion(String itemId) async {
    await _ensureLoaded();
    _versions.remove(itemId);
    if (RustLib.instance.initialized) {
      try {
        await rust.syncVersionRemove(itemId: itemId);
      } catch (_) {
        await _persist();
      }
    } else {
      await _persist();
    }
  }

  Future<void> clear() async {
    final existingKeys = _versions.keys.toList();
    _versions.clear();
    _attachmentManifestFingerprints.clear();
    _loaded = false;
    _loadedFromRust = false;
    if (RustLib.instance.initialized) {
      for (final itemId in existingKeys) {
        try {
          await rust.syncVersionRemove(itemId: itemId);
        } catch (_) {}
      }
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_storageKey);
    } catch (_) {}
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (RustLib.instance.initialized) {
        // Versions live durably in SQLite; never re-write the entire version
        // map into SharedPreferences when only attachment manifests need prefs.
        if (_attachmentManifestFingerprints.isEmpty) {
          await prefs.remove(_storageKey);
        } else {
          await prefs.setString(
            _storageKey,
            jsonEncode({
              'attachment_manifests': _attachmentManifestFingerprints,
            }),
          );
        }
        return;
      }
      await prefs.setString(
        _storageKey,
        jsonEncode({
          'versions': _versions,
          'attachment_manifests': _attachmentManifestFingerprints,
        }),
      );
    } catch (_) {}
  }
}
