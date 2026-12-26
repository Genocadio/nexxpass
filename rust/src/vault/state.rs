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
use crate::vault::lock_policy::{self, LockState};

/// How the current session was unlocked.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionOrigin {
    /// Unlocked by verifying the master password (Argon2id → KEK).
    MasterPassword,
    /// Unlocked by unwrapping key slot 2 with the biometric secret.
    BiometricSecret,
}

#[derive(Clone, Debug)]
pub struct AutofillProjection {
    pub uuid: String,
    pub title: String,
    pub record_type: crate::vault::records::RecordType,
    pub uris: Vec<crate::vault::records::RecordUri>,
    pub url: Option<String>,
    pub notes: Option<String>,
    pub username: String,
    pub card_brand: Option<String>,
    pub favorite: bool,
}

#[derive(Clone, Debug)]
pub struct ExpiryCandidate {
    pub uuid: String,
    pub title: String,
    pub kind: String,
    pub field: String,
    pub expires_on: String,
    pub target_day: i64,
}

#[derive(Clone, Debug)]
pub struct PasskeyProjection {
    pub record_uuid: String,
    pub credential_id: String,
    pub rp_id: String,
    pub rp_name: Option<String>,
    pub user_name: Option<String>,
    pub user_display_name: Option<String>,
    pub title: String,
    pub is_trashed: bool,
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
    /// Session-level projection cache for list_records.
    pub list_cache: Mutex<Option<Vec<crate::api::types::RecordListItem>>>,
    /// Session-level projection cache for list_trashed_records.
    pub trash_cache: Mutex<Option<Vec<crate::api::types::RecordListItem>>>,
    /// Session-level projection cache for autofill domain matching.
    pub autofill_cache: Mutex<Option<Vec<AutofillProjection>>>,
    /// Session-level projection cache for password health audit.
    pub health_cache: Mutex<Option<crate::api::passwords::PasswordHealth>>,
    /// Session-level projection cache for expiring records.
    pub expiry_cache: Mutex<Option<Vec<ExpiryCandidate>>>,
    /// Non-secret passkey lookup fields used to avoid decrypting every record
    /// during credential discovery and assertion.
    pub passkey_cache: Mutex<Option<Vec<PasskeyProjection>>>,
    /// Sync keys read from the sealed sync secrets on first use; cleared
    /// when the secrets change and dropped (zeroized) with the session.
    pub sync_keyring: Mutex<Option<crate::vault::sync_keyring::SyncKeyring>>,
}

impl VaultSession {
    pub fn new(dek: Zeroizing<[u8; 32]>, db_path: PathBuf, origin: SessionOrigin) -> Self {
        Self {
            dek,
            db_path,
            origin,
            record_index: Mutex::new(HashMap::new()),
            list_cache: Mutex::new(None),
            trash_cache: Mutex::new(None),
            autofill_cache: Mutex::new(None),
            health_cache: Mutex::new(None),
            expiry_cache: Mutex::new(None),
            passkey_cache: Mutex::new(None),
            sync_keyring: Mutex::new(None),
        }
    }

    pub fn invalidate_cache(&self) {
        self.invalidate_projection_cache();
        if let Ok(mut guard) = self.passkey_cache.lock() {
            *guard = None;
        }
        if let Ok(mut guard) = self.record_index.lock() {
            guard.clear();
        }
    }

    pub fn invalidate_projection_cache(&self) {
        if let Ok(mut guard) = self.list_cache.lock() {
            *guard = None;
        }
        if let Ok(mut guard) = self.trash_cache.lock() {
            *guard = None;
        }
        if let Ok(mut guard) = self.autofill_cache.lock() {
            *guard = None;
        }
        if let Ok(mut guard) = self.health_cache.lock() {
            *guard = None;
        }
        if let Ok(mut guard) = self.expiry_cache.lock() {
            *guard = None;
        }
    }
}

pub fn invalidate_session_cache() {
    let _ = with_session(|session| {
        session.invalidate_cache();
        Ok(())
    });
}

/// Session + lock policy stored under one mutex so expiry checks and DEK
/// zeroization happen atomically with zero lock-ordering risk.
pub struct VaultInner {
    pub session: Option<VaultSession>,
    pub lock: LockState,
}

impl VaultInner {
    const fn new() -> Self {
        Self {
            session: None,
            lock: LockState::new(),
        }
    }
}

/// The single global vault session and lock-policy state. `session: None` means
/// the vault is locked.
pub static VAULT_STATE: Mutex<VaultInner> = Mutex::new(VaultInner::new());

fn acquire_vault_state() -> std::sync::MutexGuard<'static, VaultInner> {
    let mut guard = match VAULT_STATE.lock() {
        Ok(guard) => guard,
        Err(poisoned) => {
            let mut guard = poisoned.into_inner();
            if guard.session.take().is_some() {
                lock_policy::bump_lock_epoch();
            }
            guard.lock.on_locked();
            guard
        }
    };

    // Fail-closed lazy expiry: no caller can ever read a secret past the
    // deadline, even if UI timers were suspended while the device slept.
    let now = lock_policy::now_ms();
    if guard.session.is_some() && guard.lock.is_expired(now) {
        guard.session = None;
        guard.lock.on_locked();
        lock_policy::bump_lock_epoch();
    }

    guard
}

