import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Title suffix used for local-only conflict copies.
const String conflictCopySuffix = '(Conflicted Copy)';

const Set<String> _volatileDuplicateKeys = <String>{
  'uuid',
  'created_at',
  'createdAt',
  'updated_at',
  'updatedAt',
  'trashed_at',
  'trashedAt',
  'folder_uuid',
  'folderUuid',
  'aid',
};

/// Safe cleanup decisions for exact duplicate conflict copies.
@visibleForTesting
class DuplicateCleanupPlan {
  const DuplicateCleanupPlan({
    required this.deleteUuids,
    required this.dismissOriginalUuids,
    required this.conflictCopiesByOriginalUuid,
    required this.nonConflictDuplicateGroups,
    required this.scanned,
  });

  /// Conflict copies that carry no data their original does not already have.
  final List<String> deleteUuids;

  /// Originals whose conflict banner is now obsolete.
  final Set<String> dismissOriginalUuids;

  /// Deletable copies grouped by the original whose banner they belong to.
  final Map<String, Set<String>> conflictCopiesByOriginalUuid;

  /// Exact duplicates without a conflict marker. Reported, never auto-deleted.
  final int nonConflictDuplicateGroups;

  final int scanned;
}

class _DuplicateEntry {
  const _DuplicateEntry(this.uuid, this.title);

  final String uuid;
  final String title;
}

/// Removes the conflict marker from a title. Repeated suffixes are handled so
/// a legacy copy named `Title (Conflicted Copy) (Conflicted Copy)` still groups
/// with its original.
String normalizeConflictCopyTitle(String title) {
  var result = title.trim();
  while (result.endsWith(conflictCopySuffix)) {
    result = result
        .substring(0, result.length - conflictCopySuffix.length)
        .trimRight();
  }
  return result;
}

bool isConflictCopyTitle(String title) => title.contains(conflictCopySuffix);

Object? _normalizeDuplicateJson(Object? value) {
  if (value is Map) {
    final keys =
        value.keys
            .map((key) => key.toString())
            .where((key) => !_volatileDuplicateKeys.contains(key))
            .toList()
          ..sort();
    return <String, Object?>{
      for (final key in keys) key: _normalizeDuplicateJson(value[key]),
    };
  }
  if (value is List) {
    return value.map(_normalizeDuplicateJson).toList(growable: false);
  }
  return value;
}

/// Canonical record payload used for local duplicate detection.
///
/// UUIDs and timestamps are metadata; conflict copies rewrite them. Attachments
/// are intentionally dropped because materialized conflict copies do not carry
/// them. Everything else must match exactly before anything is deleted.
@visibleForTesting
Map<String, Object?> canonicalDuplicatePayload(Map<String, dynamic> record) {
  final normalized = (_normalizeDuplicateJson(record) as Map<String, Object?>)
    ..remove('attachments');
  final title = normalized['title'];
  if (title is String) {
    normalized['title'] = normalizeConflictCopyTitle(title);
  }
  return normalized;
}

class DuplicateFingerprintRecord {
  const DuplicateFingerprintRecord({
    required this.uuid,
    required this.title,
    required this.fingerprint,
  });

  final String uuid;
  final String title;
  final String fingerprint;
}

/// Builds a deletion plan from decrypted local record JSON.
///
/// Only conflict copies that are byte-for-byte identical to an original after
/// metadata normalization are removable. Exact duplicates without a conflict
/// marker are counted but left alone: they may be intentional (for example two
/// accounts sharing one credential on different sites).
@visibleForTesting
DuplicateCleanupPlan planDuplicateCleanup(
  Map<String, Map<String, dynamic>> recordsByUuid, {
  Set<String> syncedUuids = const <String>{},
}) {
  final fingerprints = <DuplicateFingerprintRecord>[
    for (final entry in recordsByUuid.entries)
      DuplicateFingerprintRecord(
        uuid: entry.key,
        title: entry.value['title'] as String? ?? '',
        fingerprint: jsonEncode(canonicalDuplicatePayload(entry.value)),
      ),
  ];
  return planDuplicateCleanupFromFingerprints(
    fingerprints,
    syncedUuids: syncedUuids,
  );
}

/// Builds a deletion plan from precomputed Rust content fingerprints so no
/// secret plaintext crosses the FFI bridge.
DuplicateCleanupPlan planDuplicateCleanupFromFingerprints(
  Iterable<DuplicateFingerprintRecord> records, {
  Set<String> syncedUuids = const <String>{},
}) {
  final groups = <String, List<_DuplicateEntry>>{};
  var scanned = 0;
  for (final record in records) {
    scanned++;
    groups
        .putIfAbsent(record.fingerprint, () => <_DuplicateEntry>[])
        .add(_DuplicateEntry(record.uuid, record.title));
  }

  final deleteUuids = <String>[];
  final dismissOriginalUuids = <String>{};
  final copiesByOriginal = <String, Set<String>>{};
  var nonConflictDuplicateGroups = 0;

  _DuplicateEntry pickKeeper(List<_DuplicateEntry> candidates) {
    for (final candidate in candidates) {
      if (syncedUuids.contains(candidate.uuid)) {
        return candidate;
      }
    }
    return candidates.first;
  }

  for (final entries in groups.values) {
    if (entries.length < 2) continue;
    final copies = entries
        .where((entry) => isConflictCopyTitle(entry.title))
        .toList(growable: false);
    if (copies.isEmpty) {
      nonConflictDuplicateGroups++;
      continue;
    }
    final originals = entries
        .where((entry) => !isConflictCopyTitle(entry.title))
        .toList(growable: false);
    final keeper = originals.isNotEmpty
        ? pickKeeper(originals)
        : pickKeeper(copies);
    for (final copy in copies) {
      if (copy.uuid == keeper.uuid) continue;
      deleteUuids.add(copy.uuid);
      if (originals.isNotEmpty) {
        final originalUuid = keeper.uuid;
        dismissOriginalUuids.add(originalUuid);
        copiesByOriginal
            .putIfAbsent(originalUuid, () => <String>{})
            .add(copy.uuid);
      }
    }
    if (originals.length > 1) {
      // Identical non-conflict records are ambiguous. Keep them and let the
      // user decide; auto-deleting here could discard intentional entries.
      nonConflictDuplicateGroups++;
    }
  }

  return DuplicateCleanupPlan(
    deleteUuids: List<String>.unmodifiable(deleteUuids.toSet()),
    dismissOriginalUuids: Set<String>.unmodifiable(dismissOriginalUuids),
    conflictCopiesByOriginalUuid: Map<String, Set<String>>.unmodifiable(
      copiesByOriginal.map(
        (key, value) => MapEntry(key, Set<String>.unmodifiable(value)),
      ),
    ),
    nonConflictDuplicateGroups: nonConflictDuplicateGroups,
    scanned: scanned,
  );
}
