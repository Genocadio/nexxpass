//! Vault header byte layout (AGENTS2 §4) — v1 and v2.
//!
//! ## v1 layout (format_version = 1)
//! ```text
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
//!   43     ...    key slots (74 bytes each)
//! ```
//!
//! ## v2 layout (format_version = 2, see docs/vault-format.md §8)
//! ```text
//!   Offset  Size  Field
//!    0       8    magic = "NEXXVLT\0"
//!    8       2    format_version (u16 LE) = 2
//!   10       1    crypto_profile (u8) — resolves KDF params + AEAD via registry
//!   11      16    kdf_salt
//!   27       1    reserved (MUST be 0)
//!   28       1    slot_count (u8)
//!   29     ...    key slots (74 bytes each)
//! ```
//!
//! Key slot (74 bytes, identical in both versions):
//!    0       1    slot_id (u8)
//!    1       1    slot_type (u8): 1=master-pw, 2=keystore, 3=recovery(reserved),
//!                 4=master-pw + device Secret Key
//!    2      24    nonce
//!   26      48    wrapped_dek (32-byte ciphertext + 16-byte tag)
//!
//! ## AAD rules
//!   - **Slot wraps.** v1: header truncated to the slots below and including
//!     the wrapping slot, with that slot's `wrapped_dek` zeroed (higher slots
//!     dropped). v2: `header[0..28] || slot_index`, independent of *all* slot
//!     contents, so re-wrapping one slot never invalidates another.
//!   - **Records/manifest.** Bound to the header *config bytes*:
//!     v1 = offsets `0..42`, v2 = offsets `0..28`. These exclude `slot_count`
//!     and every slot, so enrolling/removing slots never requires re-encryption.

use crate::errors::NexxError;

pub const MAGIC: &[u8; 8] = b"NEXXVLT\0";

pub const FORMAT_VERSION_V1: u16 = 1;
pub const FORMAT_VERSION_V2: u16 = 2;
/// Format version used for newly created vaults.
pub const FORMAT_VERSION: u16 = FORMAT_VERSION_V2;

pub const KDF_ID_ARGON2ID: u16 = 1;
pub const AEAD_ID_XCHACHA20_POLY1305: u16 = 1;

/// Crypto profile 1: Argon2id (64 MiB / 3 / 4) + XChaCha20-Poly1305.
pub const CRYPTO_PROFILE_ARGON2ID_V1: u8 = 1;

/// Slot types. Type 3 is reserved for a future recovery code.
pub const SLOT_TYPE_MASTER_PASSWORD: u8 = 1;
pub const SLOT_TYPE_ANDROID_KEYSTORE: u8 = 2;
#[allow(dead_code)]
pub const SLOT_TYPE_RECOVERY_CODE: u8 = 3;
/// Master password with this device's Secret Key mixed in (`device_key`).
pub const SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY: u8 = 4;

pub const KEY_SLOT_SIZE: usize = 74; // slot_id + slot_type + nonce(24) + wrapped_dek(48)

// ── v1 geometry ──────────────────────────────────────────────────────────────
pub const HEADER_BASE_SIZE_V1: usize = 43; // before slots
pub const HEADER_CONFIG_SIZE_V1: usize = 42; // magic .. aead_id (excl. slot_count)

// ── v2 geometry ──────────────────────────────────────────────────────────────
pub const HEADER_BASE_SIZE_V2: usize = 29; // before slots
pub const HEADER_CONFIG_SIZE_V2: usize = 28; // magic .. reserved (excl. slot_count)

/// Default Argon2id parameters (AGENTS2 §3) — profile 1.
pub const DEFAULT_KDF_MEMORY_KIB: u32 = 65_536; // 64 MiB
pub const DEFAULT_KDF_ITERATIONS: u32 = 3;
pub const DEFAULT_KDF_PARALLELISM: u32 = 4;

