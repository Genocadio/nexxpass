import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../core/rust/api/core.dart' as rust;
import '../../core/rust/frb_generated.dart';
import 'sync_client.dart';
import 'sync_crypto.dart';

/// Local persistent outbox for offline-first mutation queuing.
///
/// Any record creation, modification, or deletion made while offline is
/// safely persisted to this outbox in the vault SQLite database and synchronized
/// as soon as network connectivity is available.
class SyncOutbox {
  static final SyncOutbox instance = SyncOutbox._();
  SyncOutbox._();

  static const String _storageKey = 'nexxpass_sync_outbox_queue';
  static const Uuid _uuid = Uuid();

  List<SyncMutation> _inMemoryQueue = [];
  bool _loaded = false;

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    await _reloadFromDurableStore();
    _loaded = true;
  }

  Future<void> _reloadFromDurableStore() async {
    if (RustLib.instance.initialized) {
      try {
        final rows = await rust.syncOutboxGetPending();
        _inMemoryQueue = rows
            .map(
              (r) => SyncMutation(
                op: r.op,
                operationId: r.operationId,
                itemId: r.itemId,
                baseVersion: r.baseVersion.toInt(),
                keyVersion: r.keyVersion.toInt(),
                blob: r.blob,
              ),
            )
            .toList();

        // Migrate any legacy queue from SharedPreferences into SQLite
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_storageKey);
        if (raw != null && raw.isNotEmpty) {
          final list = jsonDecode(raw) as List<dynamic>;
          for (final item in list) {
            final m = SyncMutation.fromJson(item as Map<String, dynamic>);
            if (!_inMemoryQueue.any((x) => x.itemId == m.itemId)) {
              await enqueue(
                op: m.op,
                itemId: m.itemId,
                baseVersion: m.baseVersion,
                keyVersion: m.keyVersion,
                blob: m.blob,
              );
            }
          }
          await prefs.remove(_storageKey);
          // Reload after migration so in-memory matches durable IDs/state.
          final migrated = await rust.syncOutboxGetPending();
          _inMemoryQueue = migrated
              .map(
                (r) => SyncMutation(
                  op: r.op,
                  operationId: r.operationId,
                  itemId: r.itemId,
                  baseVersion: r.baseVersion.toInt(),
                  keyVersion: r.keyVersion.toInt(),
                  blob: r.blob,
                ),
              )
              .toList();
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
        final list = jsonDecode(raw) as List<dynamic>;
        _inMemoryQueue = list
            .map((item) => SyncMutation.fromJson(item as Map<String, dynamic>))
            .toList();
      } else {
        _inMemoryQueue = [];
      }
    } catch (_) {
      _inMemoryQueue = [];
    }
  }

  /// Initializes and preloads the in-memory mutation queue.
  Future<void> init() async {
    await _ensureLoaded();
  }

  /// Reload pending mutations from the durable store.
  ///
  /// This self-heals cases where in-memory state is stale/empty but SQLite
  /// still contains pending outbox rows (e.g. after restart/migration).
  Future<void> reload() async {
    _loaded = true;
    await _reloadFromDurableStore();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonEncode(_inMemoryQueue.map((m) => m.toJson()).toList());
    await prefs.setString(_storageKey, raw);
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

    final existingIdx = _inMemoryQueue.indexWhere((m) => m.itemId == itemId);
    final opId = _uuid.v4();

    final mutation = SyncMutation(
      op: op,
      operationId: opId,
      itemId: itemId,
      baseVersion: baseVersion,
      keyVersion: op == 'delete'
          ? null
          : (keyVersion ?? SyncCrypto.activeKeyVersion),
      blob: blob,
    );

    if (existingIdx != -1) {
      _inMemoryQueue[existingIdx] = mutation;
    } else {
      _inMemoryQueue.add(mutation);
    }

    if (RustLib.instance.initialized) {
      try {
        final item = await rust.syncOutboxEnqueue(
          op: op,
          itemId: itemId,
          baseVersion: baseVersion,
          keyVersion: keyVersion ?? SyncCrypto.activeKeyVersion,
          blob: blob,
        );
        // Update with the operationId generated by the SQLite row
        final idx = _inMemoryQueue.indexWhere((m) => m.itemId == itemId);
        if (idx != -1) {
          _inMemoryQueue[idx] = SyncMutation(
            op: op,
            operationId: item.operationId,
            itemId: itemId,
            baseVersion: baseVersion,
            keyVersion: keyVersion ?? SyncCrypto.activeKeyVersion,
            blob: blob,
          );
        }
      } catch (_) {
        await _save();
      }
    } else {
      await _save();
    }
    return mutation;
  }

  /// Enqueue multiple mutations at once and persist to SQLite in a single transaction.
  Future<void> enqueueBatch(List<SyncMutation> mutations) async {
    if (mutations.isEmpty) return;
    await _ensureLoaded();

    final queued = mutations
        .map(
          (mutation) => SyncMutation(
            op: mutation.op,
            operationId: _uuid.v4(),
            itemId: mutation.itemId,
            baseVersion: mutation.baseVersion,
            keyVersion: mutation.op == 'delete'
                ? null
                : (mutation.keyVersion ?? SyncCrypto.activeKeyVersion),
            blob: mutation.blob,
          ),
        )
        .toList();

    for (final mutation in queued) {
      final existingIdx = _inMemoryQueue.indexWhere(
        (item) => item.itemId == mutation.itemId,
      );
      if (existingIdx == -1) {
        _inMemoryQueue.add(mutation);
      } else {
        _inMemoryQueue[existingIdx] = mutation;
      }
    }

    if (RustLib.instance.initialized) {
      try {
        final rows = await rust.syncOutboxEnqueueBatch(
          items: queued
              .map(
                (mutation) => rust.SyncMutationInput(
                  op: mutation.op,
                  itemId: mutation.itemId,
                  baseVersion: mutation.baseVersion,
                  keyVersion:
                      mutation.keyVersion ?? SyncCrypto.activeKeyVersion,
                  blob: mutation.blob,
                ),
              )
              .toList(),
        );
        for (final row in rows) {
          final existingIdx = _inMemoryQueue.indexWhere(
            (item) => item.itemId == row.itemId,
          );
          if (existingIdx != -1) {
            _inMemoryQueue[existingIdx] = SyncMutation(
              op: row.op,
              operationId: row.operationId,
              itemId: row.itemId,
              baseVersion: row.baseVersion.toInt(),
              keyVersion: row.keyVersion.toInt(),
              blob: row.blob,
            );
          }
        }
        return;
      } catch (_) {
        await _save();
        return;
      }
    }

    await _save();
  }

  /// Retrieve all pending mutations.
  Future<List<SyncMutation>> getPending() async {
    await _ensureLoaded();
    // Source of truth is durable SQLite when available. Refresh to self-heal
    // stale in-memory state (seen on mobile restarts / bridge init races).
    if (RustLib.instance.initialized) {
      try {
        final rows = await rust.syncOutboxGetPending();
        _inMemoryQueue = rows
            .map(
              (r) => SyncMutation(
                op: r.op,
                operationId: r.operationId,
                itemId: r.itemId,
                baseVersion: r.baseVersion.toInt(),
                keyVersion: r.keyVersion.toInt(),
                blob: r.blob,
              ),
            )
            .toList();
      } catch (_) {
        // Keep in-memory fallback.
      }
    }
    return List.unmodifiable(_inMemoryQueue);
  }

  /// Remove successfully committed operations by their operationId.
  Future<void> acknowledge(List<String> operationIds) async {
    await _ensureLoaded();
    final idsSet = operationIds.toSet();
    _inMemoryQueue.removeWhere((m) => idsSet.contains(m.operationId));

    if (RustLib.instance.initialized) {
      try {
        await rust.syncOutboxAcknowledge(operationIds: operationIds);
      } catch (_) {
        await _save();
      }
    } else {
      await _save();
    }
  }

  /// Clear the entire outbox queue (e.g. upon account reset).
  Future<void> clear() async {
    _inMemoryQueue.clear();
    if (RustLib.instance.initialized) {
      try {
        await rust.syncOutboxClear();
      } catch (_) {
        await _save();
      }
    } else {
      await _save();
    }
  }

  int get pendingCount => _inMemoryQueue.length;
}
