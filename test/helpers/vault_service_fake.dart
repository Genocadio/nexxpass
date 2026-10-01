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

  // ── Biometric-adjacent fake state (Task 3) ───────────────────────────────

  bool hasBiometricSlot = false;
  int _masterUnlockAt = 0;
  bool forceRequireMaster = false;
  rust.BiometricMeta? _biometricMeta;
  int _reverifyIntervalDays = 14;
  bool _pinFallback = false;

  /// The stored `biometric_meta`, if enrolled.
  rust.BiometricMeta? get storedBiometricMeta => _biometricMeta;

  /// Simulates biometric unlock powering on once `unlockWithBiometricSecret`
  /// has been observed at least once on an enrolled slot.
  bool hasUnlockedViaBiometrics = false;

  /// Returns summaries of all records currently held by the fake vault.
  ///
  /// Mirrors the Rust `list_records` projection, including the two details a
  /// test would otherwise be misled by: an identity record reports `'identity'`
  /// rather than `'login'`, and its email (or name) stands in for the empty
  /// login `username`. A fake that disagreed with the core here would report
  /// "no duplicate written" for a capture the real vault has already refused
  /// to write.
  List<rust.RecordListItem> get storedSummaries => _records
      .map(
        (r) {
          final isIdentity = r.recordType == rust.RecordType.identity;
          final identity = r.identity;
          final subtitle = isIdentity
              ? (identity == null
                  ? ''
                  : (identity.email.isEmpty
                        ? identity.fullName
                        : identity.email))
              : r.username;
          return rust.RecordListItem(
            uuid: r.uuid,
            title: r.title,
            username: subtitle,
            updatedAt: r.updatedAt,
            recordType: _recordTypeName(r.recordType),
            cardBrand: r.card?.brand,
            // Same rule as the Rust projection: a non-empty key means the
            // record carries 2FA, whatever its type.
            hasTotp: (r.totpSecret ?? '').isNotEmpty,
          );
        },
      )
      .toList();

  static String _recordTypeName(rust.RecordType type) {
    if (type == rust.RecordType.card) return 'card';
    if (type == rust.RecordType.identity) return 'identity';
    if (type == rust.RecordType.authenticator) return 'authenticator';
    return 'login';
  }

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
    _masterUnlockAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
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
        totpSecret: record.totpSecret,
        tags: record.tags,
        createdAt: now,
        updatedAt: now,
        // A card or identity capture stored through the fake must keep its
        // type and its typed payload, or a test cannot tell "no duplicate
        // written" from "the collision was never recognised because the record
        // lost its type on the way in".
        recordType: record.recordType,
        card: record.card,
        identity: record.identity,
        uris: record.uris,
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

  @override
  Future<void> migrateVaultToV2(Uint8List masterPassword) async {
    // The fake models a vault that is already in the current format.
  }

  // ── Biometric-adjacent fake state (Task 3) ───────────────────────────────

  @override
  Future<void> registerDbPath() async {}

  @override
  Future<bool> biometricSlotExists() async => hasBiometricSlot;

  @override
  Future<List<int>> enrollBiometricSlot(Uint8List masterPassword) async {
    final input = String.fromCharCodes(masterPassword);
    if (input != _masterPassword) throw const InvalidMasterPasswordError();
    hasBiometricSlot = true;
    return List<int>.generate(32, (i) => 0x40 + i, growable: false);
  }

  @override
  Future<void> unlockWithBiometricSecret(Uint8List secret) async {
    if (!hasBiometricSlot) throw const InvalidMasterPasswordError();
    _isUnlocked = true;
    hasUnlockedViaBiometrics = true;
  }

  @override
  Future<void> removeBiometricSlot() async {
    hasBiometricSlot = false;
    _biometricMeta = null;
  }

  @override
  Future<int> lastMasterUnlockTimestamp() async => _masterUnlockAt;

  @override
  Future<bool> requiresMasterPassword() async {
    if (forceRequireMaster) return true;
    if (_masterUnlockAt <= 0) return true;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final intervalSecs = _reverifyIntervalDays * 86400;
    return now - _masterUnlockAt > intervalSecs;
  }

  @override
  Future<void> saveBiometricMeta({
    required String keyAlias,
    required Uint8List gcmIv,
    required Uint8List wrappedSecret,
    required int enrolledAt,
    required String backing,
  }) async {
    _biometricMeta = rust.BiometricMeta(
      keyAlias: keyAlias,
      gcmIv: gcmIv,
      wrappedSecret: wrappedSecret,
      enrolledAt: enrolledAt,
      backing: backing,
    );
    hasBiometricSlot = true;
  }

  @override
  Future<rust.BiometricMeta?> loadBiometricMeta() async => _biometricMeta;

  @override
  Future<void> clearBiometricMeta() async => _biometricMeta = null;

  @override
  Future<int> reverificationIntervalDays() async => _reverifyIntervalDays;

  @override
  Future<void> setReverificationIntervalDays(int days) async {
    _reverifyIntervalDays = days.clamp(7, 30);
  }

  @override
  Future<bool> pinFallbackEnabled() async => _pinFallback;

  @override
  Future<void> setPinFallbackEnabled(bool enabled) async {
    _pinFallback = enabled;
  }

  // ── Autofill (Task 4) ─────────────────────────────────────────────────────

  @override
  Future<List<rust.AutofillRecord>> fillRecordsForDomain(
    String domain,
    String package,
    String formKind,
  ) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final normalised = domain.isNotEmpty ? _normaliseDomain(domain) : '';
    final pkgLower = package.trim().toLowerCase();
    // The real matcher never offers a login on a card form or a card on a
    // login form; the fake keeps that contract so a test cannot pass here and
    // fail against Rust.
    final wantLogins = formKind != 'card';
    final wantCards = formKind == 'card' || formKind == 'any';
    return _records
        .where((r) {
          if (r.recordType == rust.RecordType.card ? !wantCards : !wantLogins) {
            return false;
          }
          // Domain match (browser).
          if (normalised.isNotEmpty && r.url != null) {
            final urlNorm = _normaliseDomain(r.url!);
            if (urlNorm == normalised || urlNorm.endsWith(".$normalised")) {
              return true;
            }
          }
          // Package match (native app).
          if (pkgLower.isNotEmpty) {
            final titleLower = r.title.toLowerCase();
            if (titleLower == pkgLower || titleLower.contains(pkgLower)) {
              return true;
            }
            if (r.notes != null &&
                r.notes!.toLowerCase().contains(pkgLower)) {
              return true;
            }
          }
          return false;
        })
        .map((r) => rust.AutofillRecord(
              uuid: r.uuid,
              title: r.title,
              username: r.username,
              url: r.url,
              // Ranking is computed by the Rust matcher; this fake only models
              // which records match, so a neutral score is enough.
              matchScore: 0,
              recordType: r.recordType == rust.RecordType.card ? 'card' : 'login',
              cardBrand: r.card?.brand,
            ))
        .toList();
  }

  @override
  Future<rust.CardSecrets> fillRecordCard(String uuid) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final idx = _records.indexWhere((r) => r.uuid == uuid);
    if (idx < 0) throw const RecordNotFoundError();
    final card = _records[idx].card;
    if (_records[idx].recordType != rust.RecordType.card || card == null) {
      throw const RecordNotFoundError();
    }
    return rust.CardSecrets(
      cardholderName: Uint8List.fromList(card.cardholderName.codeUnits),
      number: Uint8List.fromList(card.number.codeUnits),
      // Already zero-padded strings: the bridge hands the combined `MMYY` to
      // the native side, so the fake keeps that exact shape.
      expiryMonth: (card.expMonth ?? 0).toString().padLeft(2, '0'),
      expiryYear: (card.expYear ?? 0).toString(),
      code: Uint8List.fromList(card.code.codeUnits),
    );
  }

  @override
  Future<Map<String, List<int>>> fillRecordIdentity(String uuid) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final idx = _records.indexWhere((r) => r.uuid == uuid);
    if (idx < 0) throw const RecordNotFoundError();
    final identity = _records[idx].identity;
    if (_records[idx].recordType != rust.RecordType.identity || identity == null) {
      throw const RecordNotFoundError();
    }
    // Same shape as the Rust core: only the fields the record has, keyed by the
    // vault's own names, with `full_address` synthesised from the parts.
    final out = <String, List<int>>{};
    void put(String key, String value) {
      if (value.isNotEmpty) out[key] = value.codeUnits;
    }

    put('email', identity.email);
    put('prefix', identity.prefix);
    put('full_name', identity.fullName);
    put('given_name', identity.givenName);
    put('middle_name', identity.middleName);
    put('family_name', identity.familyName);
    put('street_address', identity.streetAddress);
    put('extended_address', identity.extendedAddress);
    put('locality', identity.locality);
    put('region', identity.region);
    put('country', identity.country);
    put('postal_code', identity.postalCode);
    put('phone', identity.phone);
    put('company', identity.company);
    put('ssn', identity.ssn);
    put('passport_number', identity.passportNumber);
    put('license_number', identity.licenseNumber);
    final full = identity.fullAddress.isNotEmpty
        ? identity.fullAddress
        : <String>[
            identity.streetAddress,
            identity.extendedAddress,
            identity.locality,
            identity.region,
            identity.postalCode,
            identity.country,
          ].where((p) => p.isNotEmpty).join('\n');
    put('full_address', full);
    return out;
  }

  @override
  Future<List<int>> fillRecordPassword(String uuid) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final idx = _records.indexWhere((r) => r.uuid == uuid);
    if (idx < 0) throw const RecordNotFoundError();
    return _records[idx].password.codeUnits;
  }

  String _normaliseDomain(String input) {
    var s = input.trim().toLowerCase();
    if (s.startsWith('https://')) s = s.substring(8);
    if (s.startsWith('http://')) s = s.substring(7);
    if (s.startsWith('www.')) s = s.substring(4);
    final slashIdx = s.indexOf('/');
    if (slashIdx >= 0) s = s.substring(0, slashIdx);
    return s;
  }
}