/// Resolved cryptographic parameters for a `crypto_profile` byte.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CryptoProfile {
    pub kdf_id: u16,
    pub kdf_memory_kib: u32,
    pub kdf_iterations: u32,
    pub kdf_parallelism: u32,
    pub aead_id: u16,
}

/// Resolve a `crypto_profile` byte against the compiled-in registry.
///
/// A vault whose profile is unknown cannot be opened (parameters cannot be
/// silently downgraded because the profile byte is AAD-bound into every slot).
pub fn resolve_crypto_profile(profile: u8) -> Result<CryptoProfile, NexxError> {
    match profile {
        CRYPTO_PROFILE_ARGON2ID_V1 => Ok(CryptoProfile {
            kdf_id: KDF_ID_ARGON2ID,
            kdf_memory_kib: DEFAULT_KDF_MEMORY_KIB,
            kdf_iterations: DEFAULT_KDF_ITERATIONS,
            kdf_parallelism: DEFAULT_KDF_PARALLELISM,
            aead_id: AEAD_ID_XCHACHA20_POLY1305,
        }),
        other => Err(NexxError::UnsupportedCryptoProfile { found: other }),
    }
}

/// Find the profile id matching a set of v1 parameters (used by migration).
/// Returns `None` if no registered profile matches, in which case the vault
/// cannot be migrated by this build.
pub fn profile_id_for_params(
    kdf_id: u16,
    kdf_memory_kib: u32,
    kdf_iterations: u32,
    kdf_parallelism: u32,
    aead_id: u16,
) -> Option<u8> {
    let p = resolve_crypto_profile(CRYPTO_PROFILE_ARGON2ID_V1).ok()?;
    if p.kdf_id == kdf_id
        && p.kdf_memory_kib == kdf_memory_kib
        && p.kdf_iterations == kdf_iterations
        && p.kdf_parallelism == kdf_parallelism
        && p.aead_id == aead_id
    {
        Some(CRYPTO_PROFILE_ARGON2ID_V1)
    } else {
        None
    }
}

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

/// Parsed vault header (logical model covering both formats).
///
/// For a v1 header, `profile` is `0` and the explicit `kdf_*`/`aead_id` fields
/// are authoritative. For a v2 header, `profile` is authoritative and the
/// explicit fields are resolved from it for convenience.
#[derive(Debug, Clone)]
pub struct VaultHeader {
    pub format_version: u16,
    pub profile: u8,
    pub kdf_id: u16,
    pub kdf_memory_kib: u32,
    pub kdf_iterations: u32,
    pub kdf_parallelism: u32,
    pub kdf_salt: [u8; 16],
    pub aead_id: u16,
    pub slots: Vec<KeySlot>,
}

impl VaultHeader {
    /// Serialise the header to its canonical byte representation for its
    /// `format_version`. The returned bytes are used as the on-disk value and
    /// as the base for the config/AAD bytes.
    pub fn to_bytes(&self) -> Vec<u8> {
        if self.format_version == FORMAT_VERSION_V1 {
            self.to_bytes_v1()
        } else {
            self.to_bytes_v2()
        }
    }

