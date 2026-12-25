part of '../vault_service.dart';

// RustVaultService: folders, attachments, trash and expiring records.

mixin _RustVaultFolders on VaultService {
  @override
  Future<List<rust.Folder>> listFolders() async {
    try {
      return await rust.listFolders();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<String> addFolder({required String name, String? parentUuid}) async {
    try {
      final uuid = await rust.addFolder(name: name, parentUuid: parentUuid);
      unawaited(
        SyncEngine.instance.enqueueFolderMutation(uuid: uuid, isDeleted: false),
      );
      return uuid;
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> upsertFolder({
    required String uuid,
    required String name,
    String? parentUuid,
    bool favorite = false,
  }) async {
    try {
      await rust.upsertFolder(
        uuid: uuid,
        name: name,
        parentUuid: parentUuid,
        favorite: favorite,
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> updateFolder({
    required String uuid,
    required String name,
    String? parentUuid,
  }) async {
    try {
      await rust.updateFolder(uuid: uuid, name: name, parentUuid: parentUuid);
      unawaited(
        SyncEngine.instance.enqueueFolderMutation(uuid: uuid, isDeleted: false),
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> setFolderFavorite({
    required String uuid,
    required bool favorite,
  }) async {
    try {
      await rust.setFolderFavorite(uuid: uuid, favorite: favorite);
      unawaited(
        SyncEngine.instance.enqueueFolderMutation(uuid: uuid, isDeleted: false),
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> deleteFolder(String uuid) async {
    try {
      await rust.deleteFolder(uuid: uuid);
      unawaited(
        SyncEngine.instance.enqueueFolderMutation(uuid: uuid, isDeleted: true),
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.AttachmentInfo> addAttachment({
    required String uuid,
    required String filename,
    required String mime,
    required List<int> data,
  }) async {
    try {
      return await rust.addAttachment(
        uuid: uuid,
        filename: filename,
        mime: mime,
        data: data,
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<rust.AttachmentInfo>> listAttachments(String uuid) async {
    try {
      return await rust.listAttachments(uuid: uuid);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<Uint8List> readAttachment({
    required String uuid,
    required int aid,
  }) async {
    try {
      return await rust.readAttachment(uuid: uuid, aid: aid);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> deleteAttachment({
    required String uuid,
    required int aid,
  }) async {
    try {
      await rust.deleteAttachment(uuid: uuid, aid: aid);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> trashRecord(String uuid) async {
    try {
      await rust.trashRecord(uuid: uuid);
      unawaited(
        SyncEngine.instance.enqueueLocalMutation(uuid: uuid, isDeleted: false),
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> restoreRecord(String uuid) async {
    try {
      await rust.restoreRecord(uuid: uuid);
      unawaited(
        SyncEngine.instance.enqueueLocalMutation(uuid: uuid, isDeleted: false),
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<rust.RecordListItem>> listTrashedRecords() async {
    try {
      return await rust.listTrashedRecords();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> purgeRecord(String uuid) async {
    try {
      await rust.purgeRecord(uuid: uuid);
      unawaited(
        SyncEngine.instance.enqueueLocalMutation(uuid: uuid, isDeleted: true),
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<int> purgeExpiredTrash() async {
    try {
      // Both trash reads come from Rust's in-memory list. What the 30-day
      // window removed goes to sync as a delete, like a purge by hand, so the
      // server and other devices drop it too.
      final before = await rust.listTrashedRecords();
      final purged = await rust.purgeExpiredTrash();
      if (purged > 0) {
        final left = (await rust.listTrashedRecords())
            .map((r) => r.uuid)
            .toSet();
        for (final item in before) {
          if (left.contains(item.uuid)) continue;
          unawaited(
            SyncEngine.instance.enqueueLocalMutation(
              uuid: item.uuid,
              isDeleted: true,
            ),
          );
        }
      }
      return purged;
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<rust.ExpiringItem>> expiringRecords(int daysAhead) async {
    try {
      return await rust.expiringRecords(daysAhead: daysAhead);
    } catch (e) {
      throw _mapError(e);
    }
  }

  // ── Passkeys (WebAuthn/FIDO2) ─────────────────────────────────────────────
}
