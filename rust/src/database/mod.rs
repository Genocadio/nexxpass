//! SQLite storage layer (AGENTS2 §5).
//!
//! Schema (shared across formats):
//!   vault_meta      — stores the single encrypted vault header
//!   app_meta        — single non-secret settings row (re-verification
//!                     interval, device-PIN fallback flag, last master unlock,
//!                     and the unlock-attempt throttle state + policy)
//!   biometric_meta  — single row holding the non-secret Keystore-wrapped
//!                     biometric secret blob (useless without the Keystore key)
//!
//! Format-specific schema, selected by `PRAGMA user_version` (v1 = 0/1,
//! v2 = 2) and by the header's `format_version`:
//!
//!   v1 records  (uuid, nonce, ciphertext, record_version, updated_at) + manifest
//!   v2 records  (rid, envelope) + manifest (no plaintext version column)
//!   v2 folders  (fid, envelope) — hierarchical, encrypted name + parent link
//!   v2 attachments (aid, envelope) — encrypted file metadata + bytes
//!
//! The folder and attachment tables are created for every v2 vault on open,
//! so they are additive to an existing database (no schema-version bump).
//! Both are covered by the v2 manifest, which detects row deletion or
//! replacement exactly as it does for records.
//! Both formats use the same table names because a vault is exactly one format
//! at a time. Migration rebuilds the tables in a single transaction.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

use crate::errors::NexxError;
use crate::vault::throttle::{self, UnlockPolicy};
use rusqlite::{params, Connection, OptionalExtension};

/// Schema version stored in `PRAGMA user_version` for v2 vaults.
pub const SCHEMA_VERSION_V2: i64 = 2;

static INITIALIZED_DATABASES: OnceLock<Mutex<HashSet<PathBuf>>> = OnceLock::new();

/// Raw v1 record row as stored in the `records` table.
#[derive(Debug, Clone)]
pub struct RawRecord {
    pub uuid: String,
    pub nonce: Vec<u8>,
    pub ciphertext: Vec<u8>,
    pub record_version: i64,
    pub updated_at: i64,
}

/// Raw v2 record row: an opaque padded AEAD envelope keyed by a stable row id.
#[derive(Debug, Clone)]
pub struct RawEnvelopeRecord {
    pub rid: i64,
    pub envelope: Vec<u8>,
}

/// Raw v2 folder row: an opaque AEAD envelope keyed by a stable row id.
#[derive(Debug, Clone)]
pub struct RawFolderRecord {
    pub fid: i64,
    pub envelope: Vec<u8>,
}

/// Raw v2 attachment row: an opaque AEAD envelope keyed by a stable row id.
#[derive(Debug, Clone)]
pub struct RawAttachmentRecord {
    pub aid: i64,
    pub envelope: Vec<u8>,
}

/// Sync outbox mutation row stored in `sync_outbox`.
#[derive(Debug, Clone)]
pub struct SyncMutationRow {
    pub operation_id: String,
    pub op: String,
    pub item_id: String,
    pub base_version: i64,
    pub key_version: i64,
    pub blob: Option<String>,
    pub created_at: i64,
}

/// Version entry stored in `sync_version_store`.
#[derive(Debug, Clone)]
pub struct SyncVersionEntry {
    pub item_id: String,
    pub version: i64,
}

/// Durable sync cursor state. `watermark_seq` is the final verified checkpoint;
/// `pull_checkpoint_seq` may move ahead as each page is committed, before the
/// page is acknowledged.
#[derive(Debug, Clone)]
pub struct SyncStateRow {
    pub watermark_seq: i64,
    pub last_synced_at: i64,
    pub pull_checkpoint_seq: i64,
    pub pull_continuation_token: String,
    pub pull_progress: i64,
    pub checkpoint_digest: String,
    pub checkpoint_mac: String,
    pub sync_seed_state: String,
}

/// Non-secret application settings for master-password re-verification and
/// unlock-attempt throttling.
#[derive(Debug, Clone)]
pub struct AppMeta {
    /// Unix seconds of the last successful master-password unlock. 0 = never.
    pub last_master_unlock_at: i64,
    /// Re-verification interval in days (default 14).
    pub reverify_interval_days: i64,
    /// Whether the device credential (PIN/pattern) may gate the Keystore key.
    pub pin_fallback_enabled: i64,
    /// Consecutive failed master-password verifications. Reset on success.
    pub unlock_fail_count: i64,
    /// Unix seconds before which master-password attempts are refused.
    /// 0 means "not throttled".
    pub unlock_locked_until: i64,
    /// Throttling policy override: see [`crate::vault::throttle`].
    pub throttle_free_attempts: i64,
    /// Throttling policy override: delay after the grace window, in seconds.
    pub throttle_base_delay_secs: i64,
    /// Throttling policy override: ceiling for the backoff delay, in seconds.
    pub throttle_max_delay_secs: i64,
}

impl AppMeta {
    /// The unlock policy this row configures, clamped into a valid range.
    pub fn unlock_policy(&self) -> UnlockPolicy {
        UnlockPolicy {
            free_attempts: self.throttle_free_attempts.max(0) as u32,
            base_delay_secs: self.throttle_base_delay_secs.max(0) as u64,
            max_delay_secs: self.throttle_max_delay_secs.max(0) as u64,
        }
        .normalized()
    }

    /// Overwrite the policy override fields from a validated policy.
    pub fn set_unlock_policy(&mut self, policy: UnlockPolicy) {
        let policy = policy.normalized();
        self.throttle_free_attempts = i64::from(policy.free_attempts);
        self.throttle_base_delay_secs = policy.base_delay_secs as i64;
        self.throttle_max_delay_secs = policy.max_delay_secs as i64;
    }

    /// Record a successful master-password verification: the grace window
    /// restarts and any open backoff window is cleared.
    pub fn clear_unlock_failures(&mut self) {
        self.unlock_fail_count = 0;
        self.unlock_locked_until = 0;
    }
}

impl Default for AppMeta {
    fn default() -> Self {
        AppMeta {
            last_master_unlock_at: 0,
            reverify_interval_days: 14,
            pin_fallback_enabled: 0,
            unlock_fail_count: 0,
            unlock_locked_until: 0,
            throttle_free_attempts: i64::from(throttle::DEFAULT_FREE_ATTEMPTS),
            throttle_base_delay_secs: throttle::DEFAULT_BASE_DELAY_SECS as i64,
            throttle_max_delay_secs: throttle::DEFAULT_MAX_DELAY_SECS as i64,
        }
    }
}

/// The non-secret Keystore-wrapped biometric secret blob.
///
/// All fields are opaque to Rust — they are bytes Kotlin produced with an
/// AES-256-GCM key that lives only in the Android Keystore. The row is
/// deliberately NOT encrypted by Rust: it is useless without the Keystore key.
#[derive(Debug, Clone)]
pub struct BiometricMetaRow {
    pub key_alias: String,
    pub gcm_iv: Vec<u8>,
    pub wrapped_secret: Vec<u8>,
    pub enrolled_at: i64,
    pub backing: String,
}

mod meta;
mod schema;
mod sync_outbox;
mod sync_state;
#[cfg(test)]
mod tests;
mod vault_rows;

pub use meta::*;
pub use schema::*;
pub use sync_outbox::*;
pub use sync_state::*;
pub use vault_rows::*;
