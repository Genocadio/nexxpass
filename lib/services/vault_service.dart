import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/constants/settings_store.dart';
import '../core/errors/vault_errors.dart';
import '../core/rust_api.dart' as rust;
import '../core/rust/errors.dart' as frb;
import '../core/utils/perf_log.dart';
import '../features/autofill/autofill_platform_service.dart';
import '../features/autofill/external_lock.dart';
import '../features/cli_agent/cli_agent_service.dart';
import '../features/ssh_agent/ssh_agent_service.dart';
import '../features/vault/providers/vault_provider.dart' show formatRecordTitle;
import 'device_key_service.dart';
import 'platform_service.dart';
import 'secure_storage_service.dart';
import 'sync/sync_conflict_service.dart';
import 'sync/sync_crypto.dart';
import 'sync/sync_engine.dart';
import 'totp_service.dart';
import 'usage_service.dart';

part 'vault/rust_vault_service.dart';
part 'vault/rust_vault_mac_autofill.dart';
part 'vault/rust_vault_records.dart';
part 'vault/rust_vault_folders.dart';
part 'vault/rust_vault_passkeys.dart';
part 'vault/rust_vault_transfer.dart';
part 'vault/vault_error_mapping.dart';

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

  // ── Rust-owned lock policy & monotonic lock epoch ────────────────────────

  /// Pushes the active auto-lock policy to Rust (`VAULT_STATE`).
  Future<void> setLockPolicy({
    required int timeoutSeconds,
    required bool lockOnScreenLock,
  }) async {}

  /// Restarts the foreground inactivity deadline in Rust.
  Future<void> noteActivity() async {}

  /// Marks the app as backgrounded in Rust. Returns `true` if still unlocked.
  Future<bool> noteBackground() async => isUnlocked();

  /// Marks the app as foregrounded in Rust after checking expiry first.
  /// Returns `true` if still unlocked, `false` if expired while suspended.
  Future<bool> noteForeground() async => isUnlocked();

  /// Routes a device/screen lock event to Rust. Returns `true` if the vault
  /// is locked afterwards, `false` if it remained unlocked.
  Future<bool> onDeviceLocked() async => !isUnlocked();

  /// Monotonic counter incremented by Rust on every lock (explicit or lazy).
  Future<int> lockEpoch() async => 1;

  /// Extends the active Rust grace window (capped at 30s) for in-flight
  /// autofill/passkey ceremonies or dirty-editor protection.
  Future<void> extendGrace(int ms) async {}

  /// Invoked when a Rust call fails with `VaultLocked` or reports a lock
  /// transition so the Flutter UI clears providers and navigates to `/unlock`.
  void handleRustVaultLocked() {}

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

  // ── Device Secret Key (docs/vault-format.md §10) ──────────────────────────

  /// Whether the master password needs this device's Secret Key.
  Future<bool> deviceKeyRequired() async => false;

  /// Mixes a fresh device Secret Key into the master password. Needs the
  /// vault unlocked. Throws [DeviceKeyStoreException] when the platform
  /// cannot store the key (nothing is changed then).
  Future<void> enableDeviceKey(Uint8List masterPassword) =>
      throw UnsupportedError('Device Secret Key is not available');

  /// Takes the device Secret Key out of the master password.
  Future<void> disableDeviceKey(Uint8List masterPassword) =>
      throw UnsupportedError('Device Secret Key is not available');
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

  /// One request from the platform autofill service, passed through as sent:
  /// [formKind] is the service's raw string (`login`, `card`, `identity`,
  /// `any`; anything else reads as `login`) and [scheme] the page's scheme
  /// (`http` refuses records saved for `https`). The rules live in Rust
  /// (`vault/autofill_match.rs`, cases in `docs/vectors/autofill-match.json`).
  Future<List<rust.AutofillRecord>> fillRecordsForRequest(
    String domain,
    String package,
    String formKind,
    String scheme,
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
