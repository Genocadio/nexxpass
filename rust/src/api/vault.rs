//! Vault lifecycle: create, unlock, lock, master password change, unlock throttling.

use rand::rngs::OsRng;
use rand::RngCore;
use std::path::PathBuf;
use std::sync::Mutex;
use zeroize::Zeroizing;

use super::internal::{
    header_is_v2, now_unix, slot_aad, verify_schema_consistency, verify_vault_integrity,
};
use super::record_cache::warm_caches_after_unlock;
use super::trash::purge_expired_trash_with_envelopes;
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::crypto::{
    derive_kek, generate_dek, generate_nonce_into, unwrap_dek, wrap_dek_with_nonce,
};
use crate::vault::device_key;
use crate::vault::header::{
    VaultHeader, AEAD_ID_XCHACHA20_POLY1305, CRYPTO_PROFILE_ARGON2ID_V1, DEFAULT_KDF_ITERATIONS,
    DEFAULT_KDF_MEMORY_KIB, DEFAULT_KDF_PARALLELISM, FORMAT_VERSION_V2, KDF_ID_ARGON2ID,
    SLOT_TYPE_ANDROID_KEYSTORE, SLOT_TYPE_MASTER_PASSWORD, SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY,
};
use crate::vault::manifest::{
    decrypt_manifest, encrypt_manifest_v2, verify_manifest, ManifestEntryV2, ManifestV2,
};
use crate::vault::records::{decrypt_record, encrypt_record_v2};
use crate::vault::state::{self, SessionOrigin, VaultSession};
use crate::vault::throttle;

/// The effective unlock policy for an already-open vault connection.
fn unlock_policy_for(conn: &rusqlite::Connection) -> Result<throttle::UnlockPolicy, NexxError> {
    Ok(database::load_app_meta(conn)?.unlock_policy())
}

/// Refuse the attempt outright while a backoff window is open.
///
/// Runs *before* any Argon2id work. A throttled caller must not be able to make
/// the app spend 64 MiB and a full KDF round per request, which would turn the
/// throttle into a denial-of-service amplifier instead of a defence.
fn enforce_unlock_throttle(conn: &rusqlite::Connection) -> Result<(), NexxError> {
    let meta = database::load_app_meta(conn)?;
    let retry_after_secs = meta
        .unlock_policy()
        .retry_after_secs(now_unix(), meta.unlock_locked_until);
    if retry_after_secs > 0 {
        return Err(NexxError::UnlockThrottled { retry_after_secs });
    }
    Ok(())
}

/// Widen the backoff window after a failed master-password verification.
///
/// The clock is read *here*, when the failure is finalised, rather than reusing
/// a timestamp sampled before the Argon2id derivation. Otherwise the window
/// would start one KDF-duration early and every configured delay would be
/// silently shortened by roughly a second (more on a slow device).
///
/// A failure to persist this is reported rather than swallowed: swallowing it
/// would leave the throttle switched off exactly when the app is under stress.
fn record_unlock_failure(conn: &rusqlite::Connection) -> Result<(), NexxError> {
    let mut meta = database::load_app_meta(conn)?;
    let failures = meta.unlock_fail_count.max(0) as u32 + 1;
    meta.unlock_fail_count = i64::from(failures);
    meta.unlock_locked_until = meta.unlock_policy().locked_until(now_unix(), failures);
    database::save_app_meta(conn, &meta)
}

/// Verify `password` against `header`'s master-password slot, throttled.
///
/// On success the failure counter is cleared and the unwrapped DEK returned. On
/// a wrong password the backoff window widens and the caller sees
/// [`NexxError::InvalidMasterPassword`] — indistinguishable, as everywhere else
/// in this codebase, from an AEAD failure.
pub(crate) fn verify_master_password_throttled(
    conn: &rusqlite::Connection,
    password: &[u8],
    header: &VaultHeader,
) -> Result<Zeroizing<[u8; 32]>, NexxError> {
    let slot_idx = master_slot_index(header)?;
    // A missing device key is not a guess: refuse before the throttle and
    // the KDF, so it neither costs a failure nor burns an Argon2id round.
    let device = slot_device_key(header.slots[slot_idx].slot_type)?;
    enforce_unlock_throttle(conn)?;

    let kek = master_kek(password, header, device.as_deref())?;
    let aad = slot_aad(header, slot_idx);

    match unwrap_dek(&kek, &header.slots[slot_idx], &aad) {
        Ok(dek) => {
            let mut meta = database::load_app_meta(conn)?;
            meta.clear_unlock_failures();
            database::save_app_meta(conn, &meta)?;
            Ok(dek)
        }
        Err(_) => {
            record_unlock_failure(conn)?;
            Err(NexxError::InvalidMasterPassword)
        }
    }
}

