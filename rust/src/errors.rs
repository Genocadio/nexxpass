//! NexxPass error types.
//!
//! All errors that cross the Rust API boundary are variants of [`NexxError`].
//! Sensitive information (keys, plaintext, passwords) MUST NEVER appear in
//! error messages.

use std::fmt;

/// Top-level error type for the NexxPass core library.
#[derive(Debug)]
pub enum NexxError {
    /// No vault database was found at the expected path.
    VaultNotFound,
    /// Attempted to create a vault when one already exists.
    VaultAlreadyExists,
    /// The supplied master password was incorrect, or AEAD authentication
    /// failed. These are intentionally indistinguishable.
    InvalidMasterPassword,
    /// A vault operation was attempted while the vault is locked.
    VaultLocked,
    /// Vault integrity check failed (manifest mismatch, deleted/rollback record, etc.).
    VaultIntegrityError { kind: IntegrityFailureKind },
    /// The requested record UUID was not found.
    RecordNotFound,
    /// The requested folder UUID was not found.
    FolderNotFound,
    /// The requested attachment id was not found on the record.
    AttachmentNotFound,
    /// A record's payload does not match its declared item type.
    InvalidRecord(String),
    /// An attachment exceeded the maximum size this build accepts.
    AttachmentTooLarge { limit: u64 },
    /// A folder move would make a folder its own ancestor.
    FolderCycle,
    /// An underlying SQLite storage error occurred.
    StorageError(String),
    /// An underlying cryptographic error occurred.
    CryptoError(String),
    /// The vault file uses a format version this build does not support.
    UnsupportedFormatVersion { found: u16, supported: u16 },
    /// The vault header names a crypto profile this build does not recognise.
    UnsupportedCryptoProfile { found: u8 },
    /// Too many consecutive failed master-password verifications. The attempt
    /// was refused before any key derivation ran; `retry_after_secs` is the
    /// remaining backoff window in seconds. See `crate::vault::throttle`.
    UnlockThrottled { retry_after_secs: u64 },
    /// The master-password slot needs this device's Secret Key, and none was
    /// provided. Raised before any key derivation; not an unlock failure.
    DeviceKeyMissing,
}

/// Describes the specific class of integrity failure.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum IntegrityFailureKind {
    /// A UUID present in the manifest is absent from the records table.
    MissingRecord,
    /// A UUID present in the records table is absent from the manifest.
    UnexpectedRecord,
    /// A record's version counter does not match the manifest entry.
    VersionMismatch,
    /// A record's ciphertext hash does not match the manifest entry.
    CiphertextHashMismatch,
}

impl fmt::Display for NexxError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            NexxError::VaultNotFound => write!(f, "Vault not found"),
            NexxError::VaultAlreadyExists => write!(f, "Vault already exists"),
            NexxError::InvalidMasterPassword => write!(f, "Invalid master password"),
            NexxError::VaultLocked => write!(f, "Vault is locked"),
            NexxError::VaultIntegrityError { kind } => {
                write!(f, "Vault integrity error: {:?}", kind)
            }
            NexxError::RecordNotFound => write!(f, "Record not found"),
            NexxError::FolderNotFound => write!(f, "Folder not found"),
            NexxError::AttachmentNotFound => write!(f, "Attachment not found"),
            NexxError::InvalidRecord(msg) => write!(f, "Invalid record: {}", msg),
            NexxError::AttachmentTooLarge { limit } => {
                write!(f, "Attachment exceeds the {} byte limit", limit)
            }
            NexxError::FolderCycle => write!(f, "A folder cannot be moved inside itself"),
            NexxError::StorageError(msg) => write!(f, "Storage error: {}", msg),
            NexxError::CryptoError(msg) => write!(f, "Crypto error: {}", msg),
            NexxError::UnsupportedFormatVersion { found, supported } => write!(
                f,
                "Unsupported format version {} (supported: {})",
                found, supported
            ),
            NexxError::UnsupportedCryptoProfile { found } => {
                write!(f, "Unsupported crypto profile {}", found)
            }
            NexxError::UnlockThrottled { retry_after_secs } => write!(
                f,
                "Too many failed unlock attempts; retry in {} s",
                retry_after_secs
            ),
            NexxError::DeviceKeyMissing => write!(f, "This device's Secret Key is missing"),
        }
    }
}

impl std::error::Error for NexxError {}

impl From<rusqlite::Error> for NexxError {
    fn from(e: rusqlite::Error) -> Self {
        NexxError::StorageError(e.to_string())
    }
}

impl From<serde_json::Error> for NexxError {
    fn from(e: serde_json::Error) -> Self {
        NexxError::StorageError(e.to_string())
    }
}
