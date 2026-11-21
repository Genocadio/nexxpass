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

// ── v2 manifest (docs/vault-format.md §8.6) ──────────────────────────────────

/// Minimum padded manifest plaintext size in bytes.
pub const MANIFEST_PAD_MIN: usize = 4096;
/// Manifest padding bucket granularity.
pub const MANIFEST_PAD_STEP: usize = 4096;

/// One v2 manifest entry: a stable row id and the blake3 hash of its envelope.
/// The UUID and all field data stay inside the encrypted envelope.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ManifestEntryV2 {
    pub rid: u64,
    /// hex-encoded blake3 hash of the full envelope blob.
    pub envelope_hash: String,
    /// Every attachment owned by this record. `fid`/`aid` live in their own
    /// tables; this is what makes a deleted or substituted attachment row a
    /// detected integrity failure instead of silent data loss.
    #[serde(default)]
    pub attachments: Vec<ManifestBlobEntry>,
}

/// One sealed blob (folder or attachment) in the manifest: its row id and the
/// blake3 hash of its envelope.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ManifestBlobEntry {
    pub id: u64,
    pub envelope_hash: String,
}

/// The v2 manifest. The rollback counter lives *inside* this encrypted
/// structure; there is no plaintext manifest-version column.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ManifestV2 {
    pub manifest_version: u64,
    pub entries: Vec<ManifestEntryV2>,
    /// Folders are vault-wide, not owned by one record, so they are listed
    /// separately. Absent in manifests written before folders existed, which
    /// is why this is `#[serde(default)]`.
    #[serde(default)]
    pub folders: Vec<ManifestBlobEntry>,
}

impl ManifestV2 {
    pub fn new() -> Self {
        ManifestV2 {
            manifest_version: 0,
            entries: Vec::new(),
            folders: Vec::new(),
        }
    }

    pub fn increment_version(&mut self) {
        self.manifest_version = self.manifest_version.saturating_add(1);
    }
}

impl Default for ManifestV2 {
    fn default() -> Self {
        Self::new()
    }
}

/// Smallest padded manifest payload length `>= payload_len` that is a multiple
/// of [`MANIFEST_PAD_STEP`], with a floor of [`MANIFEST_PAD_MIN`].
pub fn padded_manifest_len(payload_len: usize) -> usize {
    let mut n = payload_len.max(MANIFEST_PAD_MIN);
    let rem = n % MANIFEST_PAD_STEP;
    if rem != 0 {
        n += MANIFEST_PAD_STEP - rem;
    }
    n
}

/// Encrypt the v2 manifest, returning `(nonce, ciphertext)`. The manifest
/// plaintext is length-prefixed and padded so its size does not track the
/// entry count at small scales.
pub fn encrypt_manifest_v2(
    dek: &[u8; 32],
    header_bytes: &[u8],
    manifest: &ManifestV2,
) -> Result<([u8; 24], Vec<u8>), NexxError> {
    let json = serde_json::to_vec(manifest)?;
    let payload_len = 4 + json.len();
    let padded_len = padded_manifest_len(payload_len);

    let mut buf = Vec::with_capacity(padded_len);
    buf.extend_from_slice(&(json.len() as u32).to_le_bytes());
    buf.extend_from_slice(&json);
    buf.resize(padded_len, 0);

    let aad = manifest_aad(header_bytes);
    let (nonce, ciphertext) = encrypt_with_dek(dek, &buf, &aad)?;
    Ok((nonce, ciphertext))
}

/// Decrypt a v2 manifest from its stored nonce and ciphertext.
pub fn decrypt_manifest_v2(
    dek: &[u8; 32],
    header_bytes: &[u8],
    nonce: &[u8; 24],
    ciphertext: &[u8],
) -> Result<ManifestV2, NexxError> {
    if ciphertext.len() < 16 + 4 {
        return Err(NexxError::CryptoError(
            "Manifest ciphertext too short".into(),
        ));
    }
    let aad = manifest_aad(header_bytes);
    let padded: Zeroizing<Vec<u8>> = decrypt_with_dek(dek, nonce, ciphertext, &aad)?;

    let json_len = u32::from_le_bytes([padded[0], padded[1], padded[2], padded[3]]) as usize;
    let end = 4usize
        .checked_add(json_len)
        .filter(|&e| e <= padded.len())
        .ok_or_else(|| NexxError::CryptoError("Manifest length prefix out of range".into()))?;

    let manifest: ManifestV2 = serde_json::from_slice(&padded[4..end])
        .map_err(|e| NexxError::CryptoError(format!("Manifest deserialise: {}", e)))?;
    Ok(manifest)
}

