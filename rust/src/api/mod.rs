//! Public API exposed across the flutter_rust_bridge.
//!
//! NEVER expose across this boundary:
//!   - DEK or KEK in any form
//!   - Argon2id output
//!   - Raw vault header
//!   - SQLite connection
//!   - Any nonce
//!   - Any raw pointer
//!   - Any "debug" or "dump" function
//!
//! [`enroll_biometric_slot`] is the ONLY function in the codebase that returns
//! key-adjacent material (the biometric secret S) across the bridge. It does so
//! exactly once; Kotlin wraps S and never returns it.

macro_rules! debug_eprintln {
    ($($arg:tt)*) => {
        if cfg!(debug_assertions) {
            eprintln!($($arg)*);
        }
    };
}

pub mod attachments;
pub mod autofill;
pub mod biometric;
pub mod convert;
pub mod device_key;
pub mod env;
pub mod export;
pub mod fido2;
pub mod folders;
pub mod import;
pub mod import_apply;
pub mod import_merge;
pub mod internal;
pub mod match_ranks;
pub mod organization;
pub mod passwords;
pub mod record_cache;
pub mod records;
pub mod ssh_agent;
pub mod sync;
pub mod sync_attachments;
pub mod sync_local;
pub mod sync_merge;
pub mod sync_pull;
pub mod totp;
pub mod trash;
pub mod types;
pub mod usage;
pub mod vault;

#[cfg(test)]
mod tests;
