part of '../vault_service.dart';

// RustVaultService: records, usage, password tools and autofill lookups.

mixin _RustVaultRecords on VaultService, _RustVaultMacAutofill {
  @override
  Future<void> recordUsage(String uuid, {String? host}) async {
    try {
      await rust.usageRecord(uuid: uuid, host: host);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<rust.RecordUsage>> listUsage() async {
    try {
      return await rust.usageList();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<int> pruneUsage(List<String> liveUuids) async {
    try {
      return await rust.usagePrune(liveUuids: liveUuids);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> clearUsage() async {
    try {
      await rust.usageClear();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<rust.RecordListItem>> listRecords() async {
    final started = Stopwatch()..start();
    try {
      final records = await rust.listRecords();
      perfLog(
        'vault.listRecords rows=${records.length} in ${started.elapsedMilliseconds}ms',
      );
      return records;
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.Record> getRecord(String uuid) async {
    final started = Stopwatch()..start();
    try {
      final record = await rust.getRecord(uuid: uuid);
      perfLog('vault.getRecord in ${started.elapsedMilliseconds}ms');
      return record;
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<String> addRecord(rust.NewRecord record) async {
    try {
      final uuid = await rust.addRecord(record: record);
      unawaited(
        SyncEngine.instance.enqueueLocalMutation(uuid: uuid, isDeleted: false),
      );
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        _scheduleMacAutofillSync();
      }
      return uuid;
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> updateRecord(rust.Record record) async {
    try {
      await rust.updateRecord(record: record);
      unawaited(
        SyncEngine.instance.enqueueLocalMutation(
          uuid: record.uuid,
          isDeleted: false,
        ),
      );
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        _scheduleMacAutofillSync();
      }
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> updateRecordTags(String uuid, List<String> tags) async {
    try {
      await rust.updateRecordTags(uuid: uuid, tags: tags);
      unawaited(
        SyncEngine.instance.enqueueLocalMutation(uuid: uuid, isDeleted: false),
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> deleteRecord(String uuid) async {
    try {
      await rust.deleteRecord(uuid: uuid);
      unawaited(
        SyncEngine.instance.enqueueLocalMutation(uuid: uuid, isDeleted: true),
      );
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        _scheduleMacAutofillSync();
      }
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<String> generatePassword(rust.PasswordGeneratorOptions opts) async {
    try {
      return await rust.generatePassword(opts: opts);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.PasswordStrengthReport> estimateStrength(String password) async {
    try {
      return await rust.estimateStrength(password: password);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.PasswordHealth> passwordHealth() async {
    try {
      return await rust.passwordHealth();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<rust.AutofillRecord>> fillRecordsForDomain(
    String domain,
    String package,
    String formKind,
  ) async {
    try {
      return await rust.fillRecordsForDomain(
        domain: domain,
        package: package,
        formKind: formKind,
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<rust.AutofillRecord>> fillRecordsForRequest(
    String domain,
    String package,
    String formKind,
    String scheme,
  ) async {
    try {
      return await rust.fillRecordsForRequest(
        domain: domain,
        package: package,
        formKind: formKind,
        scheme: scheme,
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.CardSecrets> fillRecordCard(String uuid) async {
    try {
      return await rust.fillRecordCard(uuid: uuid);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<Map<String, List<int>>> fillRecordIdentity(String uuid) async {
    try {
      return await rust.fillRecordIdentity(uuid: uuid);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<int>> fillRecordPassword(String uuid) async {
    try {
      final result = await rust.fillRecordPassword(uuid: uuid);
      return result;
    } catch (e) {
      throw _mapError(e);
    }
  }
}
