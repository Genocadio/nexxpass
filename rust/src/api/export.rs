//! Vault export and encrypted backup (.nxp).

use rand::rngs::OsRng;
use rand::RngCore;
use zeroize::Zeroizing;

use super::internal::{header_is_v2, load_all_decrypted, now_unix};
use super::organization::load_folders_decrypted;
use super::records::load_plaintext_by_uuid;
use super::vault::verify_master_password_throttled;
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::header::{
    VaultHeader, DEFAULT_KDF_ITERATIONS, DEFAULT_KDF_MEMORY_KIB, DEFAULT_KDF_PARALLELISM,
};
use crate::vault::records as stored;
use crate::vault::state::{self, VaultSession};

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct NexxPassExportPayload {
    pub format: String,
    pub version: u32,
    pub exported_at: i64,
    pub folders: Vec<stored::FolderPlaintext>,
    pub records: Vec<stored::RecordPlaintext>,
}

/// Verifies that the provided master password correctly unwraps the current vault DEK.
///
/// Acquires `VAULT_STATE` only briefly to verify an active session and clone
/// `db_path`, so the expensive Argon2id KDF runs completely outside the lock
/// and never blocks concurrent `is_unlocked()` / autofill queries.
pub fn verify_master_password(password: Vec<u8>) -> Result<(), NexxError> {
    let password = Zeroizing::new(password);
    let db_path = state::with_session(|session| Ok(session.db_path.clone()))?;
    let conn = database::open_db(db_path.to_str().unwrap_or_default())?;
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;

    // Re-verification is a real password check, so it shares the throttle.
    // If it did not, a re-verification prompt would become the unlimited
    // guessing oracle the throttle exists to close.
    let _dek = verify_master_password_throttled(&conn, &password, &header)?;
    Ok(())
}

/// Exports the unlocked vault as a formatted JSON string.
/// Includes all active folders and records (trashed records are excluded).
pub fn export_vault_json() -> Result<String, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;

        let folders_decrypted = if header_is_v2(&header) {
            load_folders_decrypted(&conn, &header_bytes, &session.dek)?
                .into_iter()
                .map(|(_, f)| f)
                .collect()
        } else {
            Vec::new()
        };

        let mut stored_records = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        stored_records.retain(|r| r.plaintext.trashed_at.is_none());
        let records: Vec<stored::RecordPlaintext> =
            stored_records.into_iter().map(|r| r.plaintext).collect();

        let payload = NexxPassExportPayload {
            format: "nexxpass".to_string(),
            version: 1,
            exported_at: now_unix(),
            folders: folders_decrypted,
            records,
        };

        serde_json::to_string_pretty(&payload)
            .map_err(|e| NexxError::CryptoError(format!("JSON serialization error: {e}")))
    })
}

/// Serializes a single record as JSON for incremental sync encryption.
pub fn export_record_json(uuid: String) -> Result<String, NexxError> {
    state::with_session(|session| export_record_json_for_session(session, &uuid))
}

pub(crate) fn export_record_json_for_session(
    session: &VaultSession,
    uuid: &str,
) -> Result<String, NexxError> {
    let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
    let header_bytes = database::load_header(&conn)?;
    let header = VaultHeader::from_bytes(&header_bytes)?;
    let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, uuid)?;
    serde_json::to_string(&pt)
        .map_err(|e| NexxError::CryptoError(format!("Record serialization error: {e}")))
}

pub(crate) const ACCOUNT_RECOVERY_MAGIC: &[u8; 8] = b"NXPREC01";

pub(crate) const ACCOUNT_RECOVERY_VERSION: u8 = 3;

const ACCOUNT_RECOVERY_SALT_LEN: usize = 16;

const ACCOUNT_RECOVERY_NONCE_LEN: usize = 12;

const ACCOUNT_RECOVERY_TAG_LEN: usize = 16;

const ACCOUNT_RECOVERY_AAD: &[u8] = b"NexxPass/AccountRecovery/v3";

