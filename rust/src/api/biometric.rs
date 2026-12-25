//! Biometric unlock slot.

use zeroize::Zeroizing;

use super::internal::{now_unix, slot_aad, verify_schema_consistency, verify_vault_integrity};
use super::record_cache::warm_caches_after_unlock;
use super::trash::purge_expired_trash_with_envelopes;
use super::vault::{
    boot_time_ms, db_path, vault_db_path, verify_master_password_throttled, BiometricSecret,
};
use crate::database::{self, BiometricMetaRow};
use crate::errors::NexxError;
use crate::vault::crypto::{generate_nonce_into, unwrap_dek, wrap_dek_with_nonce};
use crate::vault::header::{header_aad_for_slot, VaultHeader, SLOT_TYPE_ANDROID_KEYSTORE};
use crate::vault::state::{self, SessionOrigin, VaultSession};

/// Non-secret biometric enrolment metadata, as stored in `biometric_meta`.
///
/// `gcm_iv` and `wrapped_secret` are the Android Keystore AES-256-GCM seal of
/// the biometric secret S. They are useless without the (non-exportable)
/// Keystore key, so crossing the bridge is safe. S itself NEVER crosses this
/// struct — it is returned by [`enroll_biometric_slot`] exactly once.
#[derive(Debug, Clone)]
pub struct BiometricMeta {
    pub key_alias: String,
    pub gcm_iv: Vec<u8>,
    pub wrapped_secret: Vec<u8>,
    pub enrolled_at: i64,
    pub backing: String,
}

/// Returns true if biometric slot 2 is present in the vault header.
///
/// This is a locked-state query (no session required), so the DB path must
/// have been registered via [`set_db_path`].
pub fn biometric_slot_exists() -> Result<bool, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    Ok(header
        .slots
        .iter()
        .any(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE))
}

/// Enrol biometric unlock.
///
/// Verifies `master_password`, generates a fresh biometric secret S, wraps the
/// DEK with S into key slot 2, and returns S **exactly once**. The caller
/// (Kotlin via the channel) wraps S in the Android Keystore and never returns
/// it. If any step fails the header is restored, leaving no half-enrolled
/// state.
///
/// This is the ONLY function in the codebase that returns key-adjacent
/// material across the bridge.
///
/// The caller MUST zero the returned bytes after use.
pub fn enroll_biometric_slot(master_password: Vec<u8>) -> Result<Vec<u8>, NexxError> {
    let master_password = Zeroizing::new(master_password);
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;

    let original_header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&original_header_bytes)?;

    // Verify the master password and unwrap the DEK. Enrolment is a
    // master-password verification like any other, so it shares the throttle —
    // otherwise it would be the way around it.
    let dek = verify_master_password_throttled(&conn, &master_password, &header)?;

    // Generate the biometric secret.
    let secret = BiometricSecret::generate();

    // Build the header with slot 2 (replace any existing slot 2 in place so a
    // second enrolment does not append a third slot).
    let mut new_header = header.clone();
    let slot2_idx = match new_header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE)
    {
        Some(i) => i,
        None => {
            new_header.slots.push(crate::vault::header::KeySlot {
                slot_id: 2,
                slot_type: SLOT_TYPE_ANDROID_KEYSTORE,
                nonce: [0u8; 24],
                wrapped_dek: [0u8; 48],
            });
            new_header.slots.len() - 1
        }
    };

    // Wrap the DEK with S under the stable slot AAD (higher slots dropped,
    // this slot's wrapped_dek zeroed). The real nonce must be in place BEFORE
    // the AAD is computed, or the unlock-time AAD will differ.
    let mut nonce = [0u8; 24];
    generate_nonce_into(&mut nonce);
    new_header.slots[slot2_idx].slot_id = 2;
    new_header.slots[slot2_idx].nonce = nonce;
    let aad2 = header_aad_for_slot(&new_header, slot2_idx);
    let wrapped = wrap_dek_with_nonce(secret.as_bytes(), &dek, &aad2, nonce)?;

    new_header.slots[slot2_idx].wrapped_dek = wrapped;
    let new_header_bytes = new_header.to_bytes();

    // Write-or-rollback: on any error restore the original header so the vault
    // never holds a partially enrolled slot 2.
    let result = database::save_header(&conn, &new_header_bytes);
    if let Err(e) = result {
        let _ = database::save_header(&conn, &original_header_bytes);
        return Err(e);
    }

    let out = secret.as_bytes().to_vec();
    // `secret` is zeroized when it drops here.
    Ok(out)
}

/// Unlock the vault using the biometric secret S returned by the Keystore.
///
/// Unwraps the DEK from key slot 2 with S (used as the KEK) and opens a session
/// identical to the master-password path. S is zeroized afterwards. The caller
/// (Kotlin/Dart) must also overwrite its own copy.
///
/// Auth failures — wrong S, or no slot 2 present — surface as
/// `InvalidMasterPassword`, indistinguishable from the master-password path.
///
/// Deliberately **not** throttled. S is 32 bytes drawn from `OsRng` on this
/// device, so there is no guessing space for a backoff to slow down; obtaining
/// S at all requires a live biometric prompt gated in the Keystore, which the
/// platform throttles on its own. The two counters stay independent: a vault
/// throttled against master-password guessing still opens by biometric, and a
/// wrong S never advances the master-password counter.
pub fn unlock_with_biometric_secret(secret: Vec<u8>) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    if requires_master_password()? {
        return Err(NexxError::InvalidMasterPassword);
    }
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    verify_schema_consistency(&conn, &header)?;

    let slot_idx = header
        .slots
        .iter()
        .position(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE)
        .ok_or(NexxError::InvalidMasterPassword)?;
    let slot = &header.slots[slot_idx];
    let aad = slot_aad(&header, slot_idx);

    if secret.len() != 32 {
        return Err(NexxError::InvalidMasterPassword);
    }
    let mut s_bytes = Zeroizing::new([0u8; 32]);
    s_bytes.copy_from_slice(&secret);

    let dek = unwrap_dek(&s_bytes, slot, &aad)?;
    // s_bytes zeroized on drop.

    // Decrypt and verify the manifest + records for this format.
    let v2_envelopes = verify_vault_integrity(&conn, &header, &header_bytes, &dek)?;

    state::set_session(VaultSession::new(dek, path, SessionOrigin::BiometricSecret));

    let _ = purge_expired_trash_with_envelopes(v2_envelopes.as_deref());
    warm_caches_after_unlock();

    Ok(())
}

