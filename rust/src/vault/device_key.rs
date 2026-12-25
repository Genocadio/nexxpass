//! Device Secret Key: an optional second secret mixed into the master
//! password's key (`docs/vault-format.md` §10).
//!
//! With it on, the master-password slot has type
//! [`SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY`] and its KEK is
//!
//! ```text
//! KEK = BLAKE3-derive_key(CONTEXT, Argon2id(password, salt) || device_key)
//! ```
//!
//! The 32-byte device key is random, generated here, and kept by the
//! platform (Keychain on macOS, Keystore-sealed prefs on Android), never in
//! the vault file or a backup. A copied vault file alone is then useless to
//! a password guesser, however weak the password.
//!
//! The platform hands the key to Rust with [`provide`] before any
//! master-password check; it stays in this process (zeroized on replace or
//! [`forget`]), so every unlock surface sharing the process sees it.
//!
//! Tampering cannot weaken this: the slot type only selects the derivation.
//! Flipping it to plain master-password makes the KEK wrong and the unwrap
//! fail, exactly like a wrong password.

use rand::rngs::OsRng;
use rand::RngCore;
use std::sync::Mutex;
use zeroize::Zeroizing;

use crate::errors::NexxError;
use crate::vault::header::{SLOT_TYPE_MASTER_PASSWORD, SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY};

/// Domain separation for the combined KEK.
const CONTEXT: &str = "NexxPass 2026-12 master password + device secret key KEK";

/// Length of a device key in bytes.
pub const DEVICE_KEY_LEN: usize = 32;

static DEVICE_KEY: Mutex<Option<Zeroizing<[u8; DEVICE_KEY_LEN]>>> = Mutex::new(None);

/// A fresh random device key.
pub fn generate() -> Zeroizing<[u8; DEVICE_KEY_LEN]> {
    let mut key = Zeroizing::new([0u8; DEVICE_KEY_LEN]);
    OsRng.fill_bytes(key.as_mut());
    key
}

/// Parses a device key; refuses any length but 32 bytes.
pub fn parse(bytes: &[u8]) -> Result<Zeroizing<[u8; DEVICE_KEY_LEN]>, NexxError> {
    let arr: [u8; DEVICE_KEY_LEN] = bytes
        .try_into()
        .map_err(|_| NexxError::CryptoError("Device key must be 32 bytes".into()))?;
    Ok(Zeroizing::new(arr))
}

/// Keeps `key` for later master-password checks in this process.
pub fn provide(key: Zeroizing<[u8; DEVICE_KEY_LEN]>) {
    if let Ok(mut slot) = DEVICE_KEY.lock() {
        *slot = Some(key);
    }
}

/// Drops the kept device key.
pub fn forget() {
    if let Ok(mut slot) = DEVICE_KEY.lock() {
        *slot = None;
    }
}

/// A copy of the kept device key, if any.
pub fn current() -> Option<Zeroizing<[u8; DEVICE_KEY_LEN]>> {
    DEVICE_KEY
        .lock()
        .ok()
        .and_then(|slot| slot.as_ref().map(|k| Zeroizing::new(**k)))
}

/// Whether `slot_type` is a master-password slot (with or without a device key).
pub fn is_master_slot(slot_type: u8) -> bool {
    slot_type == SLOT_TYPE_MASTER_PASSWORD || slot_type == SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY
}

/// Mixes the device key into an Argon2id output.
pub fn combine(password_kek: &[u8; 32], device_key: &[u8; DEVICE_KEY_LEN]) -> Zeroizing<[u8; 32]> {
    let mut hasher = blake3::Hasher::new_derive_key(CONTEXT);
    hasher.update(password_kek);
    hasher.update(device_key);
    Zeroizing::new(*hasher.finalize().as_bytes())
}