/// Verify a v2 manifest against the set of raw envelope rows.
///
///  1. Every manifest `rid` has a row and its envelope hash matches
///     (`MissingRecord` / `CiphertextHashMismatch`).
///  2. Every row `rid` appears in the manifest (`UnexpectedRecord`).
///  3. Duplicate `rid` entries are rejected (`UnexpectedRecord`).
///  4. The same rules apply to folders (`folders.fid`) and to each record's
///     attachments (`attachments.aid`), so deleting or swapping a folder or
///     an attachment row is caught exactly like a record.
///
/// Envelope relocation/reordering is detected separately by AEAD because `rid`
/// is bound into the record AAD (and `fid`/`aid` into the blob AAD).
pub fn verify_manifest_v2(
    manifest: &ManifestV2,
    db_records: &[crate::database::RawEnvelopeRecord],
    db_folders: &[crate::database::RawFolderRecord],
    db_attachments: &[crate::database::RawAttachmentRecord],
) -> Result<(), NexxError> {
    let attachment_hashes: std::collections::HashMap<u64, String> = db_attachments
        .iter()
        .map(|a| (a.aid as u64, blake3::hash(&a.envelope).to_hex().to_string()))
        .collect();
    verify_manifest_v2_with_attachment_hashes(manifest, db_records, db_folders, &attachment_hashes)
}

/// Same verification as [`verify_manifest_v2`], accepting pre-computed
/// `(aid -> blake3_hex)` hashes so callers can stream large attachment blobs
/// from SQLite one row at a time instead of holding every blob in RAM.
pub fn verify_manifest_v2_with_attachment_hashes(
    manifest: &ManifestV2,
    db_records: &[crate::database::RawEnvelopeRecord],
    db_folders: &[crate::database::RawFolderRecord],
    db_attachment_hashes: &std::collections::HashMap<u64, String>,
) -> Result<(), NexxError> {
    use std::collections::{HashMap, HashSet};

    let db_map: HashMap<i64, &crate::database::RawEnvelopeRecord> =
        db_records.iter().map(|r| (r.rid, r)).collect();

    let mut manifest_rids: HashSet<u64> = HashSet::with_capacity(manifest.entries.len());
    let mut manifest_aids: HashSet<u64> = HashSet::with_capacity(db_attachment_hashes.len());
    for entry in &manifest.entries {
        if !manifest_rids.insert(entry.rid) {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::UnexpectedRecord,
            });
        }
        let rec = db_map
            .get(&(entry.rid as i64))
            .ok_or(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::MissingRecord,
            })?;
        let actual_hash = blake3::hash(&rec.envelope).to_hex().to_string();
        if actual_hash != entry.envelope_hash {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::CiphertextHashMismatch,
            });
        }

        // Every declared attachment must exist, be unique, and hash cleanly.
        for att in &entry.attachments {
            if !manifest_aids.insert(att.id) {
                return Err(NexxError::VaultIntegrityError {
                    kind: IntegrityFailureKind::UnexpectedRecord,
                });
            }
            let actual =
                db_attachment_hashes
                    .get(&att.id)
                    .ok_or(NexxError::VaultIntegrityError {
                        kind: IntegrityFailureKind::MissingRecord,
                    })?;
            if actual != &att.envelope_hash {
                return Err(NexxError::VaultIntegrityError {
                    kind: IntegrityFailureKind::CiphertextHashMismatch,
                });
            }
        }
    }

    for rec in db_records {
        if !manifest_rids.contains(&(rec.rid as u64)) {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::UnexpectedRecord,
            });
        }
    }

    // Attachment rows not referenced by any manifest entry are phantoms.
    for aid in db_attachment_hashes.keys() {
        if !manifest_aids.contains(aid) {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::UnexpectedRecord,
            });
        }
    }

    // Folders: same rules as records, keyed by `fid`.
    let mut manifest_fids: HashSet<u64> = HashSet::with_capacity(manifest.folders.len());
    let db_folder_map: HashMap<i64, &crate::database::RawFolderRecord> =
        db_folders.iter().map(|f| (f.fid, f)).collect();
    for entry in &manifest.folders {
        if !manifest_fids.insert(entry.id) {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::UnexpectedRecord,
            });
        }
        let folder =
            db_folder_map
                .get(&(entry.id as i64))
                .ok_or(NexxError::VaultIntegrityError {
                    kind: IntegrityFailureKind::MissingRecord,
                })?;
        let actual = blake3::hash(&folder.envelope).to_hex().to_string();
        if actual != entry.envelope_hash {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::CiphertextHashMismatch,
            });
        }
    }
    for row in db_folders {
        if !manifest_fids.contains(&(row.fid as u64)) {
            return Err(NexxError::VaultIntegrityError {
                kind: IntegrityFailureKind::UnexpectedRecord,
            });
        }
    }

    Ok(())
}
