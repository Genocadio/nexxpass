import 'dart:convert';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/rust/api/core.dart' as rust;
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
  bool _loaded = false;

  /// Initializes and preloads the version map into memory.
  Future<void> init() async {
    await _ensureLoaded();
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    if (RustLib.instance.initialized) {
      try {
        final entries = await rust.syncVersionGetAll();
        for (final e in entries) {
          _versions[e.itemId] = e.version.toInt();
        }
        _loaded = true;

        // Migrate legacy SharedPreferences versions to SQLite
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_storageKey);
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw) as Map<String, dynamic>;
          final toMigrate = <String, int>{};
          for (final entry in decoded.entries) {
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
        for (final entry in decoded.entries) {
          if (entry.value is num) {
            _versions[entry.key] = (entry.value as num).toInt();
          }
        }
      }
    } catch (_) {}
    _loaded = true;
  }

  int getVersion(String itemId) {
    return _versions[itemId] ?? 0;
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
    _loaded = false;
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
      await prefs.setString(_storageKey, jsonEncode(_versions));
    } catch (_) {}
  }
}
