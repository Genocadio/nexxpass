//! Global unlocked-session state.
//!
//! The DEK (Data Encryption Key) lives *only* in this module's `VAULT_STATE`
//! Mutex for the duration of an unlocked session. It never crosses the bridge.
//!
//! On lock, the DEK is explicitly zeroized before being dropped.
//!
//! A session opened by biometric secret is byte-for-byte identical to one
//! opened by master password — same DEK, same guarantees. [`SessionOrigin`] is
//! recorded only so the API boundary can reason about how the session began.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Mutex;
use zeroize::Zeroizing;

use crate::errors::NexxError;

/// How the current session was unlocked.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionOrigin {
    /// Unlocked by verifying the master password (Argon2id → KEK).
    MasterPassword,
    /// Unlocked by unwrapping key slot 2 with the biometric secret.
    BiometricSecret,
}

/// An active unlocked vault session.
pub struct VaultSession {
    /// The 32-byte Data Encryption Key, zeroized on drop.
    pub dek: Zeroizing<[u8; 32]>,
    /// Path to the SQLite vault database.
    pub db_path: PathBuf,
    /// How this session was opened. Does not affect security semantics.
    pub origin: SessionOrigin,
    /// UUID-to-row index learned while listing records. UUIDs stay encrypted;
    /// this in-memory index avoids decrypting every record again when a row is
    /// opened from the list.
    pub record_index: Mutex<HashMap<String, i64>>,
}

/// The single global vault session. `None` means the vault is locked.
pub static VAULT_STATE: Mutex<Option<VaultSession>> = Mutex::new(None);

/// Store a new unlocked session, replacing any existing one.
pub fn set_session(session: VaultSession) {
    let mut guard = VAULT_STATE.lock().expect("VAULT_STATE lock poisoned");
    *guard = Some(session);
}

/// Zeroize and clear the current session (lock).
pub fn clear_session() {
    let mut guard = VAULT_STATE.lock().expect("VAULT_STATE lock poisoned");
    // `Zeroizing` drops with zeroize on overwrite.
    *guard = None;
}

/// Returns true if a session is currently active.
pub fn is_unlocked() -> bool {
    VAULT_STATE
        .lock()
        .expect("VAULT_STATE lock poisoned")
        .is_some()
}

/// Execute a closure with access to the current session.
/// Returns `VaultLocked` if no session is active.
pub fn with_session<F, T>(f: F) -> Result<T, NexxError>
where
    F: FnOnce(&VaultSession) -> Result<T, NexxError>,
{
    let guard = VAULT_STATE.lock().expect("VAULT_STATE lock poisoned");
    match guard.as_ref() {
        Some(session) => f(session),
        None => Err(NexxError::VaultLocked),
    }
}