/// Index of the master-password slot (with or without a device key).
pub(crate) fn master_slot_index(header: &VaultHeader) -> Result<usize, NexxError> {
    header
        .slots
        .iter()
        .position(|s| device_key::is_master_slot(s.slot_type))
        .ok_or(NexxError::InvalidMasterPassword)
}

/// The device key a master slot of `slot_type` needs: `None` for a plain
/// master-password slot, [`NexxError::DeviceKeyMissing`] when one is needed
/// and none was provided.
pub(crate) fn slot_device_key(
    slot_type: u8,
) -> Result<Option<Zeroizing<[u8; device_key::DEVICE_KEY_LEN]>>, NexxError> {
    if slot_type != SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY {
        return Ok(None);
    }
    device_key::current()
        .map(Some)
        .ok_or(NexxError::DeviceKeyMissing)
}

/// The master-password KEK: Argon2id, with the device key mixed in when given.
pub(crate) fn master_kek(
    password: &[u8],
    header: &VaultHeader,
    device: Option<&[u8; device_key::DEVICE_KEY_LEN]>,
) -> Result<Zeroizing<[u8; 32]>, NexxError> {
    let kek = derive_kek(password, header)?;
    Ok(match device {
        Some(key) => device_key::combine(&kek, key),
        None => kek,
    })
}

/// Re-wraps the master slot of `header` (in place) under `password`, as a
/// plain or device-key slot depending on `device`. Fresh nonce.
pub(crate) fn rewrap_master_slot(
    header: &mut VaultHeader,
    dek: &[u8; 32],
    password: &[u8],
    device: Option<&[u8; device_key::DEVICE_KEY_LEN]>,
) -> Result<(), NexxError> {
    let idx = master_slot_index(header)?;
    header.slots[idx].slot_type = if device.is_some() {
        SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY
    } else {
        SLOT_TYPE_MASTER_PASSWORD
    };
    let mut nonce = [0u8; 24];
    generate_nonce_into(&mut nonce);
    header.slots[idx].nonce = nonce;
    let aad = slot_aad(header, idx);
    let kek = master_kek(password, header, device)?;
    header.slots[idx].wrapped_dek = wrap_dek_with_nonce(&kek, dek, &aad, nonce)?;
    Ok(())
}

/// Number of milliseconds the OS has been booted, or 0 when unavailable.
///
/// On Linux/Android this is read from the `btime` line of `/proc/stat` (kernel
/// boot time in Unix seconds, as reported since Linux 2.6). On other platforms
/// (e.g. macOS where the test suite runs) 0 is returned, meaning "no reboot
/// constraint can be enforced".
pub(crate) fn boot_time_ms() -> i64 {
    let btime = std::fs::read_to_string("/proc/stat").ok().and_then(|stat| {
        stat.lines()
            .find(|l| l.starts_with("btime"))
            .and_then(|l| l.split_whitespace().nth(1))
            .and_then(|v| v.parse::<i64>().ok())
    });
    btime.map(|secs| secs.saturating_mul(1000)).unwrap_or(0)
}

/// The raw 32-byte biometric secret as a zeroizing wrapper.
#[derive(Debug)]
pub(crate) struct BiometricSecret(Zeroizing<[u8; 32]>);

impl BiometricSecret {
    /// Generate a fresh biometric secret from `OsRng`.
    pub(crate) fn generate() -> Self {
        let mut secret = Zeroizing::new([0u8; 32]);
        OsRng.fill_bytes(secret.as_mut());
        BiometricSecret(secret)
    }

