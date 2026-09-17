//! Vault header byte layout (AGENTS2 §4).
//!
//! The header is:
//!   Offset  Size  Field
//!    0       8    magic = "NEXXVLT\0"
//!    8       2    format_version (u16 LE) = 1
//!   10       2    kdf_id (u16 LE) = 1 (Argon2id)
//!   12       4    kdf_memory_kib (u32 LE)
//!   16       4    kdf_iterations (u32 LE)
//!   20       4    kdf_parallelism (u32 LE)
//!   24      16    kdf_salt
//!   40       2    aead_id (u16 LE) = 1 (XChaCha20-Poly1305)
//!   42       1    slot_count (u8)
//!   43     ...    key slots (73 bytes each)
//!
//! Key slot (73 bytes):
//!   0       1    slot_id (u8)
//!   1       1    slot_type (u8): 1=master-pw, 2=keystore(reserved), 3=recovery(reserved)
//!   2      24    nonce
//!  26      48    wrapped_dek (32-byte ciphertext + 16-byte tag)
//!
//! The ENTIRE header bytes are used as AAD for every AEAD operation.

use crate::errors::NexxError;

pub const MAGIC: &[u8; 8] = b"NEXXVLT\0";
pub const FORMAT_VERSION: u16 = 1;
pub const KDF_ID_ARGON2ID: u16 = 1;
pub const AEAD_ID_XCHACHA20_POLY1305: u16 = 1;

/// Slot types. Slots 2 and 3 are reserved for Task 3 / future.
pub const SLOT_TYPE_MASTER_PASSWORD: u8 = 1;
#[allow(dead_code)]
pub const SLOT_TYPE_ANDROID_KEYSTORE: u8 = 2;
#[allow(dead_code)]
pub const SLOT_TYPE_RECOVERY_CODE: u8 = 3;

pub const KEY_SLOT_SIZE: usize = 73;
pub const HEADER_BASE_SIZE: usize = 43; // before slots

/// Default Argon2id parameters (AGENTS2 §3).
pub const DEFAULT_KDF_MEMORY_KIB: u32 = 65_536; // 64 MiB
pub const DEFAULT_KDF_ITERATIONS: u32 = 3;
pub const DEFAULT_KDF_PARALLELISM: u32 = 4;

/// A single key slot wrapping the DEK.
#[derive(Debug, Clone)]
pub struct KeySlot {
    pub slot_id: u8,
    pub slot_type: u8,
    /// 24-byte XChaCha20-Poly1305 nonce used to wrap the DEK.
    pub nonce: [u8; 24],
    /// 48-byte wrapped DEK (32-byte ciphertext + 16-byte AEAD tag).
    pub wrapped_dek: [u8; 48],
}

/// Parsed vault header.
#[derive(Debug, Clone)]
pub struct VaultHeader {
    pub format_version: u16,
    pub kdf_id: u16,
    pub kdf_memory_kib: u32,
    pub kdf_iterations: u32,
    pub kdf_parallelism: u32,
    pub kdf_salt: [u8; 16],
    pub aead_id: u16,
    pub slots: Vec<KeySlot>,
}

impl VaultHeader {
    /// Serialise the header to the canonical byte representation.
    /// The returned bytes are used as AAD for all AEAD operations.
    pub fn to_bytes(&self) -> Vec<u8> {
        let mut buf = Vec::with_capacity(HEADER_BASE_SIZE + self.slots.len() * KEY_SLOT_SIZE);
        buf.extend_from_slice(MAGIC);
        buf.extend_from_slice(&self.format_version.to_le_bytes());
        buf.extend_from_slice(&self.kdf_id.to_le_bytes());
        buf.extend_from_slice(&self.kdf_memory_kib.to_le_bytes());
        buf.extend_from_slice(&self.kdf_iterations.to_le_bytes());
        buf.extend_from_slice(&self.kdf_parallelism.to_le_bytes());
        buf.extend_from_slice(&self.kdf_salt);
        buf.extend_from_slice(&self.aead_id.to_le_bytes());
        buf.push(self.slots.len() as u8);
        for slot in &self.slots {
            buf.push(slot.slot_id);
            buf.push(slot.slot_type);
            buf.extend_from_slice(&slot.nonce);
            buf.extend_from_slice(&slot.wrapped_dek);
        }
        buf
    }

    /// Parse a header from bytes. Returns an error if the magic or version
    /// is unrecognised.
    pub fn from_bytes(data: &[u8]) -> Result<Self, NexxError> {
        if data.len() < HEADER_BASE_SIZE {
            return Err(NexxError::CryptoError("Header too short".into()));
        }
        if &data[0..8] != MAGIC {
            return Err(NexxError::CryptoError("Invalid vault magic".into()));
        }
        let format_version = u16::from_le_bytes([data[8], data[9]]);
        if format_version != FORMAT_VERSION {
            return Err(NexxError::UnsupportedFormatVersion {
                found: format_version,
                supported: FORMAT_VERSION,
            });
        }
        let kdf_id = u16::from_le_bytes([data[10], data[11]]);
        let kdf_memory_kib = u32::from_le_bytes([data[12], data[13], data[14], data[15]]);
        let kdf_iterations = u32::from_le_bytes([data[16], data[17], data[18], data[19]]);
        let kdf_parallelism = u32::from_le_bytes([data[20], data[21], data[22], data[23]]);
        let kdf_salt: [u8; 16] = data[24..40]
            .try_into()
            .map_err(|_| NexxError::CryptoError("KDF salt size error".into()))?;
        let aead_id = u16::from_le_bytes([data[40], data[41]]);
        let slot_count = data[42] as usize;

        let required_len = HEADER_BASE_SIZE + slot_count * KEY_SLOT_SIZE;
        if data.len() < required_len {
            return Err(NexxError::CryptoError("Header truncated".into()));
        }

        let mut slots = Vec::with_capacity(slot_count);
        for i in 0..slot_count {
            let base = HEADER_BASE_SIZE + i * KEY_SLOT_SIZE;
            let slot_id = data[base];
            let slot_type = data[base + 1];
            let nonce: [u8; 24] = data[base + 2..base + 26]
                .try_into()
                .map_err(|_| NexxError::CryptoError("Slot nonce size error".into()))?;
            let wrapped_dek: [u8; 48] = data[base + 26..base + 74]
                .try_into()
                .map_err(|_| NexxError::CryptoError("Slot wrapped_dek size error".into()))?;
            slots.push(KeySlot {
                slot_id,
                slot_type,
                nonce,
                wrapped_dek,
            });
        }

        Ok(VaultHeader {
            format_version,
            kdf_id,
            kdf_memory_kib,
            kdf_iterations,
            kdf_parallelism,
            kdf_salt,
            aead_id,
            slots,
        })
    }
}
