import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/constants/settings_store.dart';
import '../core/errors/vault_errors.dart';
import '../core/rust/api/core.dart' as rust;
import '../core/rust/errors.dart' as frb;
import '../core/utils/perf_log.dart';
import '../features/autofill/autofill_platform_service.dart';
import '../features/vault/providers/vault_provider.dart' show formatRecordTitle;
import 'platform_service.dart';
import 'secure_storage_service.dart';
import 'sync/sync_crypto.dart';
import 'sync/sync_engine.dart';
import 'totp_service.dart';
import 'usage_service.dart';

/// The filename used for the vault SQLite database inside internal storage.
const _kVaultFileName = 'nexxpass.vault.db';

/// The canonical byte encoding of a master password at the FFI boundary.
///
/// UTF-8 encoding ensures full fidelity for arbitrary Unicode passwords
/// without byte truncation.
Uint8List encodeMasterPassword(String password) =>
    Uint8List.fromList(utf8.encode(password));

/// Fallback byte encoding for legacy vaults created with truncated code units.
Uint8List encodeLegacyMasterPassword(String password) =>
    Uint8List.fromList(password.codeUnits);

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
  Future<void> unlockVault(Uint8List password, {Uint8List? fallbackPassword});
  Future<void> lockVault();

  /// Permanently locks and deletes the local vault database and WAL/SHM files
  /// on this device (used when a non-last synced device opts out or is revoked).
  Future<void> wipeLocalVault() async {}
  Future<List<rust.RecordListItem>> listRecords();
  Future<rust.Record> getRecord(String uuid);
  Future<String> addRecord(rust.NewRecord record);
  Future<void> updateRecord(rust.Record record);

  /// Replace a record's tags — and nothing else.
  ///
  /// A star is a tag change, but it must not be a *record* change:
  /// [updateRecord] writes exactly the [rust.Record] it is handed and never
  /// merges with the stored row, so a caller that rebuilds a record to flip
  /// one tag and forgets a field destroys that field. Starring once wiped
  /// passkeys, custom fields and password history that way.
  ///
  /// Everything except `tags` — including the `favorite` flag, which the core
  /// re-derives from the reserved `fav` tag — is carried over by Rust from the
  /// stored plaintext, so no field can be forgotten here by construction.
  Future<void> updateRecordTags(String uuid, List<String> tags);

  Future<void> deleteRecord(String uuid);

  // ── Usage (this device only, never synced; see UsageService) ─────────────

  /// Notes one use of a record, from [host] when it came from a site.
  /// Never changes the record. Default: not kept (fakes, older cores).
  Future<void> recordUsage(String uuid, {String? host}) async {}

  /// Every used record with its current score, most used first.
  Future<List<rust.RecordUsage>> listUsage() async => const [];

  /// Drops usage of records that are gone. Returns how many were dropped.
  Future<int> pruneUsage(List<String> liveUuids) async => 0;

  /// Forgets all usage on this device.
  Future<void> clearUsage() async {}

  Future<String> generatePassword(rust.PasswordGeneratorOptions opts);
  Future<rust.PasswordStrengthReport> estimateStrength(String password);

  /// Audit every login's password: weak, reused, missing 2FA.
  ///
  /// Never returns a password — only the fields the analytics screen
  /// displays. Requires an unlocked session.
  Future<rust.PasswordHealth> passwordHealth();
  Future<void> changeMasterPassword({
    required Uint8List oldPassword,
    required Uint8List newPassword,
    Uint8List? fallbackOldPassword,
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

  /// Import vault records from raw payload bytes in the specified format.
  ///
  /// Supports Bitwarden JSON, Chrome/Universal CSV, and 1Password 1PUX/JSON.
  ///
  /// Every parsed record is inserted — nothing is merged or skipped. Prefer
  /// [scanImport] + [applyImport] when the caller wants to ask about
  /// duplicates first.
  Future<rust.ImportResult> importVaultRecords({
    required List<int> payload,
    rust.ImportFormat format = rust.ImportFormat.autoDetect,
  });

  /// Dry-run an export: parse it and report which incoming records already
  /// have a twin in the vault. Writes nothing.
  Future<rust.ImportScan> scanImport({
    required List<int> payload,
    rust.ImportFormat format = rust.ImportFormat.autoDetect,
  });

  /// Write an export into the vault honouring [plan], the per-record decisions
  /// collected after [scanImport]. Records absent from [plan] are inserted.
  ///
  /// [folderUuid] is the destination the user picked, and
  /// [groupByExportFolder] decides whose folder names win:
  ///
  /// * `true` — the export's own folders are honoured (missing ones created),
  ///   [folderUuid] is only the home for records the export did not file.
  /// * `false` — everything lands in [folderUuid] and no folder is invented.
  ///
  /// Merged records keep their folder either way, and an unknown
  /// [folderUuid] falls back to the export's names rather than stranding
  /// the batch.
  Future<rust.ImportResult> applyImport({
    required List<int> payload,
    rust.ImportFormat format = rust.ImportFormat.autoDetect,
    required List<rust.ImportPlanEntry> plan,
    String? folderUuid,
    bool groupByExportFolder = true,
  });

  // ── Organization: folders, attachments, trash (Task 6) ──────────────────

  /// Every folder, flat; the caller rebuilds the tree from `parentUuid`.
  Future<List<rust.Folder>> listFolders();

  /// Create a folder, optionally nested under [parentUuid]. Returns its UUID.
  Future<String> addFolder({required String name, String? parentUuid});

  /// Create or update a folder preserving its canonical UUID across sync.
  Future<void> upsertFolder({
    required String uuid,
    required String name,
    String? parentUuid,
    bool favorite = false,
  });

  /// Rename and/or move a folder. Throws [FolderCycleError] when the move
  /// would place a folder inside one of its own descendants.
  Future<void> updateFolder({
    required String uuid,
    required String name,
    String? parentUuid,
  });

  Future<void> setFolderFavorite({
    required String uuid,
    required bool favorite,
  });

  /// Delete a folder. Its children and records move up to its parent.
  Future<void> deleteFolder(String uuid);

  /// Attach a file to a record. Throws [AttachmentTooLargeError] above the
  /// core's size limit.
  Future<rust.AttachmentInfo> addAttachment({
    required String uuid,
    required String filename,
    required String mime,
    required List<int> data,
  });

  /// One record's attachment metadata (never bytes).
  Future<List<rust.AttachmentInfo>> listAttachments(String uuid);

  /// Decrypt one attachment. The caller owns the returned bytes.
  Future<Uint8List> readAttachment({required String uuid, required int aid});

  /// Remove one attachment from a record.
  Future<void> deleteAttachment({required String uuid, required int aid});

  /// Move a record to the trash (soft delete).
  Future<void> trashRecord(String uuid);

  /// Restore a trashed record to the live list.
  Future<void> restoreRecord(String uuid);

  /// The Recently Deleted view, newest deletion first.
  Future<List<rust.RecordListItem>> listTrashedRecords();

  /// Permanently delete a record and its attachments.
  Future<void> purgeRecord(String uuid);

  /// Purge trashed records older than the 30-day retention window.
  Future<int> purgeExpiredTrash();

  /// Cards, passports and licences expiring within [daysAhead] days.
  Future<List<rust.ExpiringItem>> expiringRecords(int daysAhead);

  // ── Passkeys (WebAuthn/FIDO2) ─────────────────────────────────────────────

  /// Parses a `PublicKeyCredentialCreationOptions` request into a bridge
  /// projection. Pure — works while the vault is locked.
  Future<rust.PasskeyCreationOptions> parsePasskeyCreationOptions(
    String requestJson,
  );

  /// Parses a `PublicKeyCredentialRequestOptions` request into a bridge
  /// projection. Pure — works while the vault is locked.
  Future<rust.PasskeyAssertionOptions> parsePasskeyAssertionOptions(
    String requestJson,
  );

  /// Lists the stored passkeys scoped to [rpId] (discoverable-credential
  /// discovery for the begin-get flow). Private keys are never included.
  Future<List<rust.PasskeyDescriptor>> discoverPasskeys(String rpId);

  /// Runs a registration ceremony and persists the new credential.
  ///
  /// [recordUuid] attaches the passkey to an existing record (typically a
  /// `Login`); `null` creates a new standalone `Passkey` record. The caller
  /// must have already validated origin and performed user verification;
  /// [folderUuid] must name a real folder (the app-level rule that nothing
  /// lives outside a folder).
  Future<rust.PasskeyRegistrationResult> registerPasskey({
    required String origin,
    required String creationOptionsJson,
    String? recordUuid,
    String? folderUuid,
  });

  /// Runs an assertion ceremony for [credentialId] and bumps the stored
  /// signature counter. The caller must have validated origin and performed
  /// user verification first.
  Future<rust.PasskeyAssertionResult> authenticatePasskey({
    required String origin,
    required String assertionOptionsJson,
    required String credentialId,
    Uint8List? clientDataHash,
  });

  // ── Vault Export & Decryption ──────────────────────────────────────────────

  /// Verifies that the provided master password correctly unwraps the current vault DEK.
  /// Throws [VaultLockedError] if locked; [InvalidMasterPasswordError] if
  /// incorrect; [UnlockThrottledError] if the attempt was refused by the
  /// unlock-attempt throttle before any key derivation ran.
  Future<void> verifyMasterPassword(
    List<int> password, {
    List<int>? fallbackPassword,
  });

  // ── Unlock-attempt throttling ──────────────────────────────────────────────

  /// The unlock-attempt throttling policy in force. Readable while locked.
  Future<rust.UnlockPolicyConfig> unlockPolicy();

  /// Replaces the policy. Only valid while unlocked — see `docs/security.md` §9.
  Future<void> setUnlockPolicy(rust.UnlockPolicyConfig policy);

  /// Current lockout state (failed attempts, remaining wait). Readable while
  /// locked, so the unlock screen can show a countdown.
  Future<rust.UnlockThrottleState> unlockThrottleState();

  /// Exports the unlocked vault as a formatted JSON string.
  /// Includes all active folders and records (trashed records are excluded).
  Future<String> exportVaultJson();

  /// Exports a single record as JSON for incremental sync encryption.
  Future<String> exportRecordJson(String uuid);

  /// Exports the unlocked vault as an encrypted `.nxp` binary backup.
  /// Protected by Argon2id + XChaCha20-Poly1305 with the specified export password.
  Future<Uint8List> exportVaultEncrypted({required String exportPassword});

  /// Serializes the unlocked vault as a FIDO Credential Exchange Format
  /// (CXF 1.0) document — the payload Android's Credentials Transfer API
  /// hands a peer credential provider when the user moves credentials out
  /// of NexxPass. See `rust/src/vault/cxf.rs` for what is included.
  Future<String> buildCxfExport();

  /// Decrypts an encrypted `.nxp` backup file into its JSON plaintext string.
  Future<String> decryptNxpExport({
    required List<int> payload,
    required String exportPassword,
  });

  /// Synchronizes credentials with macOS AutoFill and system credential store.
  Future<void> syncMacAutofill();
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

  /// Memoized `vaultExists` probe. The GoRouter redirect asks on **every**
  /// navigation, and each ask was a path_provider channel call plus an FFI
  /// round-trip guarded by a 1-second timeout. The answer only ever changes
  /// when a vault is created, so it is cached here (and invalidated on
  /// failure, so a bad probe is retried rather than cached forever).
  Future<bool>? _vaultExistsFuture;

  @override
  Future<bool> vaultExists() => _vaultExistsFuture ??= _probeVaultExists();

  Future<bool> _probeVaultExists() async {
    try {
      final path = await _dbPath;
      return await rust.vaultExists(dbPath: path);
    } catch (_) {
      _vaultExistsFuture = null;
      rethrow;
    }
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
      // The cached probe (if one is in flight or already resolved) is now
      // wrong: a vault exists from this moment on.
      _vaultExistsFuture = Future.value(true);
    } catch (e) {
      throw _mapError(e);
    } finally {
      _safeZero(password);
    }
  }

  @override
  Future<void> unlockVault(
    Uint8List password, {
    Uint8List? fallbackPassword,
  }) async {
    final started = Stopwatch()..start();
    final path = await _dbPath;
    try {
      try {
        await rust.unlockVault(dbPath: path, masterPassword: password);
      } catch (e) {
        if (fallbackPassword != null &&
            _mapError(e) is InvalidMasterPasswordError) {
          await rust.unlockVault(
            dbPath: path,
            masterPassword: fallbackPassword,
          );
        } else {
          rethrow;
        }
      }
      _isUnlocked = true;
      perfLog('vault.unlockRust completed in ${started.elapsedMilliseconds}ms');
      try {
        await SettingsStore.loadSecureKeys();
        if (SettingsStore.syncEnabled) {
          await SyncCrypto.instance.init();
        }
      } catch (e) {
        debugPrint(
          '[VaultService] Sync credentials could not be loaded after unlock: $e',
        );
        SyncEngine.instance.stateNotifier.value = SyncState.error;
      }
      perfLog(
        'vault.unlockTotal completed in ${started.elapsedMilliseconds}ms',
      );
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        unawaited(syncMacAutofill());
      }
    } catch (e) {
      _isUnlocked = false;
      throw _mapError(e);
    } finally {
      _safeZero(password);
      if (fallbackPassword != null) {
        _safeZero(fallbackPassword);
      }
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
  Future<void> lockVault() async {
    try {
      await rust.lockVault();
    } catch (e) {
      throw _mapError(e);
    } finally {
      _isUnlocked = false;
      SyncEngine.instance.stopLiveEvents();
      UsageService.instance.reset();
      SettingsStore.clearSensitiveCaches();
      SyncCrypto.instance.clearMemoryCaches();
      SecureStorageService.instance.clearMemoryCaches();
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        AutofillPlatformService.instance.registerOnDemandPasswordHandler(null);
        unawaited(
          AutofillPlatformService.instance.syncCredentialIdentities(const []),
        );
      }
    }
  }

  @override
  Future<void> wipeLocalVault() async {
    try {
      await lockVault();
    } catch (_) {
      _isUnlocked = false;
      UsageService.instance.reset();
      SettingsStore.clearSensitiveCaches();
      SyncCrypto.instance.clearMemoryCaches();
      SecureStorageService.instance.clearMemoryCaches();
    }
    try {
      final path = await _dbPath;
      for (final suffix in ['', '-wal', '-shm']) {
        final file = File('$path$suffix');
        if (await file.exists()) {
          await file.delete();
        }
      }
    } catch (e) {
      debugPrint('[VaultService] Failed to delete local vault files: $e');
    }
    _vaultExistsFuture = Future.value(false);
    unawaited(PlatformService.setVaultUnlocked(false));
    unawaited(PlatformService.setVaultExists(false));
  }

  /// Extracts a normalized hostname from a URL or domain string without scheme/port.
  static String _extractCleanHost(
    String? rawUrl, {
    required String fallbackTitle,
  }) {
    final candidate = (rawUrl != null && rawUrl.trim().isNotEmpty)
        ? rawUrl.trim()
        : fallbackTitle.trim();
    if (candidate.isEmpty) return '';

    final withScheme = candidate.contains('://')
        ? candidate
        : 'https://$candidate';
    final parsed = Uri.tryParse(withScheme);
    var host = (parsed?.host.isNotEmpty == true ? parsed!.host : candidate)
        .trim()
        .toLowerCase();
    if (host.startsWith('www.') && host.length > 4) {
      host = host.substring(4);
    }
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    // Reject fallback titles that contain spaces or aren't valid hostnames
    if (host.contains(' ') || !host.contains('.')) {
      return '';
    }
    return host;
  }

  Timer? _macAutofillDebounceTimer;
  bool _macAutofillSyncRunning = false;
  bool _macAutofillSyncPending = false;

  void _scheduleMacAutofillSync() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    _macAutofillDebounceTimer?.cancel();
    _macAutofillDebounceTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_runCoalescedMacAutofillSync());
    });
  }

  Future<void> _runCoalescedMacAutofillSync() async {
    if (_macAutofillSyncRunning) {
      _macAutofillSyncPending = true;
      return;
    }
    _macAutofillSyncRunning = true;
    try {
      do {
        _macAutofillSyncPending = false;
        await syncMacAutofill();
      } while (_macAutofillSyncPending && _isUnlocked);
    } finally {
      _macAutofillSyncRunning = false;
    }
  }

  @override
  Future<void> syncMacAutofill() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    try {
      // Register on-demand single-record password, TOTP & Passkey resolvers (never bulk-decrypted)
      AutofillPlatformService.instance.registerOnDemandPasswordHandler(
        (String uuid) async {
          if (!_isUnlocked) return null;
          List<int>? pwBytes;
          try {
            pwBytes = await fillRecordPassword(uuid);
            return utf8.decode(pwBytes, allowMalformed: true);
          } catch (_) {
            return null;
          } finally {
            if (pwBytes != null) {
              for (var i = 0; i < pwBytes.length; i++) {
                pwBytes[i] = 0;
              }
            }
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
        totpBatchHandler: (List<String> uuids) async {
          if (!_isUnlocked) return null;
          final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          final out = <String, dynamic>{};
          for (final uuid in uuids) {
            try {
              final record = await getRecord(uuid);
              final secret = record.totpSecret;
              if (secret == null || secret.trim().isEmpty) continue;
              final code = await TotpService.instance.generate(secret, nowSec);
              if (!code.valid) continue;
              out[uuid] = {
                'code': code.code,
                'period': code.period <= 0 ? 30 : code.period,
                'remaining': code.remaining,
              };
            } catch (_) {}
          }
          return out;
        },
        createRecordHandler: (Map<String, dynamic> args) async {
          if (!_isUnlocked) {
            return {'ok': false, 'error': 'Vault is locked'};
          }
          try {
            final typeStr = (args['recordType'] as String?) ?? 'login';
            final title = ((args['title'] as String?) ?? '').trim();
            final username = ((args['username'] as String?) ?? '').trim();
            final password = (args['password'] as String?) ?? '';
            final urlRaw = ((args['url'] as String?) ?? '').trim();
            final notesRaw = ((args['notes'] as String?) ?? '').trim();
            final folders = await listFolders();
            final folderUuid = folders.isNotEmpty ? folders.first.uuid : null;

            final url = urlRaw.isEmpty
                ? null
                : (urlRaw.contains('://') ? urlRaw : 'https://$urlRaw');
            final uris = url == null
                ? const <rust.RecordUri>[]
                : [rust.RecordUri(uri: url, matchMode: 'domain', pattern: '')];

            final rust.RecordType recordType;
            rust.LoginData? loginData;
            rust.CardData? cardData;
            rust.SecureNoteData? noteData;
            String effectiveTitle = title;
            String effectiveUsername = username;
            String effectivePassword = password;

            switch (typeStr) {
              case 'card':
                recordType = rust.RecordType.card;
                effectiveTitle = title.isEmpty ? 'Payment Card' : title;
                cardData = rust.CardData(
                  cardholderName: username,
                  number: password,
                  code: '',
                );
                effectiveUsername = username;
                effectivePassword = '';
                break;
              case 'secure_note':
                recordType = rust.RecordType.secureNote;
                effectiveTitle = title.isEmpty ? 'Secure Note' : title;
                noteData = rust.SecureNoteData(
                  body: notesRaw.isEmpty ? password : notesRaw,
                  format: 'plaintext',
                );
                effectiveUsername = '';
                effectivePassword = '';
                break;
              default:
                recordType = rust.RecordType.login;
                effectiveTitle = title.isEmpty
                    ? (urlRaw.isNotEmpty ? urlRaw : 'Login')
                    : title;
                loginData = rust.LoginData(
                  username: username,
                  password: password,
                  uris: uris,
                );
            }

            final uuid = await addRecord(
              rust.NewRecord(
                title: effectiveTitle,
                username: effectiveUsername,
                password: effectivePassword,
                url: url,
                uris: uris,
                notes: notesRaw.isEmpty ? null : notesRaw,
                recordType: recordType,
                login: loginData,
                card: cardData,
                secureNote: noteData,
                folderUuid: folderUuid,
              ),
            );
            return {'ok': true, 'uuid': uuid};
          } catch (e) {
            return {'ok': false, 'error': e.toString()};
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
                final cleanRpId = _extractCleanHost(rpId, fallbackTitle: rpId);
                if (cleanRpId.isEmpty) return null;
                final effectiveUserHandle = userHandleB64u.isNotEmpty
                    ? userHandleB64u
                    : base64Url
                          .encode(utf8.encode(userName))
                          .replaceAll('=', '');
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
                unawaited(syncMacAutofill());
                return result.responseJson;
              } catch (e) {
                debugPrint(
                  '[VaultService] macOS passkey registration error: $e',
                );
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
                final cleanRpId = _extractCleanHost(rpId, fallbackTitle: rpId);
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
              } catch (e) {
                debugPrint('[VaultService] macOS passkey assertion error: $e');
                return null;
              }
            },
      );

      // O(1) FFI projection: read non-sensitive summary metadata only
      final records = await listRecords();
      final syncList = <Map<String, dynamic>>[];
      final candidateDomains = <String>{};
      final favByUuid = <String, bool>{};

      for (final rec in records) {
        if (rec.archived) continue;
        favByUuid[rec.uuid] = rec.favorite;
        final cleanHost = _extractCleanHost(
          rec.primaryUri,
          fallbackTitle: rec.title,
        );
        if (cleanHost.isNotEmpty) {
          candidateDomains.add(cleanHost);
        }
        final isMenuBarType =
            rec.recordType == 'login' ||
            rec.recordType == 'authenticator' ||
            rec.recordType == 'passkey' ||
            rec.recordType == 'card';
        if (!isMenuBarType) continue;

        syncList.add({
          'uuid': rec.uuid,
          'title': formatRecordTitle(rec.title),
          'username': rec.recordType == 'card'
              ? (rec.cardBrand ?? 'Payment card')
              : rec.username,
          'domain': cleanHost,
          'favorite': rec.favorite,
          'hasTotp': rec.hasTotp || rec.recordType == 'authenticator',
          'isPasskey': rec.recordType == 'passkey',
          'hasPasskey':
              rec.recordType == 'passkey' || rec.tags.contains('passkey'),
          'recordType': rec.recordType,
          'cardBrand': rec.cardBrand ?? '',
        });
      }

      // Discover non-sensitive passkey projections (private keys never leave Rust)
      final seenPasskeyIds = <String>{};
      final domainList = candidateDomains.toList(growable: false);
      const batchSize = 16;
      for (var i = 0; i < domainList.length; i += batchSize) {
        final batch = domainList.sublist(
          i,
          (i + batchSize) > domainList.length
              ? domainList.length
              : i + batchSize,
        );
        final results = await Future.wait(
          batch.map((domain) async {
            try {
              return await discoverPasskeys(domain);
            } catch (_) {
              return const <rust.PasskeyDescriptor>[];
            }
          }),
        );
        for (final passkeys in results) {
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
        }
      }

      await AutofillPlatformService.instance.syncCredentialIdentities(syncList);
    } catch (e) {
      debugPrint('[VaultService] macOS AutoFill sync error: $e');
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
  Future<void> changeMasterPassword({
    required Uint8List oldPassword,
    required Uint8List newPassword,
    Uint8List? fallbackOldPassword,
  }) async {
    final path = await _dbPath;
    try {
      try {
        await rust.changeMasterPassword(
          dbPath: path,
          oldPassword: oldPassword,
          newPassword: newPassword,
        );
      } catch (e) {
        if (fallbackOldPassword != null &&
            _mapError(e) is InvalidMasterPasswordError) {
          await rust.changeMasterPassword(
            dbPath: path,
            oldPassword: fallbackOldPassword,
            newPassword: newPassword,
          );
        } else {
          rethrow;
        }
      }
    } catch (e) {
      throw _mapError(e);
    } finally {
      _safeZero(oldPassword);
      _safeZero(newPassword);
      if (fallbackOldPassword != null) {
        _safeZero(fallbackOldPassword);
      }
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
    final started = Stopwatch()..start();
    await registerDbPath();
    try {
      await rust.unlockWithBiometricSecret(secret: secret);
      _isUnlocked = true;
      perfLog(
        'vault.unlockBiometricRust completed in ${started.elapsedMilliseconds}ms',
      );
      try {
        await SettingsStore.loadSecureKeys();
        if (SettingsStore.syncEnabled) {
          await SyncCrypto.instance.init();
        }
      } catch (e) {
        debugPrint(
          '[VaultService] Sync credentials could not be loaded after biometric unlock: $e',
        );
        SyncEngine.instance.stateNotifier.value = SyncState.error;
      }
      perfLog(
        'vault.unlockBiometricTotal completed in ${started.elapsedMilliseconds}ms',
      );
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
        unawaited(syncMacAutofill());
      }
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

  @override
  Future<rust.PasskeyCreationOptions> parsePasskeyCreationOptions(
    String requestJson,
  ) async {
    try {
      return await rust.parsePasskeyCreationOptions(requestJson: requestJson);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.PasskeyAssertionOptions> parsePasskeyAssertionOptions(
    String requestJson,
  ) async {
    try {
      return await rust.parsePasskeyAssertionOptions(requestJson: requestJson);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<List<rust.PasskeyDescriptor>> discoverPasskeys(String rpId) async {
    try {
      return await rust.discoverPasskeys(rpId: rpId);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.PasskeyRegistrationResult> registerPasskey({
    required String origin,
    required String creationOptionsJson,
    String? recordUuid,
    String? folderUuid,
  }) async {
    try {
      return await rust.registerPasskey(
        origin: origin,
        creationOptionsJson: creationOptionsJson,
        recordUuid: recordUuid,
        folderUuid: folderUuid,
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.PasskeyAssertionResult> authenticatePasskey({
    required String origin,
    required String assertionOptionsJson,
    required String credentialId,
    Uint8List? clientDataHash,
  }) async {
    try {
      return await rust.authenticatePasskey(
        origin: origin,
        assertionOptionsJson: assertionOptionsJson,
        credentialId: credentialId,
        clientDataHash: clientDataHash,
      );
    } catch (e) {
      throw _mapError(e);
    }
  }

  // ── Vault Export & Decryption ──────────────────────────────────────────────

  @override
  Future<void> verifyMasterPassword(
    List<int> password, {
    List<int>? fallbackPassword,
  }) async {
    try {
      await rust.verifyMasterPassword(password: password);
    } catch (e) {
      if (fallbackPassword != null &&
          _mapError(e) is InvalidMasterPasswordError) {
        await rust.verifyMasterPassword(password: fallbackPassword);
      } else {
        throw _mapError(e);
      }
    }
  }

  // ── Unlock-attempt throttling ──────────────────────────────────────────────

  @override
  Future<rust.UnlockPolicyConfig> unlockPolicy() async {
    await registerDbPath();
    try {
      return await rust.unlockPolicy();
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<void> setUnlockPolicy(rust.UnlockPolicyConfig policy) async {
    try {
      await rust.setUnlockPolicy(policy: policy);
    } catch (e) {
      throw _mapError(e);
    }
  }

  @override
  Future<rust.UnlockThrottleState> unlockThrottleState() async {
    await registerDbPath();
    try {
      return await rust.unlockThrottleState();
    } catch (e) {
      throw _mapError(e);
    }
  }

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

  VaultError _mapError(Object e) {
    // Typed first: the bridge hands over a freezed `NexxError`, whose
    // variants carry the real details (format version, integrity kind, …).
    // String-matching those threw the numbers away and told the user
    // "format 0, supported 1".
    if (e is frb.NexxError) {
      return switch (e) {
        frb.NexxError_VaultNotFound() => const VaultNotFoundError(),
        frb.NexxError_VaultAlreadyExists() => const VaultAlreadyExistsError(),
        frb.NexxError_InvalidMasterPassword() =>
          const InvalidMasterPasswordError(),
        frb.NexxError_VaultLocked() => const VaultLockedError(),
        frb.NexxError_RecordNotFound() => const RecordNotFoundError(),
        frb.NexxError_FolderNotFound() => const FolderNotFoundError(),
        frb.NexxError_FolderCycle() => const FolderCycleError(),
        frb.NexxError_AttachmentNotFound() => const AttachmentNotFoundError(),
        frb.NexxError_AttachmentTooLarge(:final limit) =>
          AttachmentTooLargeError(limit: limit.toInt()),
        frb.NexxError_VaultIntegrityError(:final kind) => VaultIntegrityError(
          _integrityLabel(kind),
        ),
        frb.NexxError_StorageError(:final field0) => StorageError(field0),
        frb.NexxError_CryptoError(:final field0) => CryptoError(field0),
        frb.NexxError_InvalidRecord(:final field0) => InvalidRecordError(
          field0,
        ),
        frb.NexxError_UnsupportedFormatVersion(
          :final found,
          :final supported,
        ) =>
          UnsupportedFormatVersionError(found: found, supported: supported),
        frb.NexxError_UnsupportedCryptoProfile(:final found) =>
          UnsupportedCryptoProfileError(found: found),
        frb.NexxError_UnlockThrottled(:final retryAfterSecs) =>
          UnlockThrottledError(retryAfterSecs: retryAfterSecs.toInt()),
      };
    }

    // Fallback for anything that is not a bridge error (a test double, a
    // platform exception, …): FRB freezed errors produce camelCase
    // toString() (e.g. "NexxError.vaultNotFound()"), while runtimeType uses
    // PascalCase ("NexxError_VaultNotFound"). Match against both.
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
    if (combined.contains('foldernotfound')) return const FolderNotFoundError();
    if (combined.contains('foldercycle')) return const FolderCycleError();
    if (combined.contains('attachmentnotfound')) {
      return const AttachmentNotFoundError();
    }
    if (combined.contains('attachmenttoolarge')) {
      return const AttachmentTooLargeError(limit: 10 * 1024 * 1024);
    }
    if (combined.contains('vaultintegrityerror')) {
      return VaultIntegrityError(e.toString());
    }
    if (combined.contains('unsupportedformatversion')) {
      return const UnsupportedFormatVersionError(found: 0, supported: 0);
    }
    if (combined.contains('unsupportedcryptoprofile')) {
      return const UnsupportedCryptoProfileError(found: 0);
    }
    if (combined.contains('unlockthrottled')) {
      // A test double or platform exception cannot carry the real window; the
      // message stays honest about the lockout without inventing a duration.
      return const UnlockThrottledError(retryAfterSecs: 0);
    }
    if (combined.contains('storageerror')) return StorageError(e.toString());
    if (combined.contains('cryptoerror')) return CryptoError(e.toString());
    if (e is RangeError) {
      return InvalidRecordError(
        'The record payload is incompatible with this app version.',
      );
    }
    if (kDebugMode) {
      debugPrint('[VaultService] Unmapped error type: ${e.runtimeType}');
    }
    return UnknownVaultError(e.runtimeType.toString());
  }

  /// Turns the bridge's integrity kind into the parenthetical the user sees:
  /// `IntegrityFailureKind.missingRecord` explains nothing, "a record was
  /// deleted" does.
  static String _integrityLabel(frb.IntegrityFailureKind kind) =>
      switch (kind) {
        frb.IntegrityFailureKind.missingRecord => 'a record was deleted',
        frb.IntegrityFailureKind.unexpectedRecord =>
          'an unexpected record appeared',
        frb.IntegrityFailureKind.versionMismatch => 'a record was rolled back',
        frb.IntegrityFailureKind.ciphertextHashMismatch =>
          'a record was modified',
      };
}