fn derive_account_recovery_key(
    password: &[u8],
    salt: &[u8],
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
) -> Result<Zeroizing<[u8; 32]>, NexxError> {
    if memory_kib > 262_144 || iterations > 10 || parallelism > 8 {
        return Err(NexxError::CryptoError(
            "Account recovery KDF parameters exceed limits".to_string(),
        ));
    }

    let params = argon2::Params::new(memory_kib, iterations, parallelism, Some(32))
        .map_err(|e| NexxError::CryptoError(format!("Argon2 param error: {e}")))?;
    let argon2 = argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params);
    let mut key = Zeroizing::new([0u8; 32]);
    argon2
        .hash_password_into(password, salt, key.as_mut())
        .map_err(|e| NexxError::CryptoError(format!("Argon2 error: {e}")))?;
    Ok(key)
}

/// Encrypts an account recovery payload using the version-3 recovery envelope.
/// The Argon2id-derived key stays inside Rust and is zeroized after use.
pub fn encrypt_account_recovery_v3(
    payload: Vec<u8>,
    master_password: String,
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
) -> Result<Vec<u8>, NexxError> {
    use aes_gcm::aead::{Aead, KeyInit, Payload as AeadPayload};
    use aes_gcm::{Aes256Gcm, Nonce};

    if master_password.is_empty() {
        return Err(NexxError::CryptoError(
            "Master password cannot be empty".to_string(),
        ));
    }

    let password = Zeroizing::new(master_password.into_bytes());
    let plaintext = Zeroizing::new(payload);
    let mut salt = [0u8; ACCOUNT_RECOVERY_SALT_LEN];
    let mut nonce = [0u8; ACCOUNT_RECOVERY_NONCE_LEN];
    OsRng.fill_bytes(&mut salt);
    OsRng.fill_bytes(&mut nonce);

    let key = derive_account_recovery_key(&password, &salt, memory_kib, iterations, parallelism)?;
    let cipher = Aes256Gcm::new_from_slice(key.as_ref())
        .map_err(|_| NexxError::CryptoError("Recovery cipher initialization failed".to_string()))?;
    let ciphertext = cipher
        .encrypt(
            Nonce::from_slice(&nonce),
            AeadPayload {
                msg: plaintext.as_slice(),
                aad: ACCOUNT_RECOVERY_AAD,
            },
        )
        .map_err(|_| NexxError::CryptoError("Recovery encryption failed".to_string()))?;

    let mut output = Vec::with_capacity(
        ACCOUNT_RECOVERY_MAGIC.len()
            + 1
            + ACCOUNT_RECOVERY_SALT_LEN
            + ACCOUNT_RECOVERY_NONCE_LEN
            + ciphertext.len(),
    );
    output.extend_from_slice(ACCOUNT_RECOVERY_MAGIC);
    output.push(ACCOUNT_RECOVERY_VERSION);
    output.extend_from_slice(&salt);
    output.extend_from_slice(&nonce);
    output.extend_from_slice(&ciphertext);
    Ok(output)
}

