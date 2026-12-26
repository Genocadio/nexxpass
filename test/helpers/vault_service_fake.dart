import 'dart:convert';
import 'dart:typed_data';

import 'package:nexxpass/core/errors/vault_errors.dart';
import 'package:nexxpass/core/rust_api.dart' as rust;
import 'package:nexxpass/features/autofill/autofill_platform_service.dart';
import 'package:nexxpass/features/autofill/external_lock.dart';
import 'package:nexxpass/features/vault/providers/vault_provider.dart';
import 'package:nexxpass/services/totp_service.dart';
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

  /// How many times the local vault was wiped.
  int wipeCount = 0;

  @override
  Future<void> wipeLocalVault() async => wipeCount++;

  String _masterPassword;
  bool hasVault;
  bool _isUnlocked = false;
  int _lockEpoch = 1;
  int _policyTimeoutSec = 120;
  bool _policyLockOnScreenLock = true;
  final List<int> graceExtensionsMs = [];
  final List<rust.Record> _records = [];
  int _nextId = 1;

  @override
  Future<void> setLockPolicy({
    required int timeoutSeconds,
    required bool lockOnScreenLock,
  }) async {
    _policyTimeoutSec = timeoutSeconds;
    _policyLockOnScreenLock = lockOnScreenLock;
  }

  @override
  Future<bool> onDeviceLocked() async {
    final shouldLock =
        _policyTimeoutSec == -2 ||
        (_policyTimeoutSec >= 0 && _policyLockOnScreenLock);
    if (_isUnlocked && shouldLock) {
      _isUnlocked = false;
      _lockEpoch++;
    }
    return !_isUnlocked;
  }

  @override
  Future<int> lockEpoch() async => _lockEpoch;

  @override
  Future<void> extendGrace(int ms) async {
    if (_isUnlocked && ms > 0) {
      graceExtensionsMs.add(ms);
    }
  }

  /// Simulates Rust locking the vault externally (e.g. lazy deadline expiry or
  /// device screen lock) and notifies [ExternalLock.onLocked].
  void simulateExternalLock() {
    if (_isUnlocked) {
      _isUnlocked = false;
      _lockEpoch++;
    }
    handleRustVaultLocked();
  }

  @override
  void handleRustVaultLocked() {
    _isUnlocked = false;
    ExternalLock.onLocked?.call();
  }

  // ── Organization state (Task 6) ─────────────────────────────────────────

  final List<rust.Folder> _folders = [];
  int _nextFolderId = 1;
  final Map<String, String?> _folderByRecord = {};
  final Map<String, List<rust.AttachmentInfo>> _attachmentsByRecord = {};
  final Map<int, Uint8List> _attachmentBytes = {};
  int _nextAid = 1;
  final Map<String, int> _trashedAtByRecord = {};

  /// Folders the fake currently holds, flat.
  List<rust.Folder> get storedFolders => List.unmodifiable(_folders);

  /// Raw bytes behind an attachment id, for assertions.
  Uint8List? attachmentBytes(int aid) => _attachmentBytes[aid];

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
      .where((r) => !_trashedAtByRecord.containsKey(r.uuid))
      .map(_toListItem)
      .toList();

  /// The Recently Deleted projection: trashed records, newest first — the
  /// same order the Rust `list_trashed_records` returns.
  List<rust.RecordListItem> get storedTrashedSummaries =>
      _records
          .where((r) => _trashedAtByRecord.containsKey(r.uuid))
          .map(_toListItem)
          .toList()
        ..sort((a, b) => (b.trashedAt ?? 0).compareTo(a.trashedAt ?? 0));

  rust.RecordListItem _toListItem(rust.Record r) {
    final isIdentity = r.recordType == rust.RecordType.identity;
    final identity = r.identity;
    // A passkey's list subtitle is its user name, falling back to the RP id
    // when the site supplied none — the same projection the Rust list runs.
    final isPasskey = r.recordType == rust.RecordType.passkey;
    final subtitle = isIdentity
        ? (identity == null
              ? ''
              : (identity.email.isEmpty ? identity.fullName : identity.email))
        : isPasskey
        ? ((r.passkey?.userName ?? '').isNotEmpty
              ? r.passkey!.userName!
              : (r.passkey?.rpId ?? ''))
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
      favorite: r.favorite,
      archived: r.archived,
      // Same site/tags/notes projection the real list returns, so a
      // search test tests the real filter rather than a stub.
      primaryUri: r.url ?? _firstWebUri(r.uris),
      tags: r.passkey != null && !r.tags.contains('passkey')
          ? [...r.tags, 'passkey']
          : r.tags,
      notes: r.notes,
      folderUuid: _folderByRecord[r.uuid],
      attachmentCount: (_attachmentsByRecord[r.uuid] ?? const []).length,
      trashedAt: _trashedAtByRecord[r.uuid],
    );
  }

  /// The stored record as the bridge would return it: base fields plus the
  /// organization state the fake tracks separately (folder, attachments,
  /// trash), exactly the fields the real `get_record` decrypts.
  rust.Record _withOrg(rust.Record r) => rust.Record(
    uuid: r.uuid,
    title: r.title,
    username: r.username,
    password: r.password,
    url: r.url,
    notes: r.notes,
    totpSecret: r.totpSecret,
    tags: r.tags,
    createdAt: r.createdAt,
    updatedAt: r.updatedAt,
    recordType: r.recordType,
    login: r.login,
    secureNote: r.secureNote,
    card: r.card,
    identity: r.identity,
    sshKey: r.sshKey,
    wifi: r.wifi,
    database: r.database,
    apiCredential: r.apiCredential,
    environment: r.environment,
    passkey: r.passkey,
    customFields: r.customFields,
    securityQuestions: r.securityQuestions,
    passwordHistory: r.passwordHistory,
    linkedRecords: r.linkedRecords,
    // Rust derives the flag on every write (`favorite || tags.contains("fav")`),
    // so the fake derives it here too — the stored value and the list
    // projection can never disagree with the tags the UI actually reads.
    favorite: r.favorite || r.tags.contains(_favoriteTag),
    archived: r.archived,
    uris: r.uris,
    folderUuid: _folderByRecord[r.uuid],
    attachments: List<rust.AttachmentInfo>.unmodifiable(
      _attachmentsByRecord[r.uuid] ?? const <rust.AttachmentInfo>[],
    ),
    trashedAt: _trashedAtByRecord[r.uuid],
  );

  /// The reserved star tag, mirroring Rust's `FAVORITE_TAG`.
  static const String _favoriteTag = 'fav';

  /// Mirrors Rust's `validate_record_payload`: a typed payload must match the
  /// record type *exactly*, so a write whose payload went missing is refused
  /// here for the same reason — and with the same message shape — the real
  /// vault refuses it.
  ///
  /// This is what makes the fake faithful rather than forgiving. Without it a
  /// test could "successfully" save a record the Rust core would reject, so a
  /// payload-dropping bug (starring used to wipe passkeys and Wi-Fi details)
  /// would look like a green test instead of a loud failure.
  void _validateLikeRust(rust.Record r) {
    // A login-shaped record always carries a login payload — Rust defaults an
    // absent one rather than rejecting the write, so the presence rule here
    // is just "is this record login-shaped".
    final hasLogin =
        r.recordType == rust.RecordType.login ||
        r.recordType == rust.RecordType.authenticator;

    final present = <String>[
      if (hasLogin) 'login',
      if (r.secureNote != null) 'secure_note',
      if (r.card != null) 'card',
      if (r.identity != null) 'identity',
      if (r.sshKey != null) 'ssh_key',
      if (r.wifi != null) 'wifi',
      if (r.database != null) 'database',
      if (r.apiCredential != null) 'api_credential',
      if (r.environment != null) 'environment',
    ];
    final payloadCount = present.length;

    // A passkey may ride alongside a login or stand alone on a passkey record
    // — nowhere else.
    if (r.passkey != null &&
        r.recordType != rust.RecordType.login &&
        r.recordType != rust.RecordType.passkey) {
      throw InvalidRecordError(
        'passkey payload is only allowed on login or passkey records '
        '(type=${r.recordType}, title=${r.title})',
      );
    }

    final expected = switch (r.recordType) {
      rust.RecordType.login ||
      rust.RecordType.authenticator => hasLogin && payloadCount == 1,
      rust.RecordType.passkey => r.passkey != null && payloadCount == 0,
      rust.RecordType.secureNote => r.secureNote != null && payloadCount == 1,
      rust.RecordType.card => r.card != null && payloadCount == 1,
      rust.RecordType.identity =>
        r.identity != null &&
            (payloadCount == 1 || (r.card != null && payloadCount == 2)),
      rust.RecordType.sshKey => r.sshKey != null && payloadCount == 1,
      rust.RecordType.wifi => r.wifi != null && payloadCount == 1,
      rust.RecordType.database => r.database != null && payloadCount == 1,
      rust.RecordType.apiCredential =>
        r.apiCredential != null && payloadCount == 1,
      rust.RecordType.environment => r.environment != null && payloadCount == 1,
    };
    if (expected) return;
    throw InvalidRecordError(
      'record type must have exactly its matching typed payload '
      '(type=${r.recordType}, payload_count=$payloadCount, '
      'present=[${present.join(',')}], title=${r.title})',
    );
  }

  /// The first non-`androidapp://` URI — the Rust projection's fallback when
  /// a record has no primary URL.
  static String? _firstWebUri(List<rust.RecordUri> uris) {
    for (final uri in uris) {
      if (!uri.uri.startsWith('androidapp://')) return uri.uri;
    }
    return null;
  }

  static String _recordTypeName(rust.RecordType type) {
    if (type == rust.RecordType.card) return 'card';
    if (type == rust.RecordType.identity) return 'identity';
    if (type == rust.RecordType.authenticator) return 'authenticator';
    if (type == rust.RecordType.passkey) return 'passkey';
    if (type == rust.RecordType.environment) return 'environment';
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
    _masterPassword = String.fromCharCodes(password);
    _records.clear();
    _nextId = 1;
  }

  @override
  Future<void> unlockVault(
    Uint8List password, {
    Uint8List? fallbackPassword,
  }) async {
    // Ordering matters and is asserted in tests: an open backoff window refuses
    // the attempt before the password is even looked at.
    if (throttleRetryAfterSecs > 0) {
      throw UnlockThrottledError(retryAfterSecs: throttleRetryAfterSecs);
    }
    String input;
    try {
      input = utf8.decode(password);
    } catch (_) {
      input = String.fromCharCodes(password);
    }
    if (input != _masterPassword) {
      if (fallbackPassword != null) {
        String fallbackInput;
        try {
          fallbackInput = utf8.decode(fallbackPassword);
        } catch (_) {
          fallbackInput = String.fromCharCodes(fallbackPassword);
        }
        if (fallbackInput == _masterPassword) {
          input = fallbackInput;
        } else {
          throw const InvalidMasterPasswordError();
        }
      } else {
        throw const InvalidMasterPasswordError();
      }
    }
    _isUnlocked = true;
    throttleFailedAttempts = 0;
    _masterUnlockAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  }

  @override
  Future<void> lockVault() async {
    // The real vault keeps records in its encrypted store across a lock;
    // only the in-memory session goes away. Clearing here would erase a
    // test's seeded records on every lock/unlock cycle.
    _isUnlocked = false;
  }

  @override
  Future<List<rust.RecordListItem>> listRecords() async => storedSummaries;

  // ── Usage (mirrors vault/usage.rs closely enough for ordering tests) ─────

  /// Every `recordUsage` call, in order: (uuid, host).
  final List<(String, String?)> usageCalls = [];

  /// The stored usage book. Tests may seed it directly.
  final Map<String, rust.RecordUsage> usageBook = {};

  @override
  Future<void> recordUsage(String uuid, {String? host}) async {
    if (!_isUnlocked) throw const VaultLockedError();
    usageCalls.add((uuid, host));
    final prev = usageBook[uuid];
    usageBook[uuid] = rust.RecordUsage(
      uuid: uuid,
      lastUsedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      lastHost: (host == null || host.isEmpty) ? (prev?.lastHost ?? '') : host,
      useCount: (prev?.useCount ?? 0) + 1,
      score: (prev?.score ?? 0) + 1,
    );
  }

  @override
  Future<List<rust.RecordUsage>> listUsage() async {
    if (!_isUnlocked) throw const VaultLockedError();
    return usageBook.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
  }

  @override
  Future<int> pruneUsage(List<String> liveUuids) async {
    final live = liveUuids.toSet();
    final before = usageBook.length;
    usageBook.removeWhere((id, _) => !live.contains(id));
    return before - usageBook.length;
  }

  @override
  Future<void> clearUsage() async => usageBook.clear();

  @override
  Future<rust.Record> getRecord(String uuid) async {
    final idx = _records.indexWhere((r) => r.uuid == uuid);
    if (idx < 0) throw const RecordNotFoundError();
    return _withOrg(_records[idx]);
  }

  @override
  Future<String> addRecord(rust.NewRecord record) async {
    // The Rust core rejects a record filed under a folder the vault does not
    // hold; a fake that silently accepted it would let a test pass on a
    // dangling folder the real app refuses to write.
    if (record.folderUuid != null &&
        !_folders.any((f) => f.uuid == record.folderUuid)) {
      throw const FolderNotFoundError();
    }
    final uuid = 'fake-uuid-${_nextId++}';
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final stored = rust.Record(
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
      login: record.login,
      secureNote: record.secureNote,
      card: record.card,
      identity: record.identity,
      sshKey: record.sshKey,
      wifi: record.wifi,
      database: record.database,
      apiCredential: record.apiCredential,
      environment: record.environment,
      passkey: record.passkey,
      customFields: record.customFields,
      securityQuestions: record.securityQuestions,
      passwordHistory: record.passwordHistory,
      linkedRecords: record.linkedRecords,
      uris: record.uris,
      folderUuid: record.folderUuid,
      attachments: const [],
      trashedAt: null,
      // Rust derives the flag on every write rather than trusting it:
      // `favorite || tags.contains("fav")`, so the flag and the tag the UI
      // reads cannot drift apart.
      favorite: record.favorite || record.tags.contains(_favoriteTag),
      archived: record.archived,
    );
    _validateLikeRust(stored);
    _records.add(stored);
    if (record.folderUuid != null) {
      _folderByRecord[uuid] = record.folderUuid;
    }
    return uuid;
  }

  /// Test-only: insert a fully-formed record.
  ///
  /// The production add path builds from [rust.NewRecord], which carries no
  /// `passkey` payload, so seeding a credential for edit/detail tests needs
  /// the stored shape directly.
  Future<void> seedRecord(rust.Record record) async {
    if (record.folderUuid != null) {
      if (!_folders.any((f) => f.uuid == record.folderUuid)) {
        throw const FolderNotFoundError();
      }
      _folderByRecord[record.uuid] = record.folderUuid;
    }
    _records.add(_withOrg(record));
  }

  @override
  Future<void> updateRecord(rust.Record record) async {
    final idx = _records.indexWhere((r) => r.uuid == record.uuid);
    if (idx < 0) throw const RecordNotFoundError();
    // Rust validates before it writes, so a payload the real core would
    // refuse never reaches the store here either.
    _validateLikeRust(record);
    // Same rule as addRecord: a folder the vault does not hold cannot take
    // the record (Rust returns FolderNotFound).
    if (record.folderUuid != null &&
        !_folders.any((f) => f.uuid == record.folderUuid)) {
      throw const FolderNotFoundError();
    }
    // Folder membership follows the edited record (an editor can move a
    // record into another folder), and attachment refs are taken from the
    // record only when it carries them, mirroring the Rust update path.
    if (record.folderUuid != null) {
      _folderByRecord[record.uuid] = record.folderUuid;
    } else {
      _folderByRecord.remove(record.uuid);
    }
    if (record.attachments.isNotEmpty) {
      _attachmentsByRecord[record.uuid] = List.of(record.attachments);
    }
    // Rust writes *exactly* what it is handed and never merges with the
    // stored row, so `record` replaces the stored one wholesale — a caller
    // that rebuilt a record and forgot a field has that field destroyed here
    // exactly as it would be in the real vault. The fake must be equally
    // unforgiving, or a payload-dropping bug tests green.
    _records[idx] = _withOrg(record);
  }

  @override
  Future<void> updateRecordTags(String uuid, List<String> tags) async {
    final idx = _records.indexWhere((r) => r.uuid == uuid);
    if (idx < 0) throw const RecordNotFoundError();
    // The narrow write Rust exposes for a star: reload, replace the tags,
    // re-derive `favorite`, carry everything else over verbatim. It goes
    // through the same [withTags] helper the screen paints with, so the
    // helper's completeness is exercised by every starring test.
    final updated = withTags(_records[idx], tags);
    _validateLikeRust(updated);
    _records[idx] = updated;
  }

  @override
  Future<void> deleteRecord(String uuid) async {
    _records.removeWhere((r) => r.uuid == uuid);
    usageBook.remove(uuid);
    _folderByRecord.remove(uuid);
    _attachmentsByRecord.remove(uuid);
    _trashedAtByRecord.remove(uuid);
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
  Future<rust.PasswordHealth> passwordHealth() async {
    if (!_isUnlocked) throw const VaultLockedError();
    var total = 0;
    var empty = 0;
    var noTwoFactor = 0;
    final scoreCounts = Int32List(5);
    final items = <rust.PasswordHealthItem>[];
    final byPassword = <String, List<int>>{};

    for (final r in _records) {
      if (r.recordType != rust.RecordType.login) continue;
      final hasTwoFactor = (r.totpSecret ?? '').isNotEmpty;
      if (!hasTwoFactor) noTwoFactor++;
      if (r.password.isEmpty) {
        empty++;
        continue;
      }
      total++;
      // Same threshold the fake's strength meter reports as weak.
      final score = r.password.length >= 12 ? 4 : 1;
      scoreCounts[score]++;
      items.add(
        rust.PasswordHealthItem(
          uuid: r.uuid,
          title: r.title,
          username: r.username,
          score: score,
          crackTime: score <= 1 ? 'minutes' : 'centuries',
          hasTwoFactor: hasTwoFactor,
        ),
      );
      byPassword.putIfAbsent(r.password, () => []).add(items.length - 1);
    }

    final weak = items.where((i) => i.score <= 1).toList()
      ..sort((a, b) {
        final byScore = a.score.compareTo(b.score);
        return byScore != 0 ? byScore : a.title.compareTo(b.title);
      });
    final reused = byPassword.values
        .where((idxs) => idxs.length > 1)
        .map(
          (idxs) => rust.PasswordReuseGroup(
            items: idxs.map((i) => items[i]).toList(),
          ),
        )
        .toList();

    return rust.PasswordHealth(
      total: total,
      empty: empty,
      scoreCounts: scoreCounts,
      weak: weak,
      reused: reused,
      reusedCount: reused.fold(0, (sum, g) => sum + g.items.length),
      noTwoFactor: noTwoFactor,
    );
  }

  @override
  Future<void> changeMasterPassword({
    required Uint8List oldPassword,
    required Uint8List newPassword,
    Uint8List? fallbackOldPassword,
  }) async {
    String oldInput;
    try {
      oldInput = utf8.decode(oldPassword);
    } catch (_) {
      oldInput = String.fromCharCodes(oldPassword);
    }
    if (oldInput != _masterPassword) {
      if (fallbackOldPassword != null) {
        String fallbackInput;
        try {
          fallbackInput = utf8.decode(fallbackOldPassword);
        } catch (_) {
          fallbackInput = String.fromCharCodes(fallbackOldPassword);
        }
        if (fallbackInput == _masterPassword) {
          oldInput = fallbackInput;
        } else {
          throw const InvalidMasterPasswordError();
        }
      } else {
        throw const InvalidMasterPasswordError();
      }
    }
    try {
      _masterPassword = utf8.decode(newPassword);
    } catch (_) {
      _masterPassword = String.fromCharCodes(newPassword);
    }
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

  // ── Unlock-attempt throttling ─────────────────────────────────────────────

  /// Mirrors the Rust defaults (`vault::throttle`).
  int _throttleFreeAttempts = 3;
  int _throttleBaseDelaySecs = 1;
  int _throttleMaxDelaySecs = 300;

  /// Consecutive failures the fake reports from [unlockThrottleState].
  int throttleFailedAttempts = 0;

  /// Remaining lockout, in seconds. When > 0, [unlockVault] throws
  /// [UnlockThrottledError] *before* checking the password — the same ordering
  /// as the Rust core, so a test cannot accidentally assert the wrong one.
  int throttleRetryAfterSecs = 0;

  /// The last policy passed to [setUnlockPolicy], for assertions.
  rust.UnlockPolicyConfig? lastSetUnlockPolicy;

  @override
  Future<rust.UnlockPolicyConfig> unlockPolicy() async =>
      rust.UnlockPolicyConfig(
        freeAttempts: _throttleFreeAttempts,
        baseDelaySecs: _throttleBaseDelaySecs,
        maxDelaySecs: _throttleMaxDelaySecs,
      );

  @override
  Future<void> setUnlockPolicy(rust.UnlockPolicyConfig policy) async {
    // Mirrors the Rust gate: weakening the throttle requires an unlocked vault.
    if (!_isUnlocked) throw const VaultLockedError();
    lastSetUnlockPolicy = policy;
    _throttleFreeAttempts = policy.freeAttempts.clamp(0, 64);
    _throttleMaxDelaySecs = policy.maxDelaySecs.clamp(1, 86400);
    _throttleBaseDelaySecs = policy.baseDelaySecs < 1
        ? 1
        : (policy.baseDelaySecs > _throttleMaxDelaySecs
              ? _throttleMaxDelaySecs
              : policy.baseDelaySecs);
  }

  @override
  Future<rust.UnlockThrottleState> unlockThrottleState() async =>
      rust.UnlockThrottleState(
        failedAttempts: throttleFailedAttempts,
        lockedUntil: throttleRetryAfterSecs > 0 ? 1 : 0,
        retryAfterSecs: throttleRetryAfterSecs,
        freeAttemptsRemaining: (_throttleFreeAttempts - throttleFailedAttempts)
            .clamp(0, 64),
        policy: await unlockPolicy(),
      );

  // ── Autofill (Task 4) ─────────────────────────────────────────────────────

  /// The last request [fillRecordsForRequest] received, for bridge tests.
  ({String domain, String package, String formKind, String scheme})?
  lastFillRequest;

  @override
  Future<List<rust.AutofillRecord>> fillRecordsForRequest(
    String domain,
    String package,
    String formKind,
    String scheme,
  ) async {
    lastFillRequest = (
      domain: domain,
      package: package,
      formKind: formKind,
      scheme: scheme,
    );
    // Mirror of vault/autofill_match.rs: unknown kinds read as login, and an
    // https record is never offered to an http page.
    final kind = switch (formKind.trim().toLowerCase()) {
      'card' || 'identity' || 'any' => formKind.trim().toLowerCase(),
      _ => 'login',
    };
    final matches = await fillRecordsForDomain(domain, package, kind);
    if (scheme.trim().toLowerCase() != 'http') return matches;
    return matches
        .where(
          (r) => !(r.url ?? '').trim().toLowerCase().startsWith('https://'),
        )
        .toList();
  }

  @override
  Future<List<rust.AutofillRecord>> fillRecordsForDomain(
    String domain,
    String package,
    String formKind,
  ) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final normalised = domain.isNotEmpty ? _normaliseDomain(domain) : '';
    final pkgLower = package.trim().toLowerCase();
    // The real matcher (FormKind::accepts) offers logins, cards and
    // identities only, each on its own kind of form; the fake keeps that
    // contract so a test cannot pass here and fail against Rust.
    final any = formKind == 'any';
    bool accepts(rust.RecordType t) => switch (t) {
      rust.RecordType.login => any || formKind == 'login',
      rust.RecordType.card => any || formKind == 'card',
      rust.RecordType.identity => any || formKind == 'identity',
      _ => false,
    };
    return _records
        .where((r) {
          if (!accepts(r.recordType)) return false;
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
            if (r.notes != null && r.notes!.toLowerCase().contains(pkgLower)) {
              return true;
            }
          }
          return false;
        })
        .map(
          (r) => rust.AutofillRecord(
            uuid: r.uuid,
            title: r.title,
            username: r.username,
            url: r.url,
            // Ranking is computed by the Rust matcher; this fake only models
            // which records match, so a neutral score is enough.
            matchScore: 0,
            recordType: r.recordType == rust.RecordType.card ? 'card' : 'login',
            cardBrand: r.card?.brand,
            favorite: r.tags.contains('fav'),
          ),
        )
        // With every score neutral, the fake reproduces Rust's tie-break:
        // the starred entry is offered first.
        .toList()
      ..sort((a, b) {
        if (a.matchScore != b.matchScore) {
          return b.matchScore.compareTo(a.matchScore);
        }
        final byFav = (b.favorite ? 1 : 0).compareTo(a.favorite ? 1 : 0);
        return byFav != 0 ? byFav : a.title.compareTo(b.title);
      });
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
    if (_records[idx].recordType != rust.RecordType.identity ||
        identity == null) {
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

  /// Optional hook for tests to override the behavior of [importVaultRecords].
  Future<rust.ImportResult> Function(
    List<int> payload,
    rust.ImportFormat format,
  )?
  onImportVaultRecords;

  /// Optional hook for tests to override the behavior of [scanImport].
  ///
  /// Lets a test hand back duplicates without building a real export.
  Future<rust.ImportScan> Function(List<int> payload, rust.ImportFormat format)?
  onScanImport;

  /// Optional hook for tests to override the behavior of [applyImport].
  Future<rust.ImportResult> Function(
    List<int> payload,
    rust.ImportFormat format,
    List<rust.ImportPlanEntry> plan,
  )?
  onApplyImport;

  /// The destination the most recent [applyImport] was handed, whether or not
  /// a test overrode the hook — lets a test assert "which folder?".
  String? lastAppliedFolderUuid;

  /// Whether that import kept the export's own grouping. The fake has no
  /// export folders to create, so this only records the decision.
  bool lastKeptExportFolders = true;

  void _addDummyImportedRecord({String? folderUuid}) {
    final id = _nextId++;
    _records.add(
      rust.Record(
        uuid: 'imported-$id',
        title: 'Imported Entry $id',
        recordType: rust.RecordType.login,
        username: 'imported_user@example.com',
        password: 'password123',
        url: 'https://example.com',
        notes: 'Imported via test fake',
        createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        tags: const ['imported'],
        uris: const [],
        totpSecret: null,
        card: null,
        identity: null,
        attachments: const [],
        folderUuid: folderUuid,
      ),
    );
  }

  @override
  Future<rust.ImportResult> importVaultRecords({
    required List<int> payload,
    rust.ImportFormat format = rust.ImportFormat.autoDetect,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (onImportVaultRecords != null) {
      return await onImportVaultRecords!(payload, format);
    }
    if (payload.isEmpty) {
      return const rust.ImportResult(
        totalFound: 0,
        importedCount: 0,
        mergedCount: 0,
        skippedCount: 0,
        errors: [],
      );
    }
    // Default mock behavior: add a dummy imported record
    _addDummyImportedRecord();
    return const rust.ImportResult(
      totalFound: 1,
      importedCount: 1,
      mergedCount: 0,
      skippedCount: 0,
      errors: [],
    );
  }

  @override
  Future<rust.ImportScan> scanImport({
    required List<int> payload,
    rust.ImportFormat format = rust.ImportFormat.autoDetect,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (onScanImport != null) {
      return await onScanImport!(payload, format);
    }
    // The default fake behaves like a fresh vault: nothing is a duplicate yet.
    if (payload.isEmpty) {
      return const rust.ImportScan(
        format: 'AutoDetect',
        totalFound: 0,
        duplicateCount: 0,
        candidates: [],
        folderNames: [],
      );
    }
    return const rust.ImportScan(
      format: 'AutoDetect',
      totalFound: 1,
      duplicateCount: 0,
      candidates: [
        rust.ImportCandidate(
          index: 0,
          title: 'Imported Entry 1',
          username: 'imported_user@example.com',
          url: 'https://example.com',
          recordType: 'login',
        ),
      ],
      folderNames: [],
    );
  }

  @override
  Future<rust.ImportResult> applyImport({
    required List<int> payload,
    rust.ImportFormat format = rust.ImportFormat.autoDetect,
    required List<rust.ImportPlanEntry> plan,
    String? folderUuid,
    bool groupByExportFolder = true,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    // Rust ignores a destination the vault does not hold rather than failing
    // the batch; mirror that so tests cannot pass on a dangling folder.
    final destination =
        (folderUuid != null && _folders.any((f) => f.uuid == folderUuid))
        ? folderUuid
        : null;
    lastAppliedFolderUuid = destination;
    lastKeptExportFolders = groupByExportFolder;
    if (onApplyImport != null) {
      return await onApplyImport!(payload, format, plan);
    }
    if (payload.isEmpty) {
      return const rust.ImportResult(
        totalFound: 0,
        importedCount: 0,
        mergedCount: 0,
        skippedCount: 0,
        errors: [],
      );
    }
    var totalFound = 0;
    var imported = 0;
    var merged = 0;
    var skipped = 0;
    for (final entry in plan) {
      totalFound++;
      switch (entry.action) {
        case rust.ImportAction.insert:
          _addDummyImportedRecord(folderUuid: destination);
          imported++;
        case rust.ImportAction.merge:
          merged++;
        case rust.ImportAction.skip:
          skipped++;
      }
    }
    return rust.ImportResult(
      totalFound: totalFound,
      importedCount: imported,
      mergedCount: merged,
      skippedCount: skipped,
      errors: const [],
    );
  }

  // ── Organization: folders, attachments, trash (Task 6) ─────────────────

  @override
  Future<List<rust.Folder>> listFolders() async {
    if (!_isUnlocked) throw const VaultLockedError();
    return List.of(_folders);
  }

  @override
  Future<String> addFolder({required String name, String? parentUuid}) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (name.trim().isEmpty) {
      throw const StorageError('Folder name cannot be empty');
    }
    if (parentUuid != null && !_folders.any((f) => f.uuid == parentUuid)) {
      throw const FolderNotFoundError();
    }
    final uuid = 'folder-${_nextFolderId++}';
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _folders.add(
      rust.Folder(
        uuid: uuid,
        name: name.trim(),
        favorite: false,
        parentUuid: parentUuid,
        createdAt: now,
        updatedAt: now,
      ),
    );
    return uuid;
  }

  @override
  Future<void> upsertFolder({
    required String uuid,
    required String name,
    String? parentUuid,
    bool favorite = false,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (name.trim().isEmpty) {
      throw const StorageError('Folder name cannot be empty');
    }
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final idx = _folders.indexWhere((f) => f.uuid == uuid);
    if (idx >= 0) {
      final old = _folders[idx];
      _folders[idx] = rust.Folder(
        uuid: uuid,
        name: name.trim(),
        favorite: favorite,
        parentUuid: parentUuid,
        createdAt: old.createdAt,
        updatedAt: now,
      );
    } else {
      _folders.add(
        rust.Folder(
          uuid: uuid,
          name: name.trim(),
          favorite: favorite,
          parentUuid: parentUuid,
          createdAt: now,
          updatedAt: now,
        ),
      );
    }
  }

  @override
  Future<void> updateFolder({
    required String uuid,
    required String name,
    String? parentUuid,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final idx = _folders.indexWhere((f) => f.uuid == uuid);
    if (idx < 0) throw const FolderNotFoundError();
    if (name.trim().isEmpty) {
      throw const StorageError('Folder name cannot be empty');
    }

    // Walk up from the proposed parent: reaching this folder means a cycle.
    var cursor = parentUuid;
    var hops = 0;
    while (cursor != null && hops <= _folders.length) {
      if (cursor == uuid) throw const FolderCycleError();
      final current = cursor;
      final matches = _folders.where((f) => f.uuid == current);
      cursor = matches.isEmpty ? null : matches.first.parentUuid;
      hops++;
    }
    final old = _folders[idx];
    _folders[idx] = rust.Folder(
      uuid: uuid,
      name: name.trim(),
      favorite: old.favorite,
      parentUuid: parentUuid,
      createdAt: old.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
  }

  @override
  Future<void> setFolderFavorite({
    required String uuid,
    required bool favorite,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (!_folders.any((f) => f.uuid == uuid)) {
      throw const FolderNotFoundError();
    }
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // The star marks the default folder, so at most one carries it: setting
    // it clears the rest, exactly like the Rust implementation.
    for (var i = 0; i < _folders.length; i++) {
      final f = _folders[i];
      final next = f.uuid == uuid ? favorite : (favorite ? false : f.favorite);
      if (next == f.favorite) continue;
      _folders[i] = rust.Folder(
        uuid: f.uuid,
        name: f.name,
        favorite: next,
        parentUuid: f.parentUuid,
        createdAt: f.createdAt,
        updatedAt: now,
      );
    }
  }

  @override
  Future<void> deleteFolder(String uuid) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final idx = _folders.indexWhere((f) => f.uuid == uuid);
    if (idx < 0) throw const FolderNotFoundError();
    // The folder and every descendant are removed; records anywhere in the
    // subtree go to the trash, exactly like the Rust implementation.
    final subtree = <String>{uuid};
    var grew = true;
    while (grew) {
      grew = false;
      for (final f in _folders) {
        if (f.parentUuid != null &&
            subtree.contains(f.parentUuid) &&
            !subtree.contains(f.uuid)) {
          subtree.add(f.uuid);
          grew = true;
        }
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (final entry in _folderByRecord.entries.toList()) {
      if (subtree.contains(entry.value)) {
        _trashedAtByRecord[entry.key] ??= now;
        _folderByRecord.remove(entry.key);
      }
    }
    _folders.removeWhere((f) => subtree.contains(f.uuid));
  }

  @override
  Future<rust.AttachmentInfo> addAttachment({
    required String uuid,
    required String filename,
    required String mime,
    required List<int> data,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (!_records.any((r) => r.uuid == uuid)) {
      throw const RecordNotFoundError();
    }
    if (data.isEmpty) throw const StorageError('Attachment is empty');
    const limit = 10 * 1024 * 1024;
    if (data.length > limit) {
      throw const AttachmentTooLargeError(limit: limit);
    }
    final aid = _nextAid++;
    final name = filename.split(RegExp(r'[/\\]')).last.trim();
    final info = rust.AttachmentInfo(
      aid: aid,
      filename: name.isEmpty ? 'attachment' : name,
      mime: mime.trim().isEmpty ? 'application/octet-stream' : mime.trim(),
      size: data.length,
      createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    _attachmentBytes[aid] = Uint8List.fromList(data);
    _attachmentsByRecord.putIfAbsent(uuid, () => []).add(info);
    return info;
  }

  @override
  Future<List<rust.AttachmentInfo>> listAttachments(String uuid) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (!_records.any((r) => r.uuid == uuid)) {
      throw const RecordNotFoundError();
    }
    return List.of(_attachmentsByRecord[uuid] ?? const []);
  }

  @override
  Future<Uint8List> readAttachment({
    required String uuid,
    required int aid,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final refs = _attachmentsByRecord[uuid] ?? const <rust.AttachmentInfo>[];
    if (!refs.any((a) => a.aid == aid) || !_attachmentBytes.containsKey(aid)) {
      throw const AttachmentNotFoundError();
    }
    return Uint8List.fromList(_attachmentBytes[aid]!);
  }

  @override
  Future<void> deleteAttachment({
    required String uuid,
    required int aid,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final refs = _attachmentsByRecord[uuid];
    if (refs == null || !refs.any((a) => a.aid == aid)) {
      throw const AttachmentNotFoundError();
    }
    refs.removeWhere((a) => a.aid == aid);
    _attachmentBytes.remove(aid);
  }

  @override
  Future<void> trashRecord(String uuid) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (!_records.any((r) => r.uuid == uuid)) {
      throw const RecordNotFoundError();
    }
    _trashedAtByRecord[uuid] = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  }

  /// When set, the next [restoreRecord] throws it (once).
  VaultError? restoreRecordError;

  @override
  Future<void> restoreRecord(String uuid) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final error = restoreRecordError;
    if (error != null) {
      restoreRecordError = null;
      throw error;
    }
    _trashedAtByRecord.remove(uuid);
    // A record trashed by a folder deletion has no folder left; restore
    // re-files it into the first live folder, like the Rust side.
    final current = _folderByRecord[uuid];
    final alive = current != null && _folders.any((f) => f.uuid == current);
    if (!alive) {
      final folders = _folders.toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
      if (folders.isNotEmpty) {
        _folderByRecord[uuid] = folders.first.uuid;
      } else {
        _folderByRecord.remove(uuid);
      }
    }
  }

  @override
  Future<List<rust.RecordListItem>> listTrashedRecords() async {
    if (!_isUnlocked) throw const VaultLockedError();
    return storedTrashedSummaries;
  }

  @override
  Future<void> purgeRecord(String uuid) async {
    if (!_isUnlocked) throw const VaultLockedError();
    await deleteRecord(uuid);
  }

  @override
  Future<int> purgeExpiredTrash() async {
    if (!_isUnlocked) throw const VaultLockedError();
    // The fake never ages records, so nothing is ever past the window.
    return 0;
  }

  @override
  Future<List<rust.ExpiringItem>> expiringRecords(int daysAhead) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final out = <rust.ExpiringItem>[];
    for (final r in _records) {
      if (_trashedAtByRecord.containsKey(r.uuid)) continue;
      final card = r.card;
      if (card?.expMonth != null && card?.expYear != null) {
        // Last day of the expiry month, treated as the expiry instant.
        final end = DateTime.utc(
          card!.expYear!.toInt(),
          card.expMonth!.toInt() + 1,
          0,
        );
        final daysLeft = (end.millisecondsSinceEpoch ~/ 1000 - now) ~/ 86400;
        if (daysLeft <= daysAhead) {
          out.add(
            rust.ExpiringItem(
              uuid: r.uuid,
              title: r.title,
              kind: 'card',
              field: 'expiry',
              expiresOn: end.toIso8601String().split('T').first,
              daysLeft: daysLeft,
            ),
          );
        }
      }
      final passport = r.identity?.passportExpiryDate ?? '';
      final licence = r.identity?.licenseExpiryDate ?? '';
      for (final (kind, raw) in [
        ('passport', passport),
        ('license', licence),
      ]) {
        final date = DateTime.tryParse(raw);
        if (date == null) continue;
        final daysLeft = (date.millisecondsSinceEpoch ~/ 1000 - now) ~/ 86400;
        if (daysLeft <= daysAhead) {
          out.add(
            rust.ExpiringItem(
              uuid: r.uuid,
              title: r.title,
              kind: kind,
              field: 'expiry',
              expiresOn: raw,
              daysLeft: daysLeft,
            ),
          );
        }
      }
    }
    out.sort((a, b) => a.daysLeft.compareTo(b.daysLeft));
    return out;
  }

  // ── Passkeys (WebAuthn/FIDO2) ─────────────────────────────────────────────

  /// Stored passkeys the fake will report from [discoverPasskeys].
  final List<rust.PasskeyDescriptor> passkeys = [];

  /// When true, [parsePasskeyCreationOptions] / [parsePasskeyAssertionOptions]
  /// throw (simulating malformed request JSON).
  bool failParseOptions = false;

  /// When true, [registerPasskey] / [authenticatePasskey] throw.
  bool failCeremony = false;

  /// The `userVerification` claim reported by [parsePasskeyCreationOptions] /
  /// [parsePasskeyAssertionOptions]. The Rust core reports what the relying
  /// party asked for; tests vary it to exercise both the "required" and the
  /// "preferred" user-verification paths.
  String creationUserVerification = 'preferred';
  String assertionUserVerification = 'preferred';

  /// Last registration inputs, for assertions.
  String? lastRegisteredOrigin;
  String? lastRegisteredFolderUuid;
  String? lastRegisteredRecordUuid;

  /// Last assertion inputs, for assertions.
  String? lastAuthenticatedOrigin;
  String? lastAuthenticatedCredentialId;

  /// The synthetic response JSON the fake hands back from a ceremony.
  static const String fakeResponseJson = '{"id":"fake-credential"}';

  @override
  Future<rust.PasskeyCreationOptions> parsePasskeyCreationOptions(
    String requestJson,
  ) async {
    if (failParseOptions) {
      throw const InvalidRecordError('Malformed request JSON');
    }
    return rust.PasskeyCreationOptions(
      rpId: 'example.com',
      rpName: 'Example',
      userId: 'dXNlcg',
      userName: 'user@example.com',
      userDisplayName: 'User',
      challenge: 'Y2hhbGxlbmdl',
      excludeCredentialIds: const [],
      userVerification: creationUserVerification,
      residentKey: 'preferred',
    );
  }

  @override
  Future<rust.PasskeyAssertionOptions> parsePasskeyAssertionOptions(
    String requestJson,
  ) async {
    if (failParseOptions) {
      throw const InvalidRecordError('Malformed request JSON');
    }
    return rust.PasskeyAssertionOptions(
      rpId: 'example.com',
      challenge: 'Y2hhbGxlbmdl',
      allowCredentialIds: passkeys.map((p) => p.credentialId).toList(),
      userVerification: assertionUserVerification,
    );
  }

  @override
  Future<List<rust.PasskeyDescriptor>> discoverPasskeys(String rpId) async {
    if (!_isUnlocked) throw const VaultLockedError();
    return passkeys.where((p) => p.rpId == rpId).toList();
  }

  @override
  Future<rust.PasskeyRegistrationResult> registerPasskey({
    required String origin,
    required String creationOptionsJson,
    String? recordUuid,
    String? folderUuid,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (failCeremony) throw const CryptoError('Registration failed');
    lastRegisteredOrigin = origin;
    lastRegisteredFolderUuid = folderUuid;
    lastRegisteredRecordUuid = recordUuid;

    final pk = _fakePasskeyData();
    if (recordUuid != null) {
      // Mirror the Rust attach rules: the target must exist, must not already
      // hold a credential, and must be a type allowed to carry one — a fake
      // that attached anywhere would let a test pass here and fail in Rust.
      final idx = _records.indexWhere((r) => r.uuid == recordUuid);
      if (idx < 0) throw const RecordNotFoundError();
      final target = _records[idx];
      if (target.passkey != null) {
        throw const InvalidRecordError('this record already holds a passkey');
      }
      if (target.recordType != rust.RecordType.login &&
          target.recordType != rust.RecordType.passkey) {
        throw const InvalidRecordError(
          'passkeys can only be attached to login or passkey records',
        );
      }
      _records[idx] = _withOrg(
        rust.Record(
          uuid: target.uuid,
          title: target.title,
          username: target.username,
          password: target.password,
          url: target.url,
          totpSecret: target.totpSecret,
          uris: target.uris,
          notes: target.notes,
          tags: target.tags,
          favorite: target.favorite,
          archived: target.archived,
          createdAt: target.createdAt,
          updatedAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          recordType: target.recordType,
          login: target.login,
          secureNote: target.secureNote,
          card: target.card,
          identity: target.identity,
          sshKey: target.sshKey,
          wifi: target.wifi,
          database: target.database,
          apiCredential: target.apiCredential,
          environment: target.environment,
          passkey: pk,
          customFields: target.customFields,
          securityQuestions: target.securityQuestions,
          passwordHistory: target.passwordHistory,
          linkedRecords: target.linkedRecords,
          attachments: target.attachments,
          trashedAt: target.trashedAt,
        ),
      );
      return rust.PasskeyRegistrationResult(
        recordUuid: recordUuid,
        responseJson: fakeResponseJson,
      );
    }

    // Standalone: a new Passkey-type record, filed like any other record.
    if (folderUuid != null && !_folders.any((f) => f.uuid == folderUuid)) {
      throw const FolderNotFoundError();
    }
    final uuid = 'passkey-record-${_nextId++}';
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (folderUuid != null) _folderByRecord[uuid] = folderUuid;
    _records.add(
      _withOrg(
        rust.Record(
          uuid: uuid,
          title: pk.rpName ?? pk.rpId,
          username: '',
          password: '',
          uris: const [],
          createdAt: now,
          updatedAt: now,
          recordType: rust.RecordType.passkey,
          passkey: pk,
          attachments: const [],
        ),
      ),
    );
    return rust.PasskeyRegistrationResult(
      recordUuid: uuid,
      responseJson: fakeResponseJson,
    );
  }

  /// The credential every ceremony mints. Fixed fields keep assertions
  /// readable; only the credential id varies so two records never collide.
  rust.PasskeyData _fakePasskeyData() => rust.PasskeyData(
    credentialId: 'fake-cred-${_nextId++}',
    rpId: 'example.com',
    rpName: 'Example',
    userId: 'dXNlcg',
    userName: 'user@example.com',
    userDisplayName: 'User',
    privateKey: 'cHJpdmF0ZXNlY3JldA',
    publicKeyCose: 'cHVibGlja2V5',
    signCount: 0,
    discoverable: true,
    transports: const ['internal'],
  );

  Uint8List? lastAuthenticatedClientDataHash;

  @override
  Future<rust.PasskeyAssertionResult> authenticatePasskey({
    required String origin,
    required String assertionOptionsJson,
    required String credentialId,
    Uint8List? clientDataHash,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (failCeremony) throw const CryptoError('Assertion failed');
    lastAuthenticatedOrigin = origin;
    lastAuthenticatedCredentialId = credentialId;
    lastAuthenticatedClientDataHash = clientDataHash;
    return const rust.PasskeyAssertionResult(
      recordUuid: 'passkey-record-1',
      responseJson: fakeResponseJson,
      signCount: 1,
    );
  }

  // ── Vault Export & Decryption ──────────────────────────────────────────────

  /// Allows tests to simulate incorrect password on verification.
  bool failMasterPasswordVerification = false;

  /// Hook for tests to override exportVaultJson.
  String Function()? onExportVaultJson;

  @override
  Future<void> verifyMasterPassword(
    List<int> password, {
    List<int>? fallbackPassword,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (failMasterPasswordVerification) {
      throw const InvalidMasterPasswordError();
    }
    String entered;
    try {
      entered = utf8.decode(password);
    } catch (_) {
      entered = String.fromCharCodes(password);
    }
    if (entered != _masterPassword) {
      if (fallbackPassword != null) {
        String fallbackEntered;
        try {
          fallbackEntered = utf8.decode(fallbackPassword);
        } catch (_) {
          fallbackEntered = String.fromCharCodes(fallbackPassword);
        }
        if (fallbackEntered == _masterPassword) return;
      }
      throw const InvalidMasterPasswordError();
    }
  }

  // ── Device Secret Key ───────────────────────────────────────────────────

  /// Whether the fake's master password needs the device key.
  bool deviceKeyOn = false;

  @override
  Future<bool> deviceKeyRequired() async => deviceKeyOn;

  @override
  Future<void> enableDeviceKey(Uint8List masterPassword) async {
    await verifyMasterPassword(masterPassword);
    deviceKeyOn = true;
  }

  @override
  Future<void> disableDeviceKey(Uint8List masterPassword) async {
    await verifyMasterPassword(masterPassword);
    deviceKeyOn = false;
  }

  @override
  Future<String> exportVaultJson() async {
    if (!_isUnlocked) throw const VaultLockedError();
    if (onExportVaultJson != null) {
      return onExportVaultJson!();
    }
    final activeRecords = _records
        .where((r) => !_trashedAtByRecord.containsKey(r.uuid))
        .toList();
    final data = {
      'format': 'nexxpass_json',
      'version': 1,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'folders': _folders
          .map(
            (f) => {
              'uuid': f.uuid,
              'name': f.name,
              'parent_uuid': f.parentUuid,
              'created_at': f.createdAt.toInt(),
              'updated_at': f.updatedAt.toInt(),
              'favorite': f.favorite,
            },
          )
          .toList(),
      'records': activeRecords
          .map(
            (r) => {
              'uuid': r.uuid,
              'record_type': r.recordType.name,
              'title': r.title,
              'username': r.username,
              'password': r.password,
              'folder_uuid': r.folderUuid,
              'created_at': r.createdAt.toInt(),
              'updated_at': r.updatedAt.toInt(),
            },
          )
          .toList(),
    };
    return const JsonEncoder.withIndent('  ').convert(data);
  }

  @override
  Future<String> exportRecordJson(String uuid) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final rec = _records.firstWhere(
      (r) => r.uuid == uuid,
      orElse: () => throw const RecordNotFoundError(),
    );
    return jsonEncode({
      'uuid': rec.uuid,
      'title': rec.title,
      'username': rec.username,
      'password': rec.password,
      'url': rec.url,
      'notes': rec.notes,
      'tags': rec.tags,
      'favorite': rec.favorite,
      'archived': rec.archived,
      'record_type': rec.recordType.name,
      'created_at': rec.createdAt,
      'updated_at': rec.updatedAt,
    });
  }

  @override
  Future<Uint8List> exportVaultEncrypted({
    required String exportPassword,
  }) async {
    if (!_isUnlocked) throw const VaultLockedError();
    final jsonStr = await exportVaultJson();
    // In fake, prepend 'NEXP' magic header and raw bytes for test inspection
    final jsonBytes = utf8.encode(jsonStr);
    final header = utf8.encode('NEXP');
    final combined = Uint8List(header.length + jsonBytes.length);
    combined.setRange(0, header.length, header);
    combined.setRange(header.length, combined.length, jsonBytes);
    return combined;
  }

  /// Hook for tests to override buildCxfExport.
  String Function()? onBuildCxfExport;

  @override
  Future<String> buildCxfExport() async {
    if (!_isUnlocked) throw const VaultLockedError();
    final hook = onBuildCxfExport;
    if (hook != null) return hook();
    return '{"version":{"major":1,"minor":0},'
        '"exporterRpId":"com.nexxserve.nexxpass",'
        '"exporterDisplayName":"NexxPass","timestamp":0,'
        '"accounts":[]}';
  }

  @override
  Future<String> decryptNxpExport({
    required List<int> payload,
    required String exportPassword,
  }) async {
    if (payload.length < 4) {
      throw const CryptoError('Invalid NXP export file: payload too short');
    }
    final magic = String.fromCharCodes(payload.sublist(0, 4));
    if (magic != 'NEXP') {
      throw const CryptoError('Invalid NXP export file: magic mismatch');
    }
    // Fake decryption returns remainder as utf8
    return utf8.decode(payload.sublist(4));
  }

  @override
  Future<void> syncMacAutofill() async {
    AutofillPlatformService.instance.registerOnDemandPasswordHandler(
      (String uuid) async {
        if (!_isUnlocked) return null;
        try {
          final pwBytes = await fillRecordPassword(uuid);
          return utf8.decode(pwBytes, allowMalformed: true);
        } catch (_) {
          return null;
        }
      },
      totpHandler: (String uuid) async {
        if (!_isUnlocked) return null;
        try {
          final record = await getRecord(uuid);
          final secret = record.totpSecret;
          if (secret == null || secret.trim().isEmpty) return null;
          final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          final code = await TotpService.instance.generate(secret, nowSec);
          return code.code;
        } catch (_) {
          return null;
        }
      },
      passkeyRegisterHandler:
          ({
            required String rpId,
            required String userName,
            required String userHandleB64u,
            required String clientDataHashB64u,
            String? recordUuid,
          }) async {
            if (!_isUnlocked) return null;
            try {
              final cleanRpId = _normaliseDomain(rpId);
              if (cleanRpId.isEmpty) return null;
              final effectiveUserHandle = userHandleB64u.isNotEmpty
                  ? userHandleB64u
                  : base64Url.encode(utf8.encode(userName)).replaceAll('=', '');
              final creationOptions = jsonEncode({
                'rp': {'id': cleanRpId, 'name': cleanRpId},
                'user': {
                  'id': effectiveUserHandle,
                  'name': userName,
                  'displayName': userName,
                },
                'challenge': clientDataHashB64u,
                'pubKeyCredParams': [
                  {'type': 'public-key', 'alg': -7},
                ],
                'authenticatorSelection': {
                  'residentKey': 'required',
                  'userVerification': 'preferred',
                },
                'userVerified': true,
              });
              final result = await registerPasskey(
                origin: 'https://$cleanRpId',
                creationOptionsJson: creationOptions,
                recordUuid: (recordUuid != null && recordUuid.isNotEmpty)
                    ? recordUuid
                    : null,
              );
              await syncMacAutofill();
              return result.responseJson;
            } catch (_) {
              return null;
            }
          },
      passkeyAssertionHandler:
          ({
            required String rpId,
            required String credentialIdB64u,
            required String clientDataHashB64u,
          }) async {
            if (!_isUnlocked) return null;
            try {
              final cleanRpId = _normaliseDomain(rpId);
              if (cleanRpId.isEmpty || credentialIdB64u.isEmpty) return null;
              final paddedHash = clientDataHashB64u.padRight(
                (clientDataHashB64u.length + 3) & ~3,
                '=',
              );
              final clientDataHashBytes = Uint8List.fromList(
                base64Url.decode(paddedHash),
              );
              final assertionOptions = jsonEncode({
                'rpId': cleanRpId,
                'challenge': clientDataHashB64u,
                'allowCredentials': [
                  {'type': 'public-key', 'id': credentialIdB64u},
                ],
                'userVerification': 'preferred',
                'userVerified': true,
              });
              final result = await authenticatePasskey(
                origin: 'https://$cleanRpId',
                assertionOptionsJson: assertionOptions,
                credentialId: credentialIdB64u,
                clientDataHash: clientDataHashBytes,
              );
              return result.responseJson;
            } catch (_) {
              return null;
            }
          },
    );
    final records = await listRecords();
    final syncList = <Map<String, dynamic>>[];
    final candidateDomains = <String>{};
    final favByUuid = <String, bool>{};
    for (final rec in records) {
      favByUuid[rec.uuid] = rec.favorite;
      final candidate =
          (rec.primaryUri != null && rec.primaryUri!.trim().isNotEmpty)
          ? rec.primaryUri!.trim()
          : rec.title.trim();
      final cleanHost = _normaliseDomain(candidate);
      if (cleanHost.isNotEmpty &&
          !cleanHost.contains(' ') &&
          cleanHost.contains('.')) {
        candidateDomains.add(cleanHost);
      }
      if (rec.recordType != 'login') continue;
      if (cleanHost.isEmpty ||
          cleanHost.contains(' ') ||
          !cleanHost.contains('.')) {
        continue;
      }
      syncList.add({
        'uuid': rec.uuid,
        'title': rec.title,
        'username': rec.username,
        'domain': cleanHost,
        'favorite': rec.favorite,
        'hasTotp': rec.hasTotp,
        'isPasskey': false,
      });
    }
    final seenPasskeyIds = <String>{};
    for (final domain in candidateDomains) {
      try {
        final passkeys = await discoverPasskeys(domain);
        for (final pk in passkeys) {
          if (!seenPasskeyIds.add(pk.credentialId)) continue;
          final displayUser =
              (pk.userName != null && pk.userName!.trim().isNotEmpty)
              ? pk.userName!.trim()
              : ((pk.userDisplayName != null &&
                        pk.userDisplayName!.trim().isNotEmpty)
                    ? pk.userDisplayName!.trim()
                    : pk.title);
          final userHandleB64u = base64Url
              .encode(
                utf8.encode(
                  displayUser.isNotEmpty ? displayUser : pk.recordUuid,
                ),
              )
              .replaceAll('=', '');
          syncList.add({
            'uuid': pk.recordUuid,
            'title': pk.title,
            'username': displayUser,
            'domain': pk.rpId.toLowerCase(),
            'favorite': favByUuid[pk.recordUuid] ?? false,
            'hasTotp': false,
            'isPasskey': true,
            'credentialId': pk.credentialId,
            'rpId': pk.rpId.toLowerCase(),
            'userHandleB64u': userHandleB64u,
          });
        }
      } catch (_) {}
    }
    await AutofillPlatformService.instance.syncCredentialIdentities(syncList);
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
