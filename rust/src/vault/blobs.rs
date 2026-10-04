//! Encrypted side-channel blobs: folders and attachments.
//!
//! Both live in their own tables as opaque AEAD envelopes, exactly like v2
//! records, but they are *not* records — nothing about them belongs in the
//! record list, autofill, or the password-health audit. They share one
//! envelope implementation here, with domain separation in the AAD so a
//! folder ciphertext can never be replayed as an attachment or vice versa:
//!
//! ```text
//! AAD = blake3(header_config_bytes) || domain_byte || id_le_u64
//! envelope = nonce(24) || XChaCha20-Poly1305(padded plaintext)
//! padded plaintext = u32_le(meta_len) || meta_json || payload || 0x00*
//! ```
//!
//! Binding the row id means a blob cannot be relocated to another row, and
//! the header config binding means it cannot be replayed into a different
//! vault. Metadata (a folder's name, an attachment's file name and MIME type)
//! lives *inside* the envelope: no name, path, or type is ever stored in the
//! clear.
//!
//! Sizes are padded to fixed buckets so the exact size of a small folder or
//! file is not observable from the database. Large attachments are padded to
//! the same bucket size, which still leaves their approximate size visible —
//! that is unavoidable for a multi-megabyte file and is documented in
//! `docs/vault-format.md` §9.

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::errors::NexxError;
use crate::vault::crypto::{decrypt_with_dek, encrypt_with_dek};
use crate::vault::header::header_config_bytes;
use crate::vault::records::FolderPlaintext;

/// Domain byte for folder envelopes.
pub const BLOB_DOMAIN_FOLDER: u8 = 1;
/// Domain byte for attachment envelopes.
pub const BLOB_DOMAIN_ATTACHMENT: u8 = 2;

/// Nonce size (XChaCha20-Poly1305).
pub const BLOB_NONCE_SIZE: usize = 24;
/// AEAD tag size.
pub const BLOB_TAG_SIZE: usize = 16;
/// Length prefix for the metadata block.
pub const BLOB_LEN_PREFIX: usize = 4;

/// Folder padding bucket / floor (1 KiB): a folder name's exact length is not
/// observable.
pub const FOLDER_PAD_STEP: usize = 1024;
/// Attachment padding bucket / floor (16 KiB).
pub const ATTACHMENT_PAD_STEP: usize = 16 * 1024;

/// Largest attachment this build accepts (10 MiB). Enforced in Rust so the
/// limit cannot be bypassed by the platform layer.
pub const MAX_ATTACHMENT_BYTES: usize = 10 * 1024 * 1024;

/// Attachment metadata as stored inside the attachment envelope.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct AttachmentMeta {
    pub filename: String,
    pub mime: String,
    pub created_at: i64,
}

/// AAD for a blob: `blake3(header_config_bytes) || domain || id_le_u64`.
fn blob_aad(header_bytes: &[u8], domain: u8, id: u64) -> Vec<u8> {
    let config = header_config_bytes(header_bytes);
    let header_hash = blake3::hash(config);
    let mut aad = Vec::with_capacity(32 + 1 + 8);
    aad.extend_from_slice(header_hash.as_bytes());
    aad.push(domain);
    aad.extend_from_slice(&id.to_le_bytes());
    aad
}

/// Smallest padded length `>= payload_len` that is a multiple of `step`.
fn padded_len(payload_len: usize, step: usize) -> usize {
    let n = payload_len.max(step);
    let rem = n % step;
    if rem == 0 {
        n
    } else {
        n + step - rem
    }
}

/// Frame `meta_json || payload` with a length prefix, pad to `step`, encrypt.
pub fn encrypt_blob(
    dek: &[u8; 32],
    header_bytes: &[u8],
    domain: u8,
    id: u64,
    meta_json: &[u8],
    payload: &[u8],
    step: usize,
) -> Result<Vec<u8>, NexxError> {
    let body_len = BLOB_LEN_PREFIX + meta_json.len() + payload.len();
    let total = padded_len(body_len, step);

    let mut buf = Zeroizing::new(Vec::with_capacity(total));
    buf.extend_from_slice(&(meta_json.len() as u32).to_le_bytes());
    buf.extend_from_slice(meta_json);
    buf.extend_from_slice(payload);
    buf.resize(total, 0);

    let aad = blob_aad(header_bytes, domain, id);
    let (nonce, ciphertext) = encrypt_with_dek(dek, &buf, &aad)?;

    let mut envelope = Vec::with_capacity(BLOB_NONCE_SIZE + ciphertext.len());
    envelope.extend_from_slice(&nonce);
    envelope.extend_from_slice(&ciphertext);
    Ok(envelope)
}