/// Decrypts a version-3 account recovery envelope.
/// Authentication failures map to the same error as an incorrect password.
pub fn decrypt_account_recovery_v3(
    payload: Vec<u8>,
    master_password: String,
    memory_kib: u32,
    iterations: u32,
    parallelism: u32,
) -> Result<Vec<u8>, NexxError> {
    use aes_gcm::aead::{Aead, KeyInit, Payload as AeadPayload};
    use aes_gcm::{Aes256Gcm, Nonce};

    let header_len =
        ACCOUNT_RECOVERY_MAGIC.len() + 1 + ACCOUNT_RECOVERY_SALT_LEN + ACCOUNT_RECOVERY_NONCE_LEN;
    if payload.len() < header_len + ACCOUNT_RECOVERY_TAG_LEN
        || !payload.starts_with(ACCOUNT_RECOVERY_MAGIC)
        || payload[ACCOUNT_RECOVERY_MAGIC.len()] != ACCOUNT_RECOVERY_VERSION
    {
        return Err(NexxError::CryptoError(
            "Invalid version-3 account recovery envelope".to_string(),
        ));
    }

    let salt_start = ACCOUNT_RECOVERY_MAGIC.len() + 1;
    let nonce_start = salt_start + ACCOUNT_RECOVERY_SALT_LEN;
    let ciphertext_start = nonce_start + ACCOUNT_RECOVERY_NONCE_LEN;
    let salt = &payload[salt_start..nonce_start];
    let nonce = &payload[nonce_start..ciphertext_start];
    let ciphertext = &payload[ciphertext_start..];

    let password = Zeroizing::new(master_password.into_bytes());
    let key = derive_account_recovery_key(&password, salt, memory_kib, iterations, parallelism)?;
    let cipher = Aes256Gcm::new_from_slice(key.as_ref())
        .map_err(|_| NexxError::CryptoError("Recovery cipher initialization failed".to_string()))?;
    cipher
        .decrypt(
            Nonce::from_slice(nonce),
            AeadPayload {
                msg: ciphertext,
                aad: ACCOUNT_RECOVERY_AAD,
            },
        )
        .map_err(|_| NexxError::InvalidMasterPassword)
}

/// Serializes the unlocked vault as a FIDO Credential Exchange Format (CXF
/// 1.0) document — the payload Android's Credentials Transfer API hands a
/// peer credential provider when the user moves credentials *out of*
/// NexxPass. Logins, passkeys, authenticators, notes, cards and identities
/// are included; record types CXF cannot express here (SSH keys, Wi-Fi,
/// databases, API credentials) and trashed records are left out. See
/// `vault::cxf` for the mapping rules.
pub fn build_cxf_export() -> Result<String, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let mut stored_records = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        stored_records.retain(|r| r.plaintext.trashed_at.is_none());
        let records: Vec<stored::RecordPlaintext> =
            stored_records.into_iter().map(|r| r.plaintext).collect();
        crate::vault::cxf::build(&records, now_unix())
            .map_err(|e| NexxError::CryptoError(format!("CXF export error: {e}")))
    })
}

/// Exports the unlocked vault as an encrypted `.nxp` binary backup.
/// Protected by Argon2id + XChaCha20-Poly1305 with the specified export password.
pub fn export_vault_encrypted(export_password: String) -> Result<Vec<u8>, NexxError> {
    use chacha20poly1305::aead::{Aead, KeyInit, Payload};
    use chacha20poly1305::XChaCha20Poly1305;

    if export_password.trim().is_empty() {
        return Err(NexxError::CryptoError(
            "Export password cannot be empty".to_string(),
        ));
    }
    let export_password = Zeroizing::new(export_password.into_bytes());
    let json_bytes = Zeroizing::new(export_vault_json()?.into_bytes());

    let mut salt = [0u8; 32];
    OsRng.fill_bytes(&mut salt);

    let kdf_memory_kib: u32 = 65_536;
    let kdf_iterations: u32 = 3;
    let kdf_parallelism: u32 = 4;

    let params = argon2::Params::new(kdf_memory_kib, kdf_iterations, kdf_parallelism, Some(32))
        .map_err(|e| NexxError::CryptoError(format!("Argon2 param error: {e}")))?;

    let argon2 = argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params);
    let mut kek = Zeroizing::new([0u8; 32]);
    argon2
        .hash_password_into(&export_password, &salt, kek.as_mut())
        .map_err(|e| NexxError::CryptoError(format!("Argon2 error: {e}")))?;

    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);

    // Build 50-byte header:
    // 0..4: b"NEXP"
    // 4..6: version (u16 BE = 1)
    // 6..10: memory_kib (u32 BE = 65536)
    // 10..14: iterations (u32 BE = 3)
    // 14..18: parallelism (u32 BE = 4)
    // 18..50: salt (32 bytes)
    let mut header_bytes = Vec::with_capacity(50);
    header_bytes.extend_from_slice(b"NEXP");
    header_bytes.extend_from_slice(&1u16.to_be_bytes());
    header_bytes.extend_from_slice(&kdf_memory_kib.to_be_bytes());
    header_bytes.extend_from_slice(&kdf_iterations.to_be_bytes());
    header_bytes.extend_from_slice(&kdf_parallelism.to_be_bytes());
    header_bytes.extend_from_slice(&salt);

    let cipher = XChaCha20Poly1305::new_from_slice(kek.as_ref())
        .map_err(|e| NexxError::CryptoError(format!("Cipher init error: {e}")))?;

    let ciphertext = cipher
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: &json_bytes,
                aad: &header_bytes,
            },
        )
        .map_err(|_| NexxError::CryptoError("Encryption failed".to_string()))?;

    let mut result = Vec::with_capacity(header_bytes.len() + nonce.len() + ciphertext.len());
    result.extend_from_slice(&header_bytes);
    result.extend_from_slice(&nonce);
    result.extend_from_slice(&ciphertext);

    Ok(result)
}

