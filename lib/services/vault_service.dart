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

  /// Migrate an existing v1 vault to the current (v2) on-disk format.
  ///
  /// Idempotent: a no-op on an already-v2 vault. Requires the master password.
  /// Biometric enrolment is dropped by migration and must be re-enrolled.
  Future<void> migrateVaultToV2(Uint8List masterPassword);

  // ── Biometric unlock (Task 3) ────────────────────────────────────────────

  /// Registers the vault database path with the Rust core. Locked-state
  /// queries (biometric enrolment, re-verification policy) need it before any
  /// session exists. Idempotent and safe to call repeatedly.
  Future<void> registerDbPath();

  Future<bool> biometricSlotExists();
  Future<List<int>> enrollBiometricSlot(Uint8List masterPassword);
  Future<void> unlockWithBiometricSecret(Uint8List secret);
  Future<void> removeBiometricSlot();
  Future<int> lastMasterUnlockTimestamp();
  Future<bool> requiresMasterPassword();
  Future<void> saveBiometricMeta({
    required String keyAlias,
    required Uint8List gcmIv,
    required Uint8List wrappedSecret,
    required int enrolledAt,
    required String backing,
  });
  Future<rust.BiometricMeta?> loadBiometricMeta();
  Future<void> clearBiometricMeta();
  Future<int> reverificationIntervalDays();
  Future<void> setReverificationIntervalDays(int days);
  Future<bool> pinFallbackEnabled();
  Future<void> setPinFallbackEnabled(bool enabled);

  // ── Autofill (Task 4) ─────────────────────────────────────────────────────

  /// Return records whose URL domain matches [domain].
  ///
  /// Only non-sensitive fields are returned (no passwords). Requires an
  /// unlocked session.
  ///
  /// [formKind] is `"login"`, `"card"` or `"any"` and decides which kind of
  /// record the caller's form may be offered.
  Future<List<rust.AutofillRecord>> fillRecordsForDomain(
    String domain,
    String package,
    String formKind,
  );

  /// Decrypt one card record's details, after the user has picked it.
  ///
  /// Throws for anything that is not a card record, so a caller bug cannot
  /// silently produce a dataset full of blanks. The caller MUST discard the
  /// returned buffers after use.
  Future<rust.CardSecrets> fillRecordCard(String uuid);

  /// Decrypt one identity record's fields, after the user has picked it.
  ///
  /// Only the fields the record actually has are returned, keyed by the vault's
  /// own field names (`full_name`, `postal_code`, …), so the caller fills what
  /// exists and nothing else. Throws for anything that is not an identity
  /// record. The caller MUST discard every returned buffer after use.
  Future<Map<String, List<int>>> fillRecordIdentity(String uuid);

  /// Fetch the decrypted password for a single record.
  ///
  /// The caller MUST zero the returned bytes after use. Requires an
  /// unlocked session.
  Future<List<int>> fillRecordPassword(String uuid);
}

// ── Production implementation ───────────────────────────────────────────────

/// Production vault service backed by the Rust core via flutter_rust_bridge.
class RustVaultService extends VaultService {
  bool _isUnlocked = false;
  bool _dbPathRegistered = false;

  Future<String> get _dbPath async {
    final dir = await getApplicationDocumentsDirectory();
    return '${dir.path}/$_kVaultFileName';
  }

  /// Registers the vault path with the Rust core exactly once. All locked-state
  /// biometric/meta calls go through this first.
  @override
  Future<void> registerDbPath() async {
    if (_dbPathRegistered) return;
    final path = await _dbPath;
    await rust.setDbPath(path: path);
    _dbPathRegistered = true;
  }

  @override
  bool isUnlocked() => _isUnlocked;

  @override
  Future<bool> isUnlockedAsync() async {
    try {
      _isUnlocked = await rust.isUnlocked();
    } catch (_) {
      // Rust bridge not initialized (e.g. pure widget tests)
    }
    return _isUnlocked;
  }

  @override
  Future<bool> vaultExists() async {
    final path = await _dbPath;
    return rust.vaultExists(dbPath: path);
  }

  static void _safeZero(Uint8List? bytes) {
    if (bytes == null) return;
    try {
      bytes.fillRange(0, bytes.length, 0);
    } catch (_) {
      // Ignore if unmodifiable
    }
  }

  @override
  Future<void> createVault(Uint8List password) async {
    final path = await _dbPath;
    try {
      await rust.createVault(dbPath: path, masterPassword: password);
    } catch (e) {
      throw _mapError(e);
    } finally {
      _safeZero(password);
    }
  }