    pub(crate) fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

impl zeroize::ZeroizeOnDrop for BiometricSecret {}

/// Returns true if a valid vault (with a saved header) exists at `db_path`.
///
/// The check verifies both that the file exists AND that it contains a
/// vault header in `vault_meta`.  This prevents a stale or empty SQLite
/// file (e.g. created as a side-effect of opening the DB) from being
/// mistaken for a real vault.
pub fn vault_exists(db_path: String) -> bool {
    if !std::path::Path::new(&db_path).exists() {
        return false;
    }
    match database::open_db(&db_path) {
        Ok(conn) => database::load_header(&conn).is_ok(),
        Err(_) => false,
    }
}

/// Create a new vault at `db_path` protected by `master_password`.
///
/// The caller MUST zero `master_password` after this call returns.
///
/// AAD design: The AAD for the key slot wrapping is the serialised header
/// with the slot's nonce and wrapped_dek fields zeroed out. This binds the
/// DEK to the KDF parameters and salt (defeating parameter-downgrade attacks)
/// while remaining computable at unlock time before the DEK is known.
pub fn create_vault(db_path: String, master_password: Vec<u8>) -> Result<(), NexxError> {
    let master_password = Zeroizing::new(master_password);
    // Use vault_exists (header check) instead of Path::exists so that an
    // orphaned empty SQLite file left by a side-effect does not block vault
    // creation.
    if vault_exists(db_path.clone()) {
        return Err(NexxError::VaultAlreadyExists);
    }

    // Generate random KDF salt and nonce.
    let mut kdf_salt = [0u8; 16];
    OsRng.fill_bytes(&mut kdf_salt);
    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);

    // Build a v2 header with a zero-content placeholder master slot.
    let placeholder_slot = crate::vault::header::KeySlot {
        slot_id: 1,
        slot_type: SLOT_TYPE_MASTER_PASSWORD,
        nonce,                  // final nonce (already generated)
        wrapped_dek: [0u8; 48], // zeroed — filled in after wrap
    };
    let mut header = VaultHeader {
        format_version: FORMAT_VERSION_V2,
        profile: CRYPTO_PROFILE_ARGON2ID_V1,
        kdf_id: KDF_ID_ARGON2ID,
        kdf_memory_kib: DEFAULT_KDF_MEMORY_KIB,
        kdf_iterations: DEFAULT_KDF_ITERATIONS,
        kdf_parallelism: DEFAULT_KDF_PARALLELISM,
        kdf_salt,
        aead_id: AEAD_ID_XCHACHA20_POLY1305,
        slots: vec![placeholder_slot],
    };

    // v2 slot AAD = stable header config prefix + slot index.
    let aad_bytes = slot_aad(&header, 0);

    // Derive KEK from master password.
    let kek: Zeroizing<[u8; 32]> = derive_kek(&master_password, &header)?;

    // Generate fresh DEK.
    let dek: Zeroizing<[u8; 32]> = generate_dek();

    // Wrap the DEK using the pre-generated nonce and stable AAD.
    let wrapped_ct = wrap_dek_with_nonce(&kek, &dek, &aad_bytes, nonce)?;

    // Patch the slot's wrapped_dek with the real ciphertext.
    header.slots[0].wrapped_dek = wrapped_ct;

    let header_bytes = header.to_bytes(); // now has real wrapped_dek

    // Open as a v2 database, save the header and an empty padded manifest.
    let conn = database::open_db_v2(&vault_db_path(&db_path))?;
    database::save_header(&conn, &header_bytes)?;

    let manifest = ManifestV2::new();
    let (m_nonce, m_ct) = encrypt_manifest_v2(&dek, &header_bytes, &manifest)?;
    database::save_manifest_v2(&conn, &m_nonce, &m_ct)?;

    // Initialise the single app_meta row (defaults: 14-day re-verify interval).
    database::ensure_app_meta(&conn)?;

    Ok(())
}