/// Store a new unlocked session, replacing any existing one and starting a
/// fresh foreground lock window.
pub fn set_session(session: VaultSession) {
    let mut guard = acquire_vault_state();
    let now = lock_policy::now_ms();
    guard.session = Some(session);
    guard.lock.on_unlocked(now);
}

/// Zeroize and clear the current session (lock). Increments `LOCK_EPOCH`
/// whenever a live session is cleared.
pub fn clear_session() {
    let mut guard = acquire_vault_state();
    // `Zeroizing` drops with zeroize on overwrite.
    if guard.session.take().is_some() {
        lock_policy::bump_lock_epoch();
    }
    guard.lock.on_locked();
}

/// Returns true if a non-expired session is currently active.
pub fn is_unlocked() -> bool {
    acquire_vault_state().session.is_some()
}

/// Execute a closure with access to the current session.
/// Returns `VaultLocked` if no session is active or if it has expired.
pub fn with_session<F, T>(f: F) -> Result<T, NexxError>
where
    F: FnOnce(&VaultSession) -> Result<T, NexxError>,
{
    let guard = acquire_vault_state();
    match guard.session.as_ref() {
        Some(session) => f(session),
        None => Err(NexxError::VaultLocked),
    }
}

/// Updates the active lock policy (`timeout_seconds` and `lock_on_screen_lock`).
pub fn set_lock_policy(timeout_seconds: i64, lock_on_screen_lock: bool) {
    let mut guard = acquire_vault_state();
    let now = lock_policy::now_ms();
    let unlocked = guard.session.is_some();
    guard
        .lock
        .set_policy(timeout_seconds, lock_on_screen_lock, unlocked, now);
    if unlocked && guard.lock.is_expired(now) {
        guard.session = None;
        guard.lock.on_locked();
        lock_policy::bump_lock_epoch();
    }
}

/// Restarts the foreground inactivity deadline when unlocked and in foreground.
pub fn note_activity() {
    let mut guard = acquire_vault_state();
    let now = lock_policy::now_ms();
    let unlocked = guard.session.is_some();
    guard.lock.note_activity(unlocked, now);
}

/// Marks the app as backgrounded. Locks immediately when policy is `0`
/// (`ImmediateOnBackground`) and no grace window is active.
/// Returns `true` if the vault remains unlocked, `false` if locked.
pub fn note_background() -> bool {
    let mut guard = acquire_vault_state();
    let now = lock_policy::now_ms();
    let unlocked = guard.session.is_some();
    if guard.lock.note_background(unlocked, now) && guard.session.take().is_some() {
        lock_policy::bump_lock_epoch();
    }
    guard.session.is_some()
}

/// Marks the app as foregrounded. Checks expiry first: if expired while
/// suspended, locks and returns `false`; if still unlocked, opens a fresh
/// foreground window and returns `true`.
pub fn note_foreground() -> bool {
    let mut guard = acquire_vault_state();
    let now = lock_policy::now_ms();
    let unlocked = guard.session.is_some();
    let stays_unlocked = guard.lock.note_foreground(unlocked, now);
    if !stays_unlocked && guard.session.take().is_some() {
        lock_policy::bump_lock_epoch();
    }
    guard.session.is_some()
}

/// Handles a device/screen lock or system sleep notification. Locks the vault
/// when policy is `OnDeviceLock` or (`lock_on_screen_lock && mode != Never`).
/// Returns `true` if the vault is locked after this call, `false` if it remains
/// unlocked.
pub fn on_device_locked() -> bool {
    let mut guard = acquire_vault_state();
    if guard.session.is_some() && guard.lock.should_lock_on_device_lock() {
        guard.session = None;
        guard.lock.on_locked();
        lock_policy::bump_lock_epoch();
    }
    guard.session.is_none()
}

/// Returns the monotonic lock epoch (incremented on every lock).
pub fn lock_epoch() -> u64 {
    // Also trigger lazy expiry so callers observing epoch never see a stale
    // epoch for an already-expired session.
    drop(acquire_vault_state());
    lock_policy::lock_epoch()
}

/// Extends the active grace window by `ms` (capped at `MAX_GRACE_MS = 30s`).
pub fn extend_grace(ms: u64) {
    let mut guard = acquire_vault_state();
    let now = lock_policy::now_ms();
    let unlocked = guard.session.is_some();
    guard.lock.extend_grace(ms, unlocked, now);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_poisoned_mutex_recovery() {
        let _test_lock = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());

        let _ = std::panic::catch_unwind(|| {
            let _guard = VAULT_STATE.lock().unwrap();
            panic!("Intentional test panic to poison mutex");
        });

        assert!(!is_unlocked());
        clear_session();
        let res = with_session(|_| Ok(123));
        assert!(matches!(res, Err(NexxError::VaultLocked)));
    }
}
