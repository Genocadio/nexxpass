import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Persistent local cache of item sync versions.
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
    _versions[itemId] = version;
    await _persist();
  }

  Future<void> setVersions(Map<String, int> versions) async {
    await _ensureLoaded();
    _versions.addAll(versions);
    await _persist();
  }

  Future<void> removeVersion(String itemId) async {
    await _ensureLoaded();
    _versions.remove(itemId);
    await _persist();
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, jsonEncode(_versions));
    } catch (_) {}
  }
}