/// Unlock the vault at `db_path` with `master_password`.
///
/// On success, the DEK is stored in `VAULT_STATE` and the master-password
/// unlock timestamp is recorded for the re-verification policy. The caller
/// MUST zero `master_password` after this call returns.
/// Unlock the vault at `db_path` with `master_password`.
///
/// On success, the DEK is stored in `VAULT_STATE` and the master-password
/// unlock timestamp is recorded for the re-verification policy. The caller
/// MUST zero `master_password` after this call returns.
///
/// Throttled: while a backoff window is open this returns
/// [`NexxError::UnlockThrottled`] *without* deriving a key, and a wrong
/// password widens that window. See `crate::vault::throttle`.
pub fn unlock_vault(db_path: String, master_password: Vec<u8>) -> Result<(), NexxError> {
    let master_password = Zeroizing::new(master_password);
    let conn = database::open_db(&vault_db_path(&db_path))?;
    let now = now_unix();

    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    verify_schema_consistency(&conn, &header)?;

    let dek = verify_master_password_throttled(&conn, &master_password, &header)?;

    // Decrypt and verify the manifest + records for this format.
    let v2_envelopes = verify_vault_integrity(&conn, &header, &header_bytes, &dek)?;

    // Record the master-password unlock time (re-verification policy). The
    // failure counter was already cleared by the verification above.
    let mut meta = database::load_app_meta(&conn)?;
    meta.last_master_unlock_at = now;
    database::save_app_meta(&conn, &meta)?;

    if !header_is_v2(&header) {
        drop(conn);
        if let Err(error) = migrate_vault_to_v2(db_path.clone(), master_password.to_vec()) {
            debug_eprintln!("[vault] deferred v1-to-v2 migration after unlock: {error}");
        }
    }

    // Store session.
    state::set_session(VaultSession::new(
        dek,
        std::path::PathBuf::from(&db_path),
        SessionOrigin::MasterPassword,
    ));

    // Housekeeping: a record trashed more than 30 days ago is purged the next
    // time the vault is opened. Best-effort — a purge failure must never turn
    // a successful unlock into an error.
    let _ = purge_expired_trash_with_envelopes(v2_envelopes.as_deref());
    warm_caches_after_unlock();

    Ok(())
}