/// Decrypt a blob envelope, returning `(meta_json, payload)`.
///
/// The payload is returned in a [`Zeroizing`] buffer; the caller MUST drop it
/// as soon as it has been copied into its final destination.
pub fn decrypt_blob(
    dek: &[u8; 32],
    header_bytes: &[u8],
    domain: u8,
    id: u64,
    envelope: &[u8],
) -> Result<(Vec<u8>, Zeroizing<Vec<u8>>), NexxError> {
    let min_len = BLOB_NONCE_SIZE + BLOB_TAG_SIZE + BLOB_LEN_PREFIX;
    if envelope.len() < min_len {
        return Err(NexxError::CryptoError("Blob envelope too short".into()));
    }
    let nonce: [u8; BLOB_NONCE_SIZE] = envelope[..BLOB_NONCE_SIZE]
        .try_into()
        .map_err(|_| NexxError::CryptoError("Blob nonce size".into()))?;
    let ciphertext = &envelope[BLOB_NONCE_SIZE..];

    let aad = blob_aad(header_bytes, domain, id);
    let padded = decrypt_with_dek(dek, &nonce, ciphertext, &aad)?;

    let meta_len = u32::from_le_bytes([padded[0], padded[1], padded[2], padded[3]]) as usize;
    let meta_end = BLOB_LEN_PREFIX
        .checked_add(meta_len)
        .filter(|&e| e <= padded.len())
        .ok_or_else(|| NexxError::CryptoError("Blob metadata length out of range".into()))?;

    let meta = padded[BLOB_LEN_PREFIX..meta_end].to_vec();
    let mut payload = Zeroizing::new(Vec::with_capacity(padded.len() - meta_end));
    payload.extend_from_slice(&padded[meta_end..]);
    Ok((meta, payload))
}

/// Encrypt a folder envelope.
pub fn encrypt_folder(
    dek: &[u8; 32],
    header_bytes: &[u8],
    fid: u64,
    folder: &FolderPlaintext,
) -> Result<Vec<u8>, NexxError> {
    let meta = serde_json::to_vec(folder)?;
    encrypt_blob(
        dek,
        header_bytes,
        BLOB_DOMAIN_FOLDER,
        fid,
        &meta,
        &[],
        FOLDER_PAD_STEP,
    )
}

/// Decrypt a folder envelope.
pub fn decrypt_folder(
    dek: &[u8; 32],
    header_bytes: &[u8],
    fid: u64,
    envelope: &[u8],
) -> Result<FolderPlaintext, NexxError> {
    let (meta, _) = decrypt_blob(dek, header_bytes, BLOB_DOMAIN_FOLDER, fid, envelope)?;
    let folder: FolderPlaintext = serde_json::from_slice(&meta)
        .map_err(|e| NexxError::CryptoError(format!("Folder deserialise: {}", e)))?;
    Ok(folder)
}

/// Encrypt an attachment envelope. The metadata carries the file name, MIME
/// type and creation time; the payload carries the raw bytes.
pub fn encrypt_attachment(
    dek: &[u8; 32],
    header_bytes: &[u8],
    aid: u64,
    meta: &AttachmentMeta,
    data: &[u8],
) -> Result<Vec<u8>, NexxError> {
    let meta_json = serde_json::to_vec(meta)?;
    encrypt_blob(
        dek,
        header_bytes,
        BLOB_DOMAIN_ATTACHMENT,
        aid,
        &meta_json,
        data,
        ATTACHMENT_PAD_STEP,
    )
}

/// Decrypt an attachment envelope.
pub fn decrypt_attachment(
    dek: &[u8; 32],
    header_bytes: &[u8],
    aid: u64,
    envelope: &[u8],
) -> Result<(AttachmentMeta, Zeroizing<Vec<u8>>), NexxError> {
    let (meta, payload) = decrypt_blob(dek, header_bytes, BLOB_DOMAIN_ATTACHMENT, aid, envelope)?;
    let meta: AttachmentMeta = serde_json::from_slice(&meta)
        .map_err(|e| NexxError::CryptoError(format!("Attachment deserialise: {}", e)))?;
    Ok((meta, payload))
}
