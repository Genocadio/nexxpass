part of '../vault_service.dart';

// RustVaultService: import and export.

mixin _RustVaultTransfer on VaultService {
  @override
  Future<rust.ImportResult> importVaultRecords({
    required List<int> payload,
    rust.ImportFormat format = rust.ImportFormat.autoDetect,
  }) async {
    try {
      final result = await rust.importVaultRecords(
        payload: payload,
        format: format,
      );
      if (result.importedCount > 0 || result.mergedCount > 0) {
        SyncEngine.instance.requestLocalReconcile();
      }
      return result;
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.ImportScan> scanImport({
    required List<int> payload,
    rust.ImportFormat format = rust.ImportFormat.autoDetect,
  }) async {
    try {
      return await rust.scanImport(payload: payload, format: format);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.ImportResult> applyImport({
    required List<int> payload,
    rust.ImportFormat format = rust.ImportFormat.autoDetect,
    required List<rust.ImportPlanEntry> plan,
    String? folderUuid,
    bool groupByExportFolder = true,
  }) async {
    try {
      final result = await rust.applyImport(
        payload: payload,
        format: format,
        plan: plan,
        folderUuid: folderUuid,
        groupByExportFolder: groupByExportFolder,
      );
      if (result.importedCount > 0 || result.mergedCount > 0) {
        SyncEngine.instance.requestLocalReconcile();
      }
      return result;
    } catch (e) {
      throw _mapError(e);
    }
  }

  // ── Organization: folders, attachments, trash (Task 6) ──────────────────

  @override
  Future<String> exportVaultJson() async {
    try {
      return await rust.exportVaultJson();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<String> exportRecordJson(String uuid) async {
    try {
      return await rust.exportRecordJson(uuid: uuid);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<Uint8List> exportVaultEncrypted({
    required String exportPassword,
  }) async {
    try {
      return await rust.exportVaultEncrypted(exportPassword: exportPassword);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<String> buildCxfExport() async {
    try {
      return await rust.buildCxfExport();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<String> decryptNxpExport({
    required List<int> payload,
    required String exportPassword,
  }) async {
    try {
      return await rust.decryptNxpExport(
        payload: payload,
        exportPassword: exportPassword,
      );
    } catch (e) {
      throw _mapError(e);
    }
  }
}
