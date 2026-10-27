import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'sync_client.dart';

/// Local persistent outbox for offline-first mutation queuing.
///
/// Any record creation, modification, or deletion made while offline is
/// safely persisted to this outbox and synchronized as soon as network
/// connectivity is available.
class SyncOutbox {
  static final SyncOutbox instance = SyncOutbox._();
  SyncOutbox._();

  static const String _storageKey = 'nexxpass_sync_outbox_queue';
  static const Uuid _uuid = Uuid();

  List<SyncMutation> _inMemoryQueue = [];
  bool _loaded = false;

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw) as List<dynamic>;
        _inMemoryQueue = list
            .map((item) => SyncMutation.fromJson(item as Map<String, dynamic>))
            .toList();
      }
    } catch (_) {
      _inMemoryQueue = [];
    }
    _loaded = true;
  }

  /// Initializes and preloads the in-memory mutation queue.
  Future<void> init() async {
    await _ensureLoaded();
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonEncode(_inMemoryQueue.map((m) => m.toJson()).toList());
      await prefs.setString(_storageKey, raw);
    } catch (_) {}
  }

  /// Enqueue a mutation to be pushed to the sync server.
  Future<SyncMutation> enqueue({
    required String op, // 'put' or 'delete'
    required String itemId,
    required int baseVersion,
    int? keyVersion,
    String? blob,
  }) async {
    await _ensureLoaded();

    // Check if there's already an uncommitted mutation for this same item.
    // If so, update it in place to coalesce rapid edits.
    final existingIdx = _inMemoryQueue.indexWhere((m) => m.itemId == itemId);
    final opId = _uuid.v4();

    final mutation = SyncMutation(
      op: op,
      operationId: opId,
      itemId: itemId,
      baseVersion: baseVersion,
      keyVersion: keyVersion ?? 1,
      blob: blob,
    );

    if (existingIdx != -1) {
      _inMemoryQueue[existingIdx] = mutation;
    } else {
      _inMemoryQueue.add(mutation);
    }

    await _save();
    return mutation;
  }

  /// Enqueue multiple mutations at once and persist to disk in a single write.
  Future<void> enqueueBatch(List<SyncMutation> mutations) async {
    if (mutations.isEmpty) return;
    await _ensureLoaded();

    final itemMap = <String, int>{};
    for (var i = 0; i < _inMemoryQueue.length; i++) {
      itemMap[_inMemoryQueue[i].itemId] = i;
    }

    for (final mutation in mutations) {
      final existingIdx = itemMap[mutation.itemId];
      if (existingIdx != null) {
        _inMemoryQueue[existingIdx] = mutation;
      } else {
        itemMap[mutation.itemId] = _inMemoryQueue.length;
        _inMemoryQueue.add(mutation);
      }
    }

    await _save();
  }

  /// Retrieve all pending mutations.
  Future<List<SyncMutation>> getPending() async {
    await _ensureLoaded();
    return List.unmodifiable(_inMemoryQueue);
  }

  /// Remove successfully committed operations by their operationId.
  Future<void> acknowledge(List<String> operationIds) async {
    await _ensureLoaded();
    final idsSet = operationIds.toSet();
    _inMemoryQueue.removeWhere((m) => idsSet.contains(m.operationId));
    await _save();
  }

  /// Clear the entire outbox queue (e.g. upon account reset).
  Future<void> clear() async {
    _inMemoryQueue.clear();
    await _save();
  }

  int get pendingCount => _inMemoryQueue.length;
}
