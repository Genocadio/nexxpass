import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/rust/api/core.dart' as rust;
import '../vault_service.dart';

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

  Map<String, dynamic> toJson() => {
        'original_uuid': originalUuid,
        'original_title': originalTitle,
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

  Future<void> recordConflict({
    required String originalUuid,
    required String originalTitle,
    required String conflictedCopyUuid,
    required int remoteVersion,
  }) async {
    _conflicts.removeWhere((c) =>
        c.originalUuid == originalUuid ||
        c.conflictedCopyUuid == conflictedCopyUuid);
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
  }

  Future<void> dismissConflict(String originalUuid) async {
    _conflicts.removeWhere((c) => c.originalUuid == originalUuid);
    await _persist();
  }

  /// Resolution 1: Keep Current (Cloud) version.
  /// Deletes the local conflicted copy and clears the conflict.
  Future<void> resolveKeepCurrent(SyncConflict conflict) async {
    try {
      await VaultService.instance.deleteRecord(conflict.conflictedCopyUuid);
    } catch (e) {
      debugPrint('[SyncConflictStore] Error deleting conflicted copy: $e');
    }
    await dismissConflict(conflict.originalUuid);
  }

  /// Resolution 2: Keep Conflicted Copy.
  /// Overwrites the original record with the fields from the conflicted copy,
  /// deletes the conflicted copy, and clears the conflict.
  Future<void> resolveKeepConflicted(SyncConflict conflict) async {
    try {
      final copy = await VaultService.instance.getRecord(conflict.conflictedCopyUuid);
      final orig = await VaultService.instance.getRecord(conflict.originalUuid);

      final updated = rust.Record(
        uuid: orig.uuid,
        title: conflict.originalTitle,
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
        passkey: copy.passkey,
        customFields: copy.customFields,
        securityQuestions: copy.securityQuestions,
        passwordHistory: copy.passwordHistory,
        linkedRecords: copy.linkedRecords,
        folderUuid: orig.folderUuid,
        attachments: orig.attachments,
        trashedAt: orig.trashedAt,
      );
      await VaultService.instance.updateRecord(updated);
      await VaultService.instance.deleteRecord(conflict.conflictedCopyUuid);
    } catch (e) {
      debugPrint('[SyncConflictStore] Error applying conflicted copy: $e');
    }
    await dismissConflict(conflict.originalUuid);
  }

  /// Resolution 3: Keep Both.
  /// Simply dismisses the conflict banner while leaving both records in the vault.
  Future<void> resolveKeepBoth(SyncConflict conflict) async {
    await dismissConflict(conflict.originalUuid);
  }
}
