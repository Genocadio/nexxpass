import 'package:path_provider/path_provider.dart';
import 'package:flutter/foundation.dart';
import '../core/errors/vault_errors.dart';
import '../core/rust/api/core.dart' as rust;

/// The filename used for the vault SQLite database inside internal storage.
const _kVaultFileName = 'nexxpass.vault.db';

/// Service that wraps Rust bridge calls for vault operations.
///
/// All master-password bytes are zeroed immediately after crossing the bridge.
/// Key material NEVER passes through this class — only through Rust.
class VaultService {
  VaultService._();

  static VaultService? _instance;
  static VaultService get instance => _instance ??= VaultService._();

  bool _isUnlocked = false;

  /// Resolves the internal storage path for the vault database.
  Future<String> get _dbPath async {
    final dir = await getApplicationDocumentsDirectory();
    return '${dir.path}/$_kVaultFileName';
  }

  /// Returns true if a vault database exists on disk.
  Future<bool> vaultExists() async {
    final path = await _dbPath;
    return rust.vaultExists(dbPath: path);
  }

  /// Creates a new vault protected by [password].
  ///
  /// [password] is zeroed after the Rust call returns.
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

  /// Unlocks the vault with [password].
  ///
  /// [password] is zeroed after the Rust call returns.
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

  /// Locks the vault and zeroizes the DEK in Rust memory.
  Future<void> lockVault() async {
    try {
      await rust.lockVault();
    } catch (e) {
      throw _mapError(e);
    } finally {
      _isUnlocked = false;
    }
  }

  /// Returns true if the vault is currently unlocked (in-memory cached state).
  bool isUnlocked() => _isUnlocked;

  /// Queries the Rust state directly to check if unlocked.
  Future<bool> isUnlockedAsync() async {
    final state = await rust.isUnlocked();
    _isUnlocked = state;
    return state;
  }

  // ── Record CRUD ─────────────────────────────────────────────────────────────

  /// Returns a summary list of all records (title + username only).
  Future<List<rust.RecordListItem>> listRecords() async {
    try {
      return await rust.listRecords();
    } catch (e) {
      throw _mapError(e);
    }
  }

  /// Returns the full record for the given [uuid].
  Future<rust.Record> getRecord(String uuid) async {
    try {
      return await rust.getRecord(uuid: uuid);
    } catch (e) {
      throw _mapError(e);
    }
  }

  /// Adds a new record. Returns the new record's UUID.
  Future<String> addRecord(rust.NewRecord record) async {
    try {
      return await rust.addRecord(record: record);
    } catch (e) {
      throw _mapError(e);
    }
  }

  /// Updates an existing record.
  Future<void> updateRecord(rust.Record record) async {
    try {
      await rust.updateRecord(record: record);
    } catch (e) {
      throw _mapError(e);
    }
  }

  /// Deletes the record with the given [uuid].
  Future<void> deleteRecord(String uuid) async {
    try {
      await rust.deleteRecord(uuid: uuid);
    } catch (e) {
      throw _mapError(e);
    }
  }

  // ── Password utilities ──────────────────────────────────────────────────────

  /// Generates a random password with the given options.
  Future<String> generatePassword(rust.PasswordGeneratorOptions opts) async {
    try {
      return await rust.generatePassword(opts: opts);
    } catch (e) {
      throw _mapError(e);
    }
  }

  /// Estimates the strength of a password. Advisory only.
  Future<rust.PasswordStrengthReport> estimateStrength(String password) async {
    try {
      return await rust.estimateStrength(password: password);
    } catch (e) {
      throw _mapError(e);
    }
  }

  // ── Master password change ──────────────────────────────────────────────────

  /// Changes the master password.
  ///
  /// Both [oldPassword] and [newPassword] are zeroed after the call returns.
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

  /// Returns the Rust core version string.
  Future<String> coreVersion() => rust.coreVersion();

  // ── Error mapping ───────────────────────────────────────────────────────────

  VaultError _mapError(Object e) {
    final msg = e.toString();
    if (msg.contains('VaultNotFound')) return const VaultNotFoundError();
    if (msg.contains('VaultAlreadyExists')) return const VaultAlreadyExistsError();
    if (msg.contains('InvalidMasterPassword')) return const InvalidMasterPasswordError();
    if (msg.contains('VaultLocked')) return const VaultLockedError();
    if (msg.contains('RecordNotFound')) return const RecordNotFoundError();
    if (msg.contains('VaultIntegrityError')) {
      return VaultIntegrityError(msg);
    }
    if (msg.contains('UnsupportedFormatVersion')) {
      return UnsupportedFormatVersionError(found: 0, supported: 1);
    }
    if (kDebugMode) {
      // Only log error type in debug — never the content.
      debugPrint('[VaultService] Error type: ${e.runtimeType}');
    }
    return UnknownVaultError(e.runtimeType.toString());
  }
}
