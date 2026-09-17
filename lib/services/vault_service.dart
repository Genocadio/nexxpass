import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../core/errors/vault_errors.dart';
import '../core/rust/api/core.dart' as rust;

/// The filename used for the vault SQLite database inside internal storage.
const _kVaultFileName = 'nexxpass.vault.db';

/// Abstract vault service interface.
///
/// Production uses [RustVaultService]; tests substitute a fake via the
/// `@visibleForTesting` setter so widget tests never touch the Rust bridge
/// or platform plugins.
abstract class VaultService {
  static VaultService _service = RustVaultService();

  /// The active vault service.
  static VaultService get instance => _service;

  /// Replace the vault service instance.
  ///
  /// **Always** reset in `tearDown` / `addTearDown`:
  /// ```dart
  /// VaultService.instance = FakeVaultService();
  /// addTearDown(() => VaultService.instance = RustVaultService());
  /// ```
  @visibleForTesting
  static set instance(VaultService service) => _service = service;

  bool isUnlocked();
  Future<bool> isUnlockedAsync();
  Future<bool> vaultExists();
  Future<void> createVault(Uint8List password);
  Future<void> unlockVault(Uint8List password);
  Future<void> lockVault();
  Future<List<rust.RecordListItem>> listRecords();
  Future<rust.Record> getRecord(String uuid);
  Future<String> addRecord(rust.NewRecord record);
  Future<void> updateRecord(rust.Record record);
  Future<void> deleteRecord(String uuid);
  Future<String> generatePassword(rust.PasswordGeneratorOptions opts);
  Future<rust.PasswordStrengthReport> estimateStrength(String password);
  Future<void> changeMasterPassword({
    required Uint8List oldPassword,
    required Uint8List newPassword,
  });
  Future<String> coreVersion();
}

// ── Production implementation ───────────────────────────────────────────────

/// Production vault service backed by the Rust core via flutter_rust_bridge.
class RustVaultService extends VaultService {
  bool _isUnlocked = false;

  Future<String> get _dbPath async {
    final dir = await getApplicationDocumentsDirectory();
    return '${dir.path}/$_kVaultFileName';
  }

  @override
  bool isUnlocked() => _isUnlocked;

  @override
  Future<bool> isUnlockedAsync() async {
    _isUnlocked = await rust.isUnlocked();
    return _isUnlocked;
  }

  @override
  Future<bool> vaultExists() async {
    final path = await _dbPath;
    return rust.vaultExists(dbPath: path);
  }

  @override
  Future<void> createVault(Uint8List password) async {
    final path = await _dbPath;
    try {
      await rust.createVault(dbPath: path, masterPassword: password);
    } catch (e) {
      throw _mapError(e);
    } finally {
      password.fillRange(0, password.length, 0);
    }
  }

  @override
  Future<void> unlockVault(Uint8List password) async {
    final path = await _dbPath;
    try {
      await rust.unlockVault(dbPath: path, masterPassword: password);
      _isUnlocked = true;
    } catch (e) {
      _isUnlocked = false;
      throw _mapError(e);
    } finally {
      password.fillRange(0, password.length, 0);
    }
  }

  @override
  Future<void> lockVault() async {
    try {
      await rust.lockVault();
    } catch (e) {
      throw _mapError(e);
    } finally {
      _isUnlocked = false;
    }
  }

  @override
  Future<List<rust.RecordListItem>> listRecords() async {
    try {
      return await rust.listRecords();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.Record> getRecord(String uuid) async {
    try {
      return await rust.getRecord(uuid: uuid);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<String> addRecord(rust.NewRecord record) async {
    try {
      return await rust.addRecord(record: record);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> updateRecord(rust.Record record) async {
    try {
      await rust.updateRecord(record: record);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> deleteRecord(String uuid) async {
    try {
      await rust.deleteRecord(uuid: uuid);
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
  Future<void> changeMasterPassword({
    required Uint8List oldPassword,
    required Uint8List newPassword,
  }) async {
    final path = await _dbPath;
    try {
      await rust.changeMasterPassword(
        dbPath: path,
        oldPassword: oldPassword,
        newPassword: newPassword,
      );
    } catch (e) {
      throw _mapError(e);
    } finally {
      oldPassword.fillRange(0, oldPassword.length, 0);
      newPassword.fillRange(0, newPassword.length, 0);
    }
  }

  @override
  Future<String> coreVersion() => rust.coreVersion();

  VaultError _mapError(Object e) {
    final msg = e.toString();
    if (msg.contains('VaultNotFound')) return const VaultNotFoundError();
    if (msg.contains('VaultAlreadyExists')) {
      return const VaultAlreadyExistsError();
    }
    if (msg.contains('InvalidMasterPassword')) {
      return const InvalidMasterPasswordError();
    }
    if (msg.contains('VaultLocked')) return const VaultLockedError();
    if (msg.contains('RecordNotFound')) return const RecordNotFoundError();
    if (msg.contains('VaultIntegrityError')) return VaultIntegrityError(msg);
    if (msg.contains('UnsupportedFormatVersion')) {
      return UnsupportedFormatVersionError(found: 0, supported: 1);
    }
    if (kDebugMode) {
      debugPrint('[VaultService] Error type: ${e.runtimeType}');
    }
    return UnknownVaultError(e.runtimeType.toString());
  }
}