/// Disable biometric unlock: zero and remove key slot 2 from the header and
/// clear the `biometric_meta` blob.
///
/// Does NOT require the master password — turning a convenience off is never
/// gated. The Keystore key itself is deleted by the Flutter layer via the
/// platform channel.
pub fn remove_biometric_slot() -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;

    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    if !header
        .slots
        .iter()
        .any(|s| s.slot_type == SLOT_TYPE_ANDROID_KEYSTORE)
    {
        return Ok(()); // Nothing to remove — idempotent.
    }

    let mut new_header = header.clone();
    new_header
        .slots
        .retain(|s| s.slot_type != SLOT_TYPE_ANDROID_KEYSTORE);
    // Slot content is ciphertext, not key material, so no explicit wipe is
    // required for the dropped slot.
    let new_header_bytes = new_header.to_bytes();
    database::save_header(&conn, &new_header_bytes)?;
    database::clear_biometric_meta(&conn)?;

    Ok(())
}

/// Unix seconds of the last successful master-password unlock, or 0 if the
/// vault has never been unlocked by master password on this install.
///
/// Only this timestamp is stored for the re-verification policy — never the
/// password or anything derived from it.
pub fn last_master_unlock_timestamp() -> Result<i64, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;
    Ok(meta.last_master_unlock_at)
}

/// True if the master password — not a biometric — must be used for this unlock.
///
/// Required when (re-verification policy, Task 3 §6):
///   - the vault has never been unlocked by master password on this install
///   - the device has rebooted since the last master-password unlock
///   - the configured interval (7/14/30 days) has elapsed since the last
///     master-password unlock
///
/// On platforms where boot time cannot be determined (non-Linux, such as the
/// macOS test host), the reboot clause simply does not apply.
pub fn requires_master_password() -> Result<bool, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;

    if meta.last_master_unlock_at <= 0 {
        return Ok(true); // Never unlocked by master password.
    }

    let boot = boot_time_ms() / 1000; // seconds
    if boot > 0 && meta.last_master_unlock_at < boot {
        return Ok(true); // Device rebooted since the last master unlock.
    }

    let interval_secs = meta.reverify_interval_days.saturating_mul(86_400);
    if meta.last_master_unlock_at.saturating_add(interval_secs) < now_unix() {
        return Ok(true); // Interval elapsed.
    }

    Ok(false)
}

/// Persist the non-secret Keystore blob (IV + wrapped S + backing) for a new
/// enrolment. Called by the Flutter layer after the Kotlin side seals S.
pub fn save_biometric_meta(
    key_alias: String,
    gcm_iv: Vec<u8>,
    wrapped_secret: Vec<u8>,
    enrolled_at: i64,
    backing: String,
) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::save_biometric_meta(
        &conn,
        &BiometricMetaRow {
            key_alias,
            gcm_iv,
            wrapped_secret,
            enrolled_at,
            backing,
        },
    )?;
    Ok(())
}

/// Load the stored non-secret Keystore blob for biometric unlock, if any.
pub fn load_biometric_meta() -> Result<Option<BiometricMeta>, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    match database::load_biometric_meta(&conn)? {
        Some(row) => Ok(Some(BiometricMeta {
            key_alias: row.key_alias,
            gcm_iv: row.gcm_iv,
            wrapped_secret: row.wrapped_secret,
            enrolled_at: row.enrolled_at,
            backing: row.backing,
        })),
        None => Ok(None),
    }
}

/// Clear the stored non-secret Keystore blob (used during invalidation /
/// teardown alongside Kotlin-side `destroy()`).
pub fn clear_biometric_meta() -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    database::clear_biometric_meta(&conn)?;
    Ok(())
}

/// The configured master-password re-verification interval in days (7/14/30).
pub fn reverification_interval_days() -> Result<i32, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;
    Ok(meta.reverify_interval_days as i32)
}

/// Set the master-password re-verification interval in days.
pub fn set_reverification_interval_days(days: i32) -> Result<(), NexxError> {
    let days = days.clamp(7, 30) as i64;
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let mut meta = database::load_app_meta(&conn)?;
    meta.reverify_interval_days = days;
    database::save_app_meta(&conn, &meta)?;
    Ok(())
}

/// Whether the device credential (PIN/pattern) may gate the Keystore key in
/// place of a biometric. Default: false.
pub fn pin_fallback_enabled() -> Result<bool, NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let meta = database::load_app_meta(&conn)?;
    Ok(meta.pin_fallback_enabled != 0)
}

/// Enable or disable device-PIN fallback for future biometric enrolments.
pub fn set_pin_fallback_enabled(enabled: bool) -> Result<(), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let mut meta = database::load_app_meta(&conn)?;
    meta.pin_fallback_enabled = i64::from(enabled);
    database::save_app_meta(&conn, &meta)?;
    Ok(())
}