/// Migrate a v1 vault to the v2 format (`docs/vault-format.md` §8.7).
///
/// Requires the master password. Reads and decrypts every v1 record under the
/// v1 AAD, then rewrites the header, records, and manifest in v2 form inside a
/// single transaction. A pre-migration backup is taken with `VACUUM INTO` next
/// to the vault and removed only on success; a failed migration rolls back,
/// leaving the original v1 vault intact, and leaves the backup in place.
///
/// A `VACUUM` after commit rewrites the database file so the freed v1 pages
/// (which held the old ciphertexts and header) are not left recoverable.
///
/// Biometric slot 2, if present, is **dropped**: re-wrapping it requires the
/// Keystore-sealed secret S, which never enters Rust. The user must re-enrol.
///
/// This is idempotent: calling it on an already-v2 vault is a no-op.
pub fn migrate_vault_to_v2(db_path: String, master_password: Vec<u8>) -> Result<(), NexxError> {
    let master_password = Zeroizing::new(master_password);
    let path = vault_db_path(&db_path);
    let mut conn = database::open_db(&path)?;

    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    if header_is_v2(&header) {
        return Ok(()); // Already migrated.
    }
    verify_schema_consistency(&conn, &header)?;

    // Verify the master password and unwrap the DEK under the v1 AAD.
    // Throttled like every other master-password verification path.
    let slot0_idx = master_slot_index(&header)?;
    let dek = verify_master_password_throttled(&conn, &master_password, &header)?;

    // Decrypt and integrity-verify the v1 manifest and every record.
    let (_, m_nonce_bytes, m_ct) = database::load_manifest(&conn)?;
    let m_nonce: [u8; 24] = m_nonce_bytes
        .try_into()
        .map_err(|_| NexxError::CryptoError("Manifest nonce size".into()))?;
    let manifest_v1 = decrypt_manifest(&dek, &header_bytes, &m_nonce, &m_ct)?;
    let raw_v1 = database::load_all_records(&conn)?;
    verify_manifest(&manifest_v1, &raw_v1)?;

    let mut plaintexts = Vec::with_capacity(raw_v1.len());
    for raw in &raw_v1 {
        let nonce: [u8; 24] = raw
            .nonce
            .as_slice()
            .try_into()
            .map_err(|_| NexxError::CryptoError("Record nonce size".into()))?;
        let pt = decrypt_record(
            &dek,
            &header_bytes,
            &raw.uuid,
            raw.record_version as u32,
            &nonce,
            &raw.ciphertext,
        )?;
        plaintexts.push(pt);
    }

    // Build the v2 header with a single master slot, re-wrapped under the v2
    // AAD. Biometric and any other slots are intentionally not carried over.
    let mut master_slot = header.slots[slot0_idx].clone();
    master_slot.slot_id = 1;
    let mut new_header = VaultHeader::new_v2(
        header.kdf_id,
        header.kdf_memory_kib,
        header.kdf_iterations,
        header.kdf_parallelism,
        header.kdf_salt,
        header.aead_id,
        vec![master_slot],
    )?;

    let mut new_nonce = [0u8; 24];
    generate_nonce_into(&mut new_nonce);
    new_header.slots[0].nonce = new_nonce;
    let new_aad = slot_aad(&new_header, 0);

    let new_kek: Zeroizing<[u8; 32]> = derive_kek(&master_password, &new_header)?;
    let new_wrapped = wrap_dek_with_nonce(&new_kek, &dek, &new_aad, new_nonce)?;
    new_header.slots[0].wrapped_dek = new_wrapped;
    let new_header_bytes = new_header.to_bytes();
    // new_kek zeroized on drop.

    // Consistent pre-migration snapshot (must run outside a transaction).
    let backup_path = format!("{}.v1.bak", path);
    let _ = std::fs::remove_file(&backup_path);
    database::backup_to(&conn, &backup_path)?;

    // Rewrite everything in a single transaction.
    let tx = database::write_tx(&mut conn)?;
    database::drop_format_tables(&tx)?;
    database::create_v2_schema(&tx)?;
    database::set_schema_version(&tx, database::SCHEMA_VERSION_V2)?;
    database::save_header(&tx, &new_header_bytes)?;

    let mut manifest_v2 = ManifestV2::new();
    manifest_v2.manifest_version = manifest_v1.manifest_version;
    for pt in &plaintexts {
        let rid = database::insert_envelope(&tx, &[])?;
        let envelope = encrypt_record_v2(&dek, &new_header_bytes, rid as u64, pt)?;
        database::update_envelope(&tx, rid, &envelope)?;
        manifest_v2.entries.push(ManifestEntryV2 {
            rid: rid as u64,
            envelope_hash: blake3::hash(&envelope).to_hex().to_string(),
            attachments: Vec::new(),
        });
    }

    let (new_m_nonce, new_m_ct) = encrypt_manifest_v2(&dek, &new_header_bytes, &manifest_v2)?;
    database::save_manifest_v2(&tx, &new_m_nonce, &new_m_ct)?;

    // Biometric slot was dropped; its Keystore blob is now stale.
    database::clear_biometric_meta(&tx)?;
    tx.commit()?;

    // Rewrite the file to scrub freed v1 pages, then drop the backup.
    database::vacuum(&conn)?;
    let _ = std::fs::remove_file(&backup_path);

    Ok(())
}

/// Lock the vault: zeroize the DEK and clear the session.
pub fn lock_vault() -> Result<(), NexxError> {
    state::clear_session();
    Ok(())
}

/// Returns true if the vault is currently unlocked.
pub fn is_unlocked() -> bool {
    state::is_unlocked()
}

/// Configures the Rust-owned auto-lock policy.
///
/// `timeout_seconds`: `0` = immediate on background, `> 0` = seconds,
/// `-2` = on device lock only, `-1` = never auto-lock.
pub fn vault_set_lock_policy(timeout_seconds: i64, lock_on_screen_lock: bool) {
    state::set_lock_policy(timeout_seconds, lock_on_screen_lock);
}

/// Restarts the foreground inactivity deadline on user interaction.
pub fn vault_note_activity() {
    state::note_activity();
}

/// Marks the app as backgrounded. Locks immediately when configured with `0`
/// and no active grace window. Returns `true` if still unlocked.
pub fn vault_note_background() -> bool {
    state::note_background()
}

/// Marks the app as foregrounded after checking expiry first. Locks and
/// returns `false` if expired while suspended; otherwise opens a fresh
/// foreground window and returns `true`.
pub fn vault_note_foreground() -> bool {
    state::note_foreground()
}

/// Handles a device/screen lock or system sleep event. Returns `true` if the
/// vault is locked afterwards, `false` if it remained unlocked.
pub fn vault_on_device_locked() -> bool {
    state::on_device_locked()
}

