//! Key-hierarchy cryptographic operations (AGENTS2 §2).
//!
//! Key hierarchy:
//!   Master Password
//!     └─ Argon2id (random salt, params from header) ──► KEK (32 bytes)
//!         └─ XChaCha20-Poly1305 key-wrap ──────────────► DEK (32 bytes)
//!             └─ XChaCha20-Poly1305 ───────────────────► record ciphertexts
//!
//! The KEK is derived on every unlock and zeroized immediately after
//! unwrapping the DEK. The DEK is never transmitted across the bridge.

use argon2::{Algorithm, Argon2, Params, Version};
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::XChaCha20Poly1305;
use rand::rngs::OsRng;
use rand::RngCore;
use zeroize::Zeroizing;

use crate::errors::NexxError;
use crate::vault::header::{KeySlot, VaultHeader};

/// Derive the Key Encryption Key from a master password using Argon2id.
/// Parameters are read from the vault header — never hard-coded.
///
/// The returned buffer is [`Zeroizing`] and is wiped when dropped.
pub fn derive_kek(password: &[u8], header: &VaultHeader) -> Result<Zeroizing<[u8; 32]>, NexxError> {
    let params = Params::new(
        header.kdf_memory_kib,
        header.kdf_iterations,
        header.kdf_parallelism,
        Some(32),
    )
    .map_err(|e| NexxError::CryptoError(format!("Argon2 param error: {}", e)))?;

    let argon2 = Argon2::new(Algorithm::Argon2id, Version::V0x13, params);
    let mut kek = Zeroizing::new([0u8; 32]);
    argon2
        .hash_password_into(password, &header.kdf_salt, kek.as_mut())
        .map_err(|e| NexxError::CryptoError(format!("Argon2 error: {}", e)))?;

    Ok(kek)
}

/// Generate a fresh random 32-byte DEK using OsRng.
pub fn generate_dek() -> Zeroizing<[u8; 32]> {
    let mut dek = Zeroizing::new([0u8; 32]);
    OsRng.fill_bytes(dek.as_mut());
    dek
}

/// Generate a fresh random 24-byte nonce using OsRng.
pub fn generate_nonce() -> [u8; 24] {
    let mut nonce = [0u8; 24];
    OsRng.fill_bytes(&mut nonce);
    nonce
}

/// Fill `buf` with a fresh random nonce from OsRng.
pub fn generate_nonce_into(buf: &mut [u8; 24]) {
    OsRng.fill_bytes(buf);
}

/// Wrap (encrypt) the DEK with the KEK using XChaCha20-Poly1305.
/// The vault header bytes are used as AAD, binding the wrapped key to
/// this specific header configuration.
///
/// Returns a `KeySlot` ready to be written into the header.
pub fn wrap_dek(
    kek: &[u8; 32],
    dek: &[u8; 32],
    header_aad: &[u8],
    slot_id: u8,
    slot_type: u8,
) -> Result<KeySlot, NexxError> {
    let cipher = XChaCha20Poly1305::new_from_slice(kek)
        .map_err(|e| NexxError::CryptoError(format!("Key init error: {}", e)))?;
    let nonce = generate_nonce();
    let ciphertext = cipher
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: dek.as_ref(),
                aad: header_aad,
            },
        )
        .map_err(|_| NexxError::CryptoError("DEK wrap failed".into()))?;

    let mut wrapped_dek = [0u8; 48];
    wrapped_dek.copy_from_slice(&ciphertext); // 32 ciphertext + 16 tag = 48

    Ok(KeySlot {
        slot_id,
        slot_type,
        nonce,
        wrapped_dek,
    })
}

/// Wrap the DEK using a pre-generated nonce. Returns only the 48-byte
/// wrapped_dek (ciphertext + tag). Used when the nonce must be known
/// before the wrap (e.g., to build the AAD that includes the slot structure).
pub fn wrap_dek_with_nonce(
    kek: &[u8; 32],
    dek: &[u8; 32],
    header_aad: &[u8],
    nonce: [u8; 24],
) -> Result<[u8; 48], NexxError> {
    let cipher = XChaCha20Poly1305::new_from_slice(kek)
        .map_err(|e| NexxError::CryptoError(format!("Key init error: {}", e)))?;
    let ciphertext = cipher
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: dek.as_ref(),
                aad: header_aad,
            },
        )
        .map_err(|_| NexxError::CryptoError("DEK wrap failed".into()))?;
    let mut wrapped_dek = [0u8; 48];
    wrapped_dek.copy_from_slice(&ciphertext);
    Ok(wrapped_dek)
}

/// Unwrap (decrypt) the DEK using the KEK.
/// Fails if the KEK is wrong or the AAD doesn't match. The error is
/// intentionally indistinguishable from a wrong-password error.
pub fn unwrap_dek(
    kek: &[u8; 32],
    slot: &KeySlot,
    header_aad: &[u8],
) -> Result<Zeroizing<[u8; 32]>, NexxError> {
    let cipher =
        XChaCha20Poly1305::new_from_slice(kek).map_err(|_| NexxError::InvalidMasterPassword)?;
    let plaintext = cipher
        .decrypt(
            (&slot.nonce).into(),
            Payload {
                msg: slot.wrapped_dek.as_ref(),
                aad: header_aad,
            },
        )
        .map_err(|_| NexxError::InvalidMasterPassword)?;

    if plaintext.len() != 32 {
        return Err(NexxError::InvalidMasterPassword);
    }
    let mut dek = Zeroizing::new([0u8; 32]);
    dek.as_mut().copy_from_slice(&plaintext);
    Ok(dek)
}

/// Encrypt arbitrary plaintext with the DEK using XChaCha20-Poly1305.
/// A fresh nonce is generated per call.
pub fn encrypt_with_dek(
    dek: &[u8; 32],
    plaintext: &[u8],
    aad: &[u8],
) -> Result<([u8; 24], Vec<u8>), NexxError> {
    let cipher = XChaCha20Poly1305::new_from_slice(dek)
        .map_err(|e| NexxError::CryptoError(format!("DEK init error: {}", e)))?;
    let nonce = generate_nonce();
    let ciphertext = cipher
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: plaintext,
                aad,
            },
        )
        .map_err(|_| NexxError::CryptoError("Encryption failed".into()))?;
    Ok((nonce, ciphertext))
}

/// Decrypt ciphertext with the DEK using XChaCha20-Poly1305.
pub fn decrypt_with_dek(
    dek: &[u8; 32],
    nonce: &[u8; 24],
    ciphertext: &[u8],
    aad: &[u8],
) -> Result<Zeroizing<Vec<u8>>, NexxError> {
    let cipher = XChaCha20Poly1305::new_from_slice(dek)
        .map_err(|_| NexxError::CryptoError("DEK init error".into()))?;
    let plaintext = cipher
        .decrypt(
            nonce.into(),
            Payload {
                msg: ciphertext,
                aad,
            },
        )
        .map_err(|_| NexxError::CryptoError("Decryption failed".into()))?;
    Ok(Zeroizing::new(plaintext))
}
