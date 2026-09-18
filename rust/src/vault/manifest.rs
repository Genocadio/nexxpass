//! Vault manifest — rollback and deletion protection (AGENTS2 §6).
//!
//! The manifest is an encrypted, authenticated list of every record's
//! UUID, version, and ciphertext hash. It is the authoritative truth;
//! mismatches between it and the `records` table cause unlock to fail.
//!
//! The manifest is sealed with the header *config bytes* as AAD (see
//! `vault::header::header_config_bytes`): a representation that is invariant
//! across slot add/remove and master-password rewraps, so enrolling or
//! removing a biometric slot never invalidates the manifest.

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::errors::{IntegrityFailureKind, NexxError};
use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};
use crate::vault::header::header_config_bytes;

/// One entry in the manifest — corresponds to one row in `records`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ManifestEntry {
    pub uuid: String,
    pub record_version: u32,
    /// hex-encoded blake3 hash of the record ciphertext bytes.
    pub ciphertext_hash: String,
}

/// The full manifest, encrypted before storage.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Manifest {
    /// Incremented on every vault write. Prevents undetected rollback.
    pub manifest_version: u64,
    pub entries: Vec<ManifestEntry>,
}

impl Manifest {
    pub fn new() -> Self {
        Manifest {
            manifest_version: 0,
            entries: Vec::new(),
        }
    }

    pub fn increment_version(&mut self) {
        self.manifest_version = self.manifest_version.saturating_add(1);
    }
}

impl Default for Manifest {
    fn default() -> Self {
        Self::new()
    }
}

/// Build the AAD used for manifest encryption: the invariant header config
/// bytes (offsets 0..42). Stable across slot and key-rotation operations.
fn manifest_aad(header_bytes: &[u8]) -> Vec<u8> {
    header_config_bytes(header_bytes).to_vec()
}

/// Encrypt the manifest and return (nonce, ciphertext).
pub fn encrypt_manifest(
    dek: &[u8; 32],
    header_bytes: &[u8],
    manifest: &Manifest,
) -> Result<([u8; 24], Vec<u8>), NexxError> {
    let json = serde_json::to_vec(manifest)?;
    let aad = manifest_aad(header_bytes);
    let (nonce, ciphertext) = encrypt_with_dek(dek, &json, &aad)?;
    Ok((nonce, ciphertext))
}

/// Decrypt the manifest.
pub fn decrypt_manifest(
    dek: &[u8; 32],
    header_bytes: &[u8],
    nonce: &[u8; 24],
    ciphertext: &[u8],
) -> Result<Manifest, NexxError> {
    let aad = manifest_aad(header_bytes);
    let plaintext: Zeroizing<Vec<u8>> = decrypt_with_dek(dek, nonce, ciphertext, &aad)?;
    let manifest: Manifest = serde_json::from_slice(&plaintext)
        .map_err(|e| NexxError::CryptoError(format!("Manifest deserialise: {}", e)))?;
    Ok(manifest)
}

/// Verify manifest integrity against the set of raw database records.
///
/// Rules (AGENTS2 §6):
///  1. Every UUID in the manifest MUST exist in db_records.
///  2. Every UUID in db_records MUST exist in the manifest.
///  3. Every record_version MUST match.
///  4. Every ciphertext hash MUST match.
///
/// On any mismatch: return a `VaultIntegrityError`. Do NOT auto-repair.
pub fn verify_manifest(
    manifest: &Manifest,
    db_records: &[crate::database::RawRecord],
) -> Result<(), NexxError> {
    use std::collections::HashMap;

    // Index db records by UUID for O(1) lookup.
    let db_map: HashMap<&str, &crate::database::RawRecord> =
        db_records.iter().map(|r| (r.uuid.as_str(), r)).collect();

    let manifest_uuids: std::collections::HashSet<&str> =
        manifest.entries.iter().map(|e| e.uuid.as_str()).collect();

    // Rule 1: every manifest UUID must exist in db.
    for entry in &manifest.entries {
        let db_rec = db_map
            .get(entry.uuid.as_str())
            .ok_or(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::MissingRecord,
            })?;

        // Rule 3: record_version must match.
        if db_rec.record_version as u32 != entry.record_version {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::VersionMismatch,
            });
        }

        // Rule 4: ciphertext hash must match.
        let actual_hash = blake3::hash(&db_rec.ciphertext).to_hex().to_string();
        if actual_hash != entry.ciphertext_hash {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::CiphertextHashMismatch,
            });
        }
    }

    // Rule 2: every db UUID must exist in the manifest.
    for rec in db_records {
        if !manifest_uuids.contains(rec.uuid.as_str()) {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::UnexpectedRecord,
            });
        }
    }

    Ok(())
}
