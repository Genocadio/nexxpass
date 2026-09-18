//! Record encryption and decryption (AGENTS2 §7).
//!
//! All fields — title, username, password, URL, notes — are encrypted.
//! Titles and URLs leak what accounts a person holds; encrypt them.
//!
//! Record AAD = blake3(header_config_bytes) || uuid_bytes || record_version_le_u32
//!
//! The header is represented by its *config bytes* (magic through AEAD id,
//! excluding slot_count and every key slot), which are invariant across slot
//! add/remove and master-password rewraps. This is what lets biometric slot 2
//! be enrolled or removed without re-encrypting any records, while still
//! binding each ciphertext to the vault's KDF parameters and salt (defeating
//! parameter-downgrade replay).
//!
//! The AAD binds each ciphertext to its identity and version, preventing
//! cross-uuid replay and version rollback attacks.

use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, ZeroizeOnDrop};

use crate::errors::NexxError;
use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};
use crate::vault::header::header_config_bytes;

/// All record fields. Serialised to JSON then encrypted.
#[derive(Debug, Clone, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct RecordPlaintext {
    pub uuid: String,
    pub title: String,
    pub username: String,
    pub password: String,
    pub url: Option<String>,
    pub notes: Option<String>,
    pub totp_secret: Option<String>,
    pub tags: Vec<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

/// A summary view of a record (UUID + display fields only), for the list view.
#[derive(Debug, Clone)]
pub struct RecordSummary {
    pub uuid: String,
    pub title: String,
    pub username: String,
    pub updated_at: i64,
}

/// Build the AAD bytes for a record.
///
/// AAD = blake3(header_config_bytes) || uuid_bytes || record_version_le_u32
pub fn build_record_aad(header_bytes: &[u8], uuid: &str, record_version: u32) -> Vec<u8> {
    let config = header_config_bytes(header_bytes);
    let header_hash = blake3::hash(config);
    let uuid_bytes = uuid.as_bytes();
    let version_bytes = record_version.to_le_bytes();
    let mut aad = Vec::with_capacity(32 + uuid_bytes.len() + 4);
    aad.extend_from_slice(header_hash.as_bytes());
    aad.extend_from_slice(uuid_bytes);
    aad.extend_from_slice(&version_bytes);
    aad
}

/// Encrypt a record plaintext. Returns (nonce, ciphertext, blake3_hash_of_ciphertext).
pub fn encrypt_record(
    dek: &[u8; 32],
    header_bytes: &[u8],
    plaintext: &RecordPlaintext,
    record_version: u32,
) -> Result<([u8; 24], Vec<u8>, blake3::Hash), NexxError> {
    let json = serde_json::to_vec(plaintext)?;
    let aad = build_record_aad(header_bytes, &plaintext.uuid, record_version);
    let (nonce, ciphertext) = encrypt_with_dek(dek, &json, &aad)?;
    let ct_hash = blake3::hash(&ciphertext);
    Ok((nonce, ciphertext, ct_hash))
}

/// Decrypt a record ciphertext back to its plaintext.
pub fn decrypt_record(
    dek: &[u8; 32],
    header_bytes: &[u8],
    uuid: &str,
    record_version: u32,
    nonce: &[u8; 24],
    ciphertext: &[u8],
) -> Result<RecordPlaintext, NexxError> {
    let aad = build_record_aad(header_bytes, uuid, record_version);
    let plaintext_bytes = decrypt_with_dek(dek, nonce, ciphertext, &aad)?;
    let record: RecordPlaintext = serde_json::from_slice(&plaintext_bytes)
        .map_err(|e| NexxError::CryptoError(format!("Record deserialise: {}", e)))?;
    Ok(record)
}