    fn to_bytes_v1(&self) -> Vec<u8> {
        let mut buf = Vec::with_capacity(HEADER_BASE_SIZE_V1 + self.slots.len() * KEY_SLOT_SIZE);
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

    fn to_bytes_v2(&self) -> Vec<u8> {
        let mut buf = Vec::with_capacity(HEADER_BASE_SIZE_V2 + self.slots.len() * KEY_SLOT_SIZE);
        buf.extend_from_slice(MAGIC);
        buf.extend_from_slice(&FORMAT_VERSION_V2.to_le_bytes());
        buf.push(self.profile);
        buf.extend_from_slice(&self.kdf_salt);
        buf.push(0); // reserved
        buf.push(self.slots.len() as u8);
        for slot in &self.slots {
            buf.push(slot.slot_id);
            buf.push(slot.slot_type);
            buf.extend_from_slice(&slot.nonce);
            buf.extend_from_slice(&slot.wrapped_dek);
        }
        buf
    }

    /// Parse a header from bytes. Dispatches on the declared format version.
    pub fn from_bytes(data: &[u8]) -> Result<Self, NexxError> {
        if data.len() < 10 {
            return Err(NexxError::CryptoError("Header too short".into()));
        }
        if &data[0..8] != MAGIC {
            return Err(NexxError::CryptoError("Invalid vault magic".into()));
        }
        let format_version = u16::from_le_bytes([data[8], data[9]]);
        match format_version {
            FORMAT_VERSION_V1 => Self::parse_v1(data, format_version),
            FORMAT_VERSION_V2 => Self::parse_v2(data, format_version),
            _ => Err(NexxError::UnsupportedFormatVersion {
                found: format_version,
                supported: FORMAT_VERSION,
            }),
        }
    }

    fn parse_v1(data: &[u8], format_version: u16) -> Result<Self, NexxError> {
        if data.len() < HEADER_BASE_SIZE_V1 {
            return Err(NexxError::CryptoError("Header too short".into()));
        }
        let kdf_id = u16::from_le_bytes([data[10], data[11]]);
        let kdf_memory_kib = u32::from_le_bytes([data[12], data[13], data[14], data[15]]);
        let kdf_iterations = u32::from_le_bytes([data[16], data[17], data[18], data[19]]);
        let kdf_parallelism = u32::from_le_bytes([data[20], data[21], data[22], data[23]]);
        let kdf_salt: [u8; 16] = data[24..40]
            .try_into()
            .map_err(|_| NexxError::CryptoError("KDF salt size error".into()))?;
        let aead_id = u16::from_le_bytes([data[40], data[41]]);

        if profile_id_for_params(
            kdf_id,
            kdf_memory_kib,
            kdf_iterations,
            kdf_parallelism,
            aead_id,
        )
        .is_none()
        {
            return Err(NexxError::CryptoError(
                "KDF parameters do not match any supported crypto profile".into(),
            ));
        }

        let slot_count = data[42] as usize;

        let required_len = HEADER_BASE_SIZE_V1 + slot_count * KEY_SLOT_SIZE;
        if data.len() < required_len {
            return Err(NexxError::CryptoError("Header truncated".into()));
        }
        let slots = parse_slots(data, HEADER_BASE_SIZE_V1, slot_count)?;

        Ok(VaultHeader {
            format_version,
            profile: 0,
            kdf_id,
            kdf_memory_kib,
            kdf_iterations,
            kdf_parallelism,
            kdf_salt,
            aead_id,
            slots,
        })
    }

    fn parse_v2(data: &[u8], format_version: u16) -> Result<Self, NexxError> {
        if data.len() < HEADER_BASE_SIZE_V2 {
            return Err(NexxError::CryptoError("Header too short".into()));
        }
        let profile = data[10];
        let resolved = resolve_crypto_profile(profile)?;
        let kdf_salt: [u8; 16] = data[11..27]
            .try_into()
            .map_err(|_| NexxError::CryptoError("KDF salt size error".into()))?;
        if data[27] != 0 {
            return Err(NexxError::CryptoError(
                "Reserved header byte must be zero".into(),
            ));
        }
        let slot_count = data[28] as usize;

        let required_len = HEADER_BASE_SIZE_V2 + slot_count * KEY_SLOT_SIZE;
        if data.len() < required_len {
            return Err(NexxError::CryptoError("Header truncated".into()));
        }
        let slots = parse_slots(data, HEADER_BASE_SIZE_V2, slot_count)?;

        Ok(VaultHeader {
            format_version,
            profile,
            kdf_id: resolved.kdf_id,
            kdf_memory_kib: resolved.kdf_memory_kib,
            kdf_iterations: resolved.kdf_iterations,
            kdf_parallelism: resolved.kdf_parallelism,
            kdf_salt,
            aead_id: resolved.aead_id,
            slots,
        })
    }

    /// Construct a v2 header from explicit parameters, resolving the matching
    /// profile. Returns an error if no registered profile matches.
    pub fn new_v2(
        kdf_id: u16,
        kdf_memory_kib: u32,
        kdf_iterations: u32,
        kdf_parallelism: u32,
        kdf_salt: [u8; 16],
        aead_id: u16,
        slots: Vec<KeySlot>,
    ) -> Result<Self, NexxError> {
        let profile = profile_id_for_params(
            kdf_id,
            kdf_memory_kib,
            kdf_iterations,
            kdf_parallelism,
            aead_id,
        )
        .ok_or(NexxError::UnsupportedCryptoProfile { found: 0 })?;
        Ok(VaultHeader {
            format_version: FORMAT_VERSION_V2,
            profile,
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

fn parse_slots(data: &[u8], base: usize, slot_count: usize) -> Result<Vec<KeySlot>, NexxError> {
    let mut slots = Vec::with_capacity(slot_count);
    for i in 0..slot_count {
        let off = base + i * KEY_SLOT_SIZE;
        let slot_id = data[off];
        let slot_type = data[off + 1];
        let nonce: [u8; 24] = data[off + 2..off + 26]
            .try_into()
            .map_err(|_| NexxError::CryptoError("Slot nonce size error".into()))?;
        let wrapped_dek: [u8; 48] = data[off + 26..off + 74]
            .try_into()
            .map_err(|_| NexxError::CryptoError("Slot wrapped_dek size error".into()))?;
        slots.push(KeySlot {
            slot_id,
            slot_type,
            nonce,
            wrapped_dek,
        });
    }
    Ok(slots)
}

/// Number of config bytes for a serialised header, chosen by its declared
/// format version. Falls back to the v1 size for anything unparseable, which
/// callers treat as an error before using the bytes.
fn config_size_for(header_bytes: &[u8]) -> usize {
    if header_bytes.len() >= 10
        && u16::from_le_bytes([header_bytes[8], header_bytes[9]]) == FORMAT_VERSION_V2
    {
        HEADER_CONFIG_SIZE_V2
    } else {
        HEADER_CONFIG_SIZE_V1
    }
}

/// The invariant "config bytes" of a serialised header used as the stable
/// binding for record and manifest AEAD operations.
///
/// These bytes must not change when slots are added, removed, or re-wrapped,
/// otherwise records and the manifest would need re-encryption. They DO change
/// if the KDF parameters or salt change, which is exactly the downgrade an
/// attacker must not be able to slip past.
pub fn header_config_bytes(header_bytes: &[u8]) -> &[u8] {
    let size = config_size_for(header_bytes);
    &header_bytes[..size.min(header_bytes.len())]
}

/// Build the stable AAD bytes for key slot `slot_idx` in `header`.
///
/// - v2: `header[0..28] || slot_index`. Independent of every slot's contents,
///   so adding, removing, re-wrapping, or reordering any slot leaves all other
///   slots valid.
/// - v1 (legacy): header truncated to the slots below and including `slot_idx`,
///   with that slot's `wrapped_dek` zeroed. Higher slots are dropped, so adding
///   slot 2 does not invalidate slot 1. Retained only for reading/migrating v1.
pub fn header_aad_for_slot(header: &VaultHeader, slot_idx: usize) -> Vec<u8> {
    if header.format_version == FORMAT_VERSION_V2 {
        let mut out = header.to_bytes();
        out.truncate(HEADER_CONFIG_SIZE_V2);
        out.push(slot_idx as u8);
        out
    } else {
        let mut h = header.clone();
        h.slots.truncate(slot_idx + 1);
        if let Some(slot) = h.slots.last_mut() {
            slot.wrapped_dek = [0u8; 48];
        }
        h.to_bytes()
    }
}
