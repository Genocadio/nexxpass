import 'dart:typed_data';
import 'package:nexxpass/core/errors/vault_errors.dart';
import 'package:nexxpass/core/rust/api/core.dart' as rust;
import 'package:nexxpass/services/vault_service.dart';

/// A fake vault service for widget and unit tests.
///
/// Simulates vault creation, unlock, record CRUD, and password operations
/// without the Rust bridge or platform plugins.
class FakeVaultService extends VaultService {
  FakeVaultService({
    this.hasVault = false,
    String unlockPassword = 'testpassword123',
  }) : _masterPassword = unlockPassword;

  String _masterPassword;
  bool hasVault;
  bool _isUnlocked = false;
  final List<rust.Record> _records = [];
  int _nextId = 1;

  /// Returns summaries of all records currently held by the fake vault.
  List<rust.RecordListItem> get storedSummaries => _records
      .map(
        (r) => rust.RecordListItem(
          uuid: r.uuid,
          title: r.title,
          username: r.username,
          updatedAt: r.updatedAt,
        ),
      )
      .toList();

  @override
  bool isUnlocked() => _isUnlocked;

  @override
  Future<bool> isUnlockedAsync() async => _isUnlocked;

  @override
  Future<bool> vaultExists() async => hasVault;

  @override
  Future<void> createVault(Uint8List password) async {
    hasVault = true;
    _records.clear();
    _nextId = 1;
  }

  @override
  Future<void> unlockVault(Uint8List password) async {
    final input = String.fromCharCodes(password);
    if (input != _masterPassword) throw const InvalidMasterPasswordError();
    _isUnlocked = true;
  }

  @override
  Future<void> lockVault() async {
    _isUnlocked = false;
    _records.clear();
  }

  @override
  Future<List<rust.RecordListItem>> listRecords() async => storedSummaries;

  @override
  Future<rust.Record> getRecord(String uuid) async {
    final idx = _records.indexWhere((r) => r.uuid == uuid);
    if (idx < 0) throw const RecordNotFoundError();
    return _records[idx];
  }

  @override
  Future<String> addRecord(rust.NewRecord record) async {
    final uuid = 'fake-uuid-${_nextId++}';
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _records.add(
      rust.Record(
        uuid: uuid,
        title: record.title,
        username: record.username,
        password: record.password,
        url: record.url,
        notes: record.notes,
        totpSecret: null,
        tags: record.tags,
        createdAt: now,
        updatedAt: now,
      ),
    );
    return uuid;
  }

  @override
  Future<void> updateRecord(rust.Record record) async {
    final idx = _records.indexWhere((r) => r.uuid == record.uuid);
    if (idx < 0) throw const RecordNotFoundError();
    _records[idx] = record;
  }

  @override
  Future<void> deleteRecord(String uuid) async {
    _records.removeWhere((r) => r.uuid == uuid);
  }

  @override
  Future<String> generatePassword(rust.PasswordGeneratorOptions opts) async =>
      'Generated-pw-${opts.length}';

  @override
  Future<rust.PasswordStrengthReport> estimateStrength(String password) async {
    if (password.length >= 12) {
      return const rust.PasswordStrengthReport(
        score: 4,
        crackTimeDisplay: 'centuries',
        feedback: null,
      );
    }
    return rust.PasswordStrengthReport(
      score: 1,
      crackTimeDisplay: 'minutes',
      feedback: 'Use a longer password',
    );
  }

  @override
  Future<void> changeMasterPassword({
    required Uint8List oldPassword,
    required Uint8List newPassword,
  }) async {
    final oldInput = String.fromCharCodes(oldPassword);
    if (oldInput != _masterPassword) throw const InvalidMasterPasswordError();
    _masterPassword = String.fromCharCodes(newPassword);
  }

  @override
  Future<String> coreVersion() async => 'NexxPass Rust Core 0.1.0';
}
