//! Device Secret Key: switching it on and off, and handing it to Rust.
//! The design is in `crate::vault::device_key`.
//!
//! Turning it on is two-phase so the vault can never need a key that was not
//! stored: Dart calls [`generate_device_key`], stores the key with the
//! platform and reads it back, and only then calls [`enable_device_key`].

use zeroize::Zeroizing;

use super::vault::{
    db_path, master_slot_index, rewrap_master_slot, vault_db_path, verify_master_password_throttled,
};
use crate::database;
use crate::errors::NexxError;
use crate::vault::device_key;
use crate::vault::header::{VaultHeader, SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY};
use crate::vault::state;

fn open_header() -> Result<(rusqlite::Connection, VaultHeader), NexxError> {
    let path = db_path()?;
    let conn = database::open_db(&vault_db_path(path.to_str().unwrap_or_default()))?;
    let header = VaultHeader::from_bytes(&database::load_header(&conn)?)?;
    Ok((conn, header))
}

/// Whether the vault's master password needs this device's Secret Key.
/// A locked-state query: needs only [`super::vault::set_db_path`].
pub fn device_key_required() -> Result<bool, NexxError> {
    let (_, header) = open_header()?;
    let idx = master_slot_index(&header)?;
    Ok(header.slots[idx].slot_type == SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY)
}

/// Hands the stored device key to Rust for later master-password checks.
/// Refuses anything but 32 bytes.
pub fn provide_device_key(key: Vec<u8>) -> Result<(), NexxError> {
    let key = Zeroizing::new(key);
    device_key::provide(device_key::parse(&key)?);
    Ok(())
}

/// Drops the device key Rust holds.
pub fn forget_device_key() {
    device_key::forget();
}

/// A fresh random device key, for Dart to store before [`enable_device_key`].
/// The caller must zero it after storing it.
pub fn generate_device_key() -> Vec<u8> {
    device_key::generate().to_vec()
}

/// Mixes `key` into the master password's slot. Needs the vault unlocked
/// and the master password. Refuses while the device key is already on
/// (turn it off first), so a stored key is never silently replaced.
pub fn enable_device_key(master_password: Vec<u8>, key: Vec<u8>) -> Result<(), NexxError> {
    let master_password = Zeroizing::new(master_password);
    let key = device_key::parse(&Zeroizing::new(key))?;
    if !state::is_unlocked() {
        return Err(NexxError::VaultLocked);
    }
    let (conn, header) = open_header()?;
    let idx = master_slot_index(&header)?;
    if header.slots[idx].slot_type == SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY {
        return Err(NexxError::CryptoError(
            "The device Secret Key is already on".into(),
        ));
    }
    let dek = verify_master_password_throttled(&conn, &master_password, &header)?;
    let mut new_header = header;
    rewrap_master_slot(&mut new_header, &dek, &master_password, Some(&key))?;
    database::save_header(&conn, &new_header.to_bytes())?;
    device_key::provide(key);
    Ok(())
}

/// Takes the device key out of the master password's slot. Needs the vault
/// unlocked, the master password, and the current device key.
pub fn disable_device_key(master_password: Vec<u8>) -> Result<(), NexxError> {
    let master_password = Zeroizing::new(master_password);
    if !state::is_unlocked() {
        return Err(NexxError::VaultLocked);
    }
    let (conn, header) = open_header()?;
    let idx = master_slot_index(&header)?;
    if header.slots[idx].slot_type != SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY {
        return Ok(());
    }
    let dek = verify_master_password_throttled(&conn, &master_password, &header)?;
    let mut new_header = header;
    rewrap_master_slot(&mut new_header, &dek, &master_password, None)?;
    database::save_header(&conn, &new_header.to_bytes())?;
    device_key::forget();
    Ok(())
}