/// Decrypts an encrypted `.nxp` backup file into its JSON plaintext string.
pub fn decrypt_nxp_export(payload: Vec<u8>, export_password: String) -> Result<String, NexxError> {
    use chacha20poly1305::aead::{Aead, KeyInit, Payload};
    use chacha20poly1305::XChaCha20Poly1305;

    if payload.len() < 50 + 24 + 16 {
        return Err(NexxError::CryptoError(
            "File is too small to be a valid NexxPass encrypted export (.nxp)".to_string(),
        ));
    }
    if &payload[0..4] != b"NEXP" {
        return Err(NexxError::CryptoError(
            "Invalid file format: missing NEXP header magic".to_string(),
        ));
    }

    let version = u16::from_be_bytes([payload[4], payload[5]]);
    if version != 1 {
        return Err(NexxError::CryptoError(format!(
            "Unsupported .nxp version: {version}"
        )));
    }

    let kdf_memory_kib = u32::from_be_bytes([payload[6], payload[7], payload[8], payload[9]]);
    let kdf_iterations = u32::from_be_bytes([payload[10], payload[11], payload[12], payload[13]]);
    let kdf_parallelism = u32::from_be_bytes([payload[14], payload[15], payload[16], payload[17]]);

    if kdf_memory_kib != DEFAULT_KDF_MEMORY_KIB
        || kdf_iterations != DEFAULT_KDF_ITERATIONS
        || kdf_parallelism != DEFAULT_KDF_PARALLELISM
    {
        return Err(NexxError::CryptoError(
            "Unsupported or out-of-range KDF parameters in .nxp archive".to_string(),
        ));
    }

    let salt = &payload[18..50];

    let header_bytes = &payload[0..50];
    let nonce: [u8; 24] = payload[50..74]
        .try_into()
        .map_err(|_| NexxError::CryptoError("Invalid nonce".to_string()))?;
    let ciphertext = &payload[74..];

    let export_password = Zeroizing::new(export_password.into_bytes());

    let params = argon2::Params::new(kdf_memory_kib, kdf_iterations, kdf_parallelism, Some(32))
        .map_err(|e| NexxError::CryptoError(format!("Argon2 param error: {e}")))?;

    let argon2 = argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params);
    let mut kek = Zeroizing::new([0u8; 32]);
    argon2
        .hash_password_into(&export_password, salt, kek.as_mut())
        .map_err(|e| NexxError::CryptoError(format!("Argon2 error: {e}")))?;

    let cipher = XChaCha20Poly1305::new_from_slice(kek.as_ref())
        .map_err(|_| NexxError::InvalidMasterPassword)?;

    let plaintext_bytes = Zeroizing::new(
        cipher
            .decrypt(
                (&nonce).into(),
                Payload {
                    msg: ciphertext,
                    aad: header_bytes,
                },
            )
            .map_err(|_| NexxError::InvalidMasterPassword)?,
    );

    String::from_utf8(plaintext_bytes.to_vec())
        .map_err(|e| NexxError::CryptoError(format!("Decrypted data is not valid UTF-8: {e}")))
}