/// Monotonic counter incremented on every lock (explicit or lazy expiry).
pub fn vault_lock_epoch() -> u64 {
    state::lock_epoch()
}

/// Extends the active grace window (capped at 30 seconds) for in-flight
/// autofill/passkey ceremonies or dirty-editor protection.
pub fn vault_extend_grace(ms: u64) {
    state::extend_grace(ms);
}

/// Change the master password. The old password must be correct.
/// On success, the vault's master-password key slot is re-wrapped with the new
/// KEK. The DEK does not change — no record re-encryption needed.
///
/// In the **v1** format the biometric slot's AAD is built by truncating the
/// header at the target slot and zeroing its wrapped DEK, so re-wrapping the
/// master slot (lower index) invalidates biometric slot 2. v1 rotation
/// therefore removes biometric slot 2 and the stale `biometric_meta` blob; the
/// user must re-enrol.
///
/// In the **v2** format the slot AAD is `header[0..28] || slot_index`, which is
/// independent of other slots' wrapped DEKs. Rotation re-wraps only the master
/// slot and leaves biometric slot 2 and its `biometric_meta` intact.
///
/// Records and the manifest are unaffected in both formats (both are bound to
/// the header config bytes, which do not change).
pub fn change_master_password(
    db_path: String,
    old_password: Vec<u8>,
    new_password: Vec<u8>,
) -> Result<(), NexxError> {
    let old_password = Zeroizing::new(old_password);
    let new_password = Zeroizing::new(new_password);
    // Perform the rotation atomically. Record ciphertexts are authenticated
    // against the header config bytes, which are unchanged by this operation,
    // so records are not rewritten.
    let mut conn = database::open_db(&vault_db_path(&db_path))?;

    // Verify the old password *outside* the rotation transaction. The throttle
    // accounting writes `app_meta`; run inside the transaction, a wrong password
    // would roll that write back as the transaction unwinds — leaving this path
    // usable as an unthrottled guessing oracle.
    let header_bytes = database::load_header(&conn)?;
    let old_header = VaultHeader::from_bytes(&header_bytes)?;
    let dek = verify_master_password_throttled(&conn, &old_password, &old_header)?;

    let tx = database::write_tx(&mut conn)?;

    // Build the new header: the master slot is re-wrapped with a fresh nonce.
    // v1 also drops any biometric slot (AAD coupling); v2 keeps it.
    let mut new_header = old_header.clone();
    if !header_is_v2(&old_header) {
        new_header
            .slots
            .retain(|s| s.slot_type != SLOT_TYPE_ANDROID_KEYSTORE);
    }
    // A device-key slot stays one: the verification above proved the key.
    let device = slot_device_key(new_header.slots[master_slot_index(&new_header)?].slot_type)?;
    rewrap_master_slot(&mut new_header, &dek, &new_password, device.as_deref())?;
    let new_header_bytes = new_header.to_bytes();
    // The DEK is unchanged by rotation, so an open session stays valid.

    // Persist the new header; for v1, drop the stale biometric blob if biometric
    // slot 2 was removed (the Keystore key is deleted by the Flutter layer via
    // the platform channel).
    database::save_header(&tx, &new_header_bytes)?;
    if !header_is_v2(&old_header)
        && old_header
            .slots
            .iter()
            .any(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE)
    {
        database::clear_biometric_meta(&tx)?;
    }
    tx.commit()?;
    // dek, old_kek, new_kek zeroized on drop.

    Ok(())
}

/// The tunable unlock-attempt throttling policy. See `crate::vault::throttle`.
///
/// Values are clamped by Rust on the way in, so an out-of-range setting can
/// never disable the throttle; read the policy back after setting it to see
/// what was actually stored.
#[derive(Debug, Clone, Copy)]
pub struct UnlockPolicyConfig {
    /// Consecutive failed attempts allowed with no delay at all.
    pub free_attempts: i32,
    /// Delay after the first failure past the grace window, in seconds.
    pub base_delay_secs: i64,
    /// Ceiling for the backoff delay, in seconds.
    pub max_delay_secs: i64,
}

impl From<throttle::UnlockPolicy> for UnlockPolicyConfig {
    fn from(policy: throttle::UnlockPolicy) -> Self {
        Self {
            free_attempts: policy.free_attempts as i32,
            base_delay_secs: policy.base_delay_secs as i64,
            max_delay_secs: policy.max_delay_secs as i64,
        }
    }
}