  @override
  Future<void> unlockVault(Uint8List password) async {
    final path = await _dbPath;
    try {
      await rust.unlockVault(dbPath: path, masterPassword: password);
      _isUnlocked = true;
      // Upgrade an existing v1 vault to the current format. Idempotent — a
      // no-op for v2 vaults. Best-effort: if migration fails the vault remains
      // v1 and usable, so it must not turn a successful unlock into an error.
      try {
        await rust.migrateVaultToV2(dbPath: path, masterPassword: password);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[VaultService] v1→v2 migration deferred: ${e.runtimeType}');
        }
      }
    } catch (e) {
      _isUnlocked = false;
      throw _mapError(e);
    } finally {
      _safeZero(password);
    }
  }

  @override
  Future<void> migrateVaultToV2(Uint8List masterPassword) async {
    final path = await _dbPath;
    try {
      await rust.migrateVaultToV2(dbPath: path, masterPassword: masterPassword);
    } catch (e) {
      throw _mapError(e);
    } finally {
      masterPassword.fillRange(0, masterPassword.length, 0);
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
      _safeZero(oldPassword);
      _safeZero(newPassword);
    }
  }

  @override
  Future<String> coreVersion() => rust.coreVersion();

  // ── Biometric unlock (Task 3) ────────────────────────────────────────────

  @override
  Future<bool> biometricSlotExists() async {
    await registerDbPath();
    return rust.biometricSlotExists();
  }

  @override
  Future<List<int>> enrollBiometricSlot(Uint8List masterPassword) async {
    await registerDbPath();
    try {
      return await rust.enrollBiometricSlot(masterPassword: masterPassword);
    } catch (e) {
      throw _mapError(e);
    } finally {
      _safeZero(masterPassword);
    }
  }

  @override
  Future<void> unlockWithBiometricSecret(Uint8List secret) async {
    await registerDbPath();
    try {
      await rust.unlockWithBiometricSecret(secret: secret);
      _isUnlocked = true;
    } catch (e) {
      _isUnlocked = false;
      throw _mapError(e);
    } finally {
      _safeZero(secret);
    }
  }

  @override
  Future<void> removeBiometricSlot() async {
    await registerDbPath();
    await rust.removeBiometricSlot();
  }

  @override
  Future<int> lastMasterUnlockTimestamp() async {
    await registerDbPath();
    try {
      return (await rust.lastMasterUnlockTimestamp()).toInt();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<bool> requiresMasterPassword() async {
    await registerDbPath();
    try {
      return await rust.requiresMasterPassword();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> saveBiometricMeta({
    required String keyAlias,
    required Uint8List gcmIv,
    required Uint8List wrappedSecret,
    required int enrolledAt,
    required String backing,
  }) async {
    await registerDbPath();
    await rust.saveBiometricMeta(
      keyAlias: keyAlias,
      gcmIv: gcmIv,
      wrappedSecret: wrappedSecret,
      enrolledAt: enrolledAt,
      backing: backing,
    );
  }

  @override
  Future<rust.BiometricMeta?> loadBiometricMeta() async {
    await registerDbPath();
    try {
      return await rust.loadBiometricMeta();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> clearBiometricMeta() async {
    await registerDbPath();
    await rust.clearBiometricMeta();
  }

  @override
  Future<int> reverificationIntervalDays() async {
    await registerDbPath();
    return rust.reverificationIntervalDays();
  }

  @override
  Future<void> setReverificationIntervalDays(int days) async {
    await registerDbPath();
    await rust.setReverificationIntervalDays(days: days);
  }

  @override
  Future<bool> pinFallbackEnabled() async {
    await registerDbPath();
    return rust.pinFallbackEnabled();
  }

  @override
  Future<void> setPinFallbackEnabled(bool enabled) async {
    await registerDbPath();
    await rust.setPinFallbackEnabled(enabled: enabled);
  }

  // ── Autofill (Task 4) ─────────────────────────────────────────────────────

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

  VaultError _mapError(Object e) {
    // FRB freezed errors produce camelCase toString() (e.g.
    // "NexxError.vaultNotFound()"), while runtimeType uses PascalCase
    // ("NexxError_VaultNotFound"). Match against both for robustness.
    final msg = e.toString().toLowerCase();
    final typeName = e.runtimeType.toString().toLowerCase();
    final combined = '$msg $typeName';
    if (combined.contains('vaultnotfound')) return const VaultNotFoundError();
    if (combined.contains('vaultalreadyexists')) {
      return const VaultAlreadyExistsError();
    }
    if (combined.contains('invalidmasterpassword')) {
      return const InvalidMasterPasswordError();
    }
    if (combined.contains('vaultlocked')) return const VaultLockedError();
    if (combined.contains('recordnotfound')) return const RecordNotFoundError();
    if (combined.contains('vaultintegrityerror')) {
      return VaultIntegrityError(e.toString());
    }
    if (combined.contains('unsupportedformatversion')) {
      return UnsupportedFormatVersionError(found: 0, supported: 1);
    }
    if (combined.contains('unsupportedcryptoprofile')) {
      return const UnsupportedCryptoProfileError(found: 0);
    }
    if (combined.contains('storageerror')) return StorageError(e.toString());
    if (combined.contains('cryptoerror')) return CryptoError(e.toString());
    if (kDebugMode) {
      debugPrint('[VaultService] Unmapped error type: ${e.runtimeType}');
    }
    return UnknownVaultError(e.runtimeType.toString());
  }
}
