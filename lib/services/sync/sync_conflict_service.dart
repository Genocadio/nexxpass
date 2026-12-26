import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/rust/frb_generated.dart';
import '../../core/rust_api.dart' as rust;
import '../vault_service.dart';
import 'sync_duplicate_cleanup.dart';
import 'sync_engine.dart';
import 'sync_version_store.dart';

/// Represents an active synchronization conflict between the cloud version of a record
/// and a concurrently modified local version.
class SyncConflict {
  final String originalUuid;
  final String originalTitle;
  final String conflictedCopyUuid;
  final int remoteVersion;
  final DateTime detectedAt;

  const SyncConflict({
    required this.originalUuid,
    required this.originalTitle,
    required this.conflictedCopyUuid,
    required this.remoteVersion,
    required this.detectedAt,
  });

  // Omit `original_title` from unencrypted SharedPreferences so vault titles
  // and URLs never leak in cleartext outside the encrypted SQLite database.
  Map<String, dynamic> toJson() => {
    'original_uuid': originalUuid,
    'conflicted_copy_uuid': conflictedCopyUuid,
    'remote_version': remoteVersion,
    'detected_at': detectedAt.millisecondsSinceEpoch,
  };

  factory SyncConflict.fromJson(Map<String, dynamic> json) => SyncConflict(
    originalUuid: json['original_uuid'] as String,
    originalTitle: json['original_title'] as String? ?? 'Untitled',
    conflictedCopyUuid: json['conflicted_copy_uuid'] as String,
    remoteVersion: (json['remote_version'] as num?)?.toInt() ?? 1,
    detectedAt: DateTime.fromMillisecondsSinceEpoch(
      (json['detected_at'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    ),
  );
}

/// Manages active record conflicts, persisting them locally and notifying the UI.
class SyncConflictStore {
  SyncConflictStore._();
  static final SyncConflictStore instance = SyncConflictStore._();

  static const _prefKey = 'sync_active_conflicts';
  final List<SyncConflict> _conflicts = [];
  final ValueNotifier<List<SyncConflict>> conflictsNotifier =
      ValueNotifier<List<SyncConflict>>([]);

  List<SyncConflict> get activeConflicts => List.unmodifiable(_conflicts);

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefKey);
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw) as List<dynamic>;
        _conflicts.clear();
        for (final item in list) {
          if (item is Map<String, dynamic>) {
            _conflicts.add(SyncConflict.fromJson(item));
          }
        }
        conflictsNotifier.value = List.unmodifiable(_conflicts);
      }
    } catch (e) {
      debugPrint('[SyncConflictStore] Failed to load conflicts: $e');
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final data = jsonEncode(_conflicts.map((c) => c.toJson()).toList());
      await prefs.setString(_prefKey, data);
      conflictsNotifier.value = List.unmodifiable(_conflicts);
    } catch (e) {
      debugPrint('[SyncConflictStore] Failed to persist conflicts: $e');
    }
    await publishLocalOnly();
  }

  /// Writes the conflict copies through to the vault, where Rust leaves them
  /// out when it records saves (`sync_local_only`). Called on every change
  /// and after unlock.
  Future<void> publishLocalOnly() async {
    if (!RustLib.instance.initialized) return;
    try {
      await rust.syncLocalOnlySet(
        itemIds: [
          for (final c in _conflicts)
            if (c.conflictedCopyUuid.isNotEmpty) c.conflictedCopyUuid,
        ],
      );
    } catch (e) {
      debugPrint(
        '[SyncConflictStore] Conflict copies not saved to the vault: $e',
      );
    }
  }

  bool hasConflict(String uuid) {
    return _conflicts.any(
      (c) => c.originalUuid == uuid || c.conflictedCopyUuid == uuid,
    );
  }

  SyncConflict? getConflict(String uuid) {
    for (final c in _conflicts) {
      if (c.originalUuid == uuid || c.conflictedCopyUuid == uuid) {
        return c;
      }
    }
    return null;
  }

  /// True when [uuid] is a local-only conflicted copy that must never sync.
  bool isConflictCopy(String uuid) {
    return _conflicts.any((c) => c.conflictedCopyUuid == uuid);
  }

  Future<void> recordConflict({
    required String originalUuid,
    required String originalTitle,
    required String conflictedCopyUuid,
    required int remoteVersion,
  }) async {
    // Delete any superseded local-only conflict copy for this original so
    // repeated conflicts never orphan extra "(Conflicted Copy)" rows.
    final supersededCopies = _conflicts
        .where(
          (c) =>
              c.originalUuid == originalUuid &&
              c.conflictedCopyUuid.isNotEmpty &&
              c.conflictedCopyUuid != conflictedCopyUuid,
        )
        .map((c) => c.conflictedCopyUuid)
        .toList(growable: false);
    _conflicts.removeWhere(
      (c) =>
          c.originalUuid == originalUuid ||
          (conflictedCopyUuid.isNotEmpty &&
              c.conflictedCopyUuid == conflictedCopyUuid),
    );
    _conflicts.add(
      SyncConflict(
        originalUuid: originalUuid,
        originalTitle: originalTitle,
        conflictedCopyUuid: conflictedCopyUuid,
        remoteVersion: remoteVersion,
        detectedAt: DateTime.now(),
      ),
    );
    await _persist();
    if (supersededCopies.isNotEmpty) {
      await SyncEngine.instance.runWithoutLocalEnqueue(() async {
        for (final staleCopyUuid in supersededCopies) {
          try {
            await VaultService.instance.deleteRecord(staleCopyUuid);
          } catch (_) {}
        }
      });
    }
  }

  Future<void> dismissConflict(String originalUuid) async {
    _conflicts.removeWhere((c) => c.originalUuid == originalUuid);
    await _persist();
  }

  Future<void> dismissConflictByCopyUuid(String copyUuid) async {
    if (copyUuid.isEmpty) return;
    final before = _conflicts.length;
    _conflicts.removeWhere((c) => c.conflictedCopyUuid == copyUuid);
    if (_conflicts.length != before) {
      await _persist();
    }
  }

  /// Removes conflict entries whose original or materialized copy no longer
  /// exists in the local vault so stale badges self-heal automatically.
  Future<int> pruneStaleConflicts(Set<String> existingRecordUuids) async {
    final before = _conflicts.length;
    _conflicts.removeWhere((c) {
      final originalMissing = !existingRecordUuids.contains(c.originalUuid);
      final copyMissing =
          c.conflictedCopyUuid.isNotEmpty &&
          !existingRecordUuids.contains(c.conflictedCopyUuid);
      return originalMissing || copyMissing;
    });
    final removed = before - _conflicts.length;
    if (removed > 0) {
      await _persist();
    }
    return removed;
  }

  /// Resolution 1: Keep Current (local) version.
  /// Deletes the local-only remote copy and re-publishes the kept local value
  /// on top of the version the server reported for the conflict.
  Future<void> resolveKeepCurrent(SyncConflict conflict) async {
    try {
      await VaultService.instance.deleteRecord(conflict.conflictedCopyUuid);
    } catch (e) {
      debugPrint('[SyncConflictStore] Error deleting conflicted copy: $e');
    }
    try {
      await SyncVersionStore.instance.setVersion(
        conflict.originalUuid,
        conflict.remoteVersion,
      );
      await SyncEngine.instance.enqueueLocalMutation(
        uuid: conflict.originalUuid,
        isDeleted: false,
      );
    } catch (e) {
      debugPrint('[SyncConflictStore] Error republishing kept record: $e');
    }
    await dismissConflict(conflict.originalUuid);
  }

  /// Resolution 2: Keep Conflicted Copy.
  /// Overwrites the original record with the fields from the conflicted copy,
  /// deletes the conflicted copy, and clears the conflict.
  Future<void> resolveKeepConflicted(SyncConflict conflict) async {
    try {
      final copy = await VaultService.instance.getRecord(
        conflict.conflictedCopyUuid,
      );
      final orig = await VaultService.instance.getRecord(conflict.originalUuid);

      final updated = rust.Record(
        uuid: orig.uuid,
        title: normalizeConflictCopyTitle(orig.title),
        username: copy.username,
        password: copy.password,
        url: copy.url,
        totpSecret: copy.totpSecret,
        uris: copy.uris,
        notes: copy.notes,
        tags: copy.tags,
        favorite: orig.favorite,
        archived: orig.archived,
        createdAt: orig.createdAt,
        updatedAt: copy.updatedAt,
        recordType: copy.recordType,
        login: copy.login,
        secureNote: copy.secureNote,
        card: copy.card,
        identity: copy.identity,
        sshKey: copy.sshKey,
        wifi: copy.wifi,
        database: copy.database,
        apiCredential: copy.apiCredential,
        environment: copy.environment,
        passkey: copy.passkey,
        customFields: copy.customFields,
        securityQuestions: copy.securityQuestions,
        passwordHistory: copy.passwordHistory,
        linkedRecords: copy.linkedRecords,
        folderUuid: orig.folderUuid,
        attachments: orig.attachments,
        trashedAt: orig.trashedAt,
      );
      await SyncVersionStore.instance.setVersion(
        conflict.originalUuid,
        conflict.remoteVersion,
      );
      await SyncEngine.instance.runWithoutLocalEnqueue(() async {
        await VaultService.instance.updateRecord(updated);
        await VaultService.instance.deleteRecord(conflict.conflictedCopyUuid);
      });
    } catch (e) {
      debugPrint('[SyncConflictStore] Error applying conflicted copy: $e');
    }
    await dismissConflict(conflict.originalUuid);
  }

  /// Resolution 3: Keep Both.
  /// Leaves both records in the vault and re-publishes the kept local value.
  Future<void> resolveKeepBoth(SyncConflict conflict) async {
    try {
      await SyncVersionStore.instance.setVersion(
        conflict.originalUuid,
        conflict.remoteVersion,
      );
      await SyncEngine.instance.enqueueLocalMutation(
        uuid: conflict.originalUuid,
        isDeleted: false,
      );
    } catch (e) {
      debugPrint('[SyncConflictStore] Error republishing local record: $e');
    }
    await dismissConflict(conflict.originalUuid);
  }
}