impl From<UnlockPolicyConfig> for throttle::UnlockPolicy {
    fn from(config: UnlockPolicyConfig) -> Self {
        throttle::UnlockPolicy {
            free_attempts: config.free_attempts.max(0) as u32,
            base_delay_secs: config.base_delay_secs.max(0) as u64,
            max_delay_secs: config.max_delay_secs.max(0) as u64,
        }
        .normalized()
    }
}

/// The current lockout state, for display on the unlock screen.
#[derive(Debug, Clone, Copy)]
pub struct UnlockThrottleState {
    /// Consecutive failed verifications so far.
    pub failed_attempts: i32,
    /// Unix seconds before which attempts are refused; 0 = not throttled.
    pub locked_until: i64,
    /// Seconds remaining before the next attempt is accepted (0 = now).
    pub retry_after_secs: i64,
    /// Attempts left before a delay begins.
    pub free_attempts_remaining: i32,
    /// The policy in force.
    pub policy: UnlockPolicyConfig,
}

/// The unlock-throttling policy in force for the registered vault.
///
/// Readable while locked: it holds no secrets, and the unlock screen needs it
/// to explain the countdown.
pub fn unlock_policy() -> Result<UnlockPolicyConfig, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    Ok(unlock_policy_for(&conn)?.into())
}

/// Replace the unlock-throttling policy.
///
/// **Requires an unlocked session.** The policy lives in the plaintext
/// `app_meta` row, so without this gate anyone able to drive the UI at a locked
/// vault could raise `free_attempts` and switch the throttle off — defeating
/// precisely what it exists to protect. Requiring the master password to weaken
/// the master-password throttle costs nothing legitimate: the only caller is the
/// settings screen, and a user there is unlocked by definition.
pub fn set_unlock_policy(policy: UnlockPolicyConfig) -> Result<(), NexxError> {
    let policy: throttle::UnlockPolicy = policy.into();
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let mut meta = database::load_app_meta(&conn)?;
        meta.set_unlock_policy(policy);
        database::save_app_meta(&conn, &meta)?;
        Ok(())
    })
}

/// Current lockout state for the registered vault.
///
/// Readable while locked, so the unlock screen can say "try again in N s"
/// instead of reporting a wrong password for an attempt that never ran.
pub fn unlock_throttle_state() -> Result<UnlockThrottleState, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;
    let policy = meta.unlock_policy();
    let failures = meta.unlock_fail_count.max(0) as u32;
    Ok(UnlockThrottleState {
        failed_attempts: failures as i32,
        locked_until: meta.unlock_locked_until,
        retry_after_secs: policy.retry_after_secs(now_unix(), meta.unlock_locked_until) as i64,
        free_attempts_remaining: policy.free_attempts_remaining(failures) as i32,
        policy: policy.into(),
    })
}

/// Called once by the Flutter layer to initialise the Rust bridge.
/// No sensitive state is set up here. Vault state is managed separately.
pub fn init_app() {
    // Nothing to initialise at startup. Intentionally empty.
}

/// Returns the core library version string.
pub fn core_version() -> String {
    "NexxPass Rust Core 0.1.0".to_string()
}

/// Global path of the active vault database, registered by the Flutter layer
/// once at startup via [`set_db_path`].
///
/// Locked-state queries (biometric enrolment state, re-verification policy,
/// biometric unlock) need the database path *before* any session exists. The
/// value is mutable (last write wins) so the test suite can exercise these
/// paths against per-test databases; the Flutter layer sets it once.
static VAULT_DB_PATH: Mutex<Option<PathBuf>> = Mutex::new(None);

/// Register (or update) the vault database path.
pub fn set_db_path(path: String) {
    if let Ok(mut guard) = VAULT_DB_PATH.lock() {
        *guard = Some(PathBuf::from(path));
    }
}

/// The currently registered vault database path.
pub(crate) fn db_path() -> Result<PathBuf, NexxError> {
    let guard = VAULT_DB_PATH.lock().map_err(|_| NexxError::VaultNotFound)?;
    guard.clone().ok_or(NexxError::VaultNotFound)
}

pub(crate) fn vault_db_path(db_path: &str) -> String {
    db_path.to_string()
}
