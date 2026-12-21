import 'package:flutter/foundation.dart';

/// Lightweight folder descriptor used by [planFolderDeduplication].
@immutable
class FolderDedupEntry {
  const FolderDedupEntry({
    required this.uuid,
    required this.name,
    this.parentUuid,
    this.favorite = false,
  });

  final String uuid;
  final String name;
  final String? parentUuid;
  final bool favorite;
}

/// Deterministic merge plan that collapses duplicate sibling folders
/// (same normalized name and parent) into a single canonical folder.
@immutable
class FolderDedupPlan {
  const FolderDedupPlan({
    required this.mergedToCanonical,
    required this.reparentFolders,
    required this.promoteFavoriteUuids,
    required this.deleteUuids,
  });

  /// Maps every duplicate folder UUID to its final surviving canonical UUID.
  final Map<String, String> mergedToCanonical;

  /// Surviving folders whose `parentUuid` must be updated to a canonical parent.
  final Map<String, String> reparentFolders;

  /// Canonical winners that should become `favorite = true` because at least
  /// one merged duplicate was starred as the default folder.
  final Set<String> promoteFavoriteUuids;

  /// Duplicate folder UUIDs to delete (deepest-first, then UUID ascending).
  final List<String> deleteUuids;

  bool get hasChanges => deleteUuids.isNotEmpty;
}

/// Computes a deterministic, cross-device-consistent deduplication plan for
/// folders sharing the same normalized `(name.trim().toLowerCase(), parentUuid)`.
///
/// Winner selection prefers folders already synced with the server
/// ([syncedUuids]) and breaks ties strictly by lexicographically smallest UUID
/// so every device in a sync chain independently converges to the exact same
/// canonical folder regardless of local pull timestamps.
FolderDedupPlan planFolderDeduplication(
  Iterable<FolderDedupEntry> folders, {
  Set<String> syncedUuids = const <String>{},
}) {
  final byUuid = <String, FolderDedupEntry>{};
  for (final folder in folders) {
    if (folder.uuid.isEmpty) continue;
    byUuid[folder.uuid] = folder;
  }

  if (byUuid.length < 2) {
    return const FolderDedupPlan(
      mergedToCanonical: <String, String>{},
      reparentFolders: <String, String>{},
      promoteFavoriteUuids: <String>{},
      deleteUuids: <String>[],
    );
  }

  final active = Map<String, FolderDedupEntry>.of(byUuid);
  final effectiveParent = <String, String?>{
    for (final entry in byUuid.entries) entry.key: entry.value.parentUuid,
  };
  final mergedToCanonical = <String, String>{};
  final inheritedFavorite = <String>{};

  int compareCandidates(FolderDedupEntry a, FolderDedupEntry b) {
    final aSynced = syncedUuids.contains(a.uuid);
    final bSynced = syncedUuids.contains(b.uuid);
    if (aSynced != bSynced) {
      return aSynced ? -1 : 1;
    }
    return a.uuid.compareTo(b.uuid);
  }

  // Fixed-point loop: merging parent duplicates can expose duplicate child
  // folders that now share the same canonical parent.
  final maxPasses = byUuid.length + 1;
  for (var pass = 0; pass < maxPasses; pass++) {
    final groups = <String, List<FolderDedupEntry>>{};
    for (final folder in active.values) {
      final parentKey = effectiveParent[folder.uuid] ?? '';
      final key = '$parentKey\u0000${folder.name.trim().toLowerCase()}';
      groups.putIfAbsent(key, () => <FolderDedupEntry>[]).add(folder);
    }

    var mergedInPass = false;
    for (final group in groups.values) {
      if (group.length < 2) continue;
      mergedInPass = true;
      group.sort(compareCandidates);
      final winner = group.first;
      for (final loser in group.skip(1)) {
        if (loser.favorite || inheritedFavorite.remove(loser.uuid)) {
          inheritedFavorite.add(winner.uuid);
        }
        active.remove(loser.uuid);
        mergedToCanonical[loser.uuid] = winner.uuid;

        // Keep transitive mappings pointing straight at the final winner.
        for (final key in mergedToCanonical.keys.toList(growable: false)) {
          if (mergedToCanonical[key] == loser.uuid) {
            mergedToCanonical[key] = winner.uuid;
          }
        }
        for (final key in effectiveParent.keys.toList(growable: false)) {
          if (effectiveParent[key] == loser.uuid) {
            effectiveParent[key] = winner.uuid;
          }
        }
      }
    }

    if (!mergedInPass) break;
  }

  if (mergedToCanonical.isEmpty) {
    return const FolderDedupPlan(
      mergedToCanonical: <String, String>{},
      reparentFolders: <String, String>{},
      promoteFavoriteUuids: <String>{},
      deleteUuids: <String>[],
    );
  }

  final reparentFolders = <String, String>{};
  for (final folder in active.values) {
    final nextParent = effectiveParent[folder.uuid];
    if (nextParent != folder.parentUuid && nextParent != null) {
      reparentFolders[folder.uuid] = nextParent;
    }
  }

  final promoteFavoriteUuids = <String>{
    for (final uuid in inheritedFavorite)
      if (active[uuid] != null && !active[uuid]!.favorite) uuid,
  };

  int originalDepth(String uuid) {
    var depth = 0;
    var cursor = byUuid[uuid]?.parentUuid;
    final seen = <String>{uuid};
    while (cursor != null && seen.add(cursor)) {
      depth++;
      cursor = byUuid[cursor]?.parentUuid;
    }
    return depth;
  }

  final deleteUuids = mergedToCanonical.keys.toList(growable: false)
    ..sort((a, b) {
      final depthCmp = originalDepth(b).compareTo(originalDepth(a));
      if (depthCmp != 0) return depthCmp;
      return a.compareTo(b);
    });

  return FolderDedupPlan(
    mergedToCanonical: Map<String, String>.unmodifiable(mergedToCanonical),
    reparentFolders: Map<String, String>.unmodifiable(reparentFolders),
    promoteFavoriteUuids: Set<String>.unmodifiable(promoteFavoriteUuids),
    deleteUuids: List<String>.unmodifiable(deleteUuids),
  );
}
