//! The sync keys of an unlocked session, read from the sealed sync secrets.
//!
//! The secrets are the JSON object Dart stores through `sync_secrets_set`
//! (encrypted under the DEK). Only the record keys are taken from it: the
//! active key `vault_key` (version `vault_key_version`, 1 when absent) and,
//! during a key rotation, `pending_key` with `pending_key_version`. New blobs
//! are written under the pending key while one is held, as
//! `SyncCrypto.writeKeyVersion` does in Dart, so every edit also moves the
//! rotation sweep forward.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use zeroize::Zeroizing;

use crate::errors::NexxError;

pub struct SyncKey {
    pub version: u32,
    pub key: Zeroizing<[u8; 32]>,
}

pub struct SyncKeyring {
    pub active: SyncKey,
    pub pending: Option<SyncKey>,
}

impl SyncKeyring {
    /// Parse the decrypted secrets. Fails closed: a missing or malformed
    /// active key is an error, never a default key.
    pub fn from_secrets_json(secrets: &[u8]) -> Result<Self, NexxError> {
        let value: serde_json::Value = serde_json::from_slice(secrets)
            .map_err(|_| NexxError::StorageError("Sync secrets are not valid JSON".into()))?;
        let field = |name: &str| value.get(name).and_then(|v| v.as_str()).unwrap_or("");

        let active_version = match field("vault_key_version") {
            "" => 1,
            v => parse_version(v)?,
        };
        let active = SyncKey {
            version: active_version,
            key: decode_key(field("vault_key"))
                .ok_or_else(|| NexxError::StorageError("Sync key is missing".into()))?,
        };
        // A pending key counts only with its version, as in Dart
        // (`SettingsStore.syncPendingKeyVersion`).
        let pending = match (
            decode_key(field("pending_key")),
            field("pending_key_version"),
        ) {
            (Some(key), v) if !v.is_empty() => Some(SyncKey {
                version: parse_version(v)?,
                key,
            }),
            _ => None,
        };
        Ok(Self { active, pending })
    }

    /// The key new blobs are encrypted with: the rotation target while one is
    /// held, otherwise the active key.
    pub fn write_key(&self) -> &SyncKey {
        self.pending.as_ref().unwrap_or(&self.active)
    }
}

fn parse_version(v: &str) -> Result<u32, NexxError> {
    v.trim()
        .parse::<u32>()
        .ok()
        .filter(|n| *n > 0)
        .ok_or_else(|| NexxError::StorageError("Invalid sync key version".into()))
}

fn decode_key(b64: &str) -> Option<Zeroizing<[u8; 32]>> {
    if b64.is_empty() {
        return None;
    }
    let bytes = Zeroizing::new(URL_SAFE_NO_PAD.decode(b64.trim_end_matches('=')).ok()?);
    let key: [u8; 32] = bytes.as_slice().try_into().ok()?;
    Some(Zeroizing::new(key))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn b64(byte: u8) -> String {
        URL_SAFE_NO_PAD.encode([byte; 32])
    }

    #[test]
    fn active_key_defaults_to_version_one() {
        let json = format!(r#"{{"vault_key":"{}"}}"#, b64(7));
        let ring = SyncKeyring::from_secrets_json(json.as_bytes()).unwrap();
        assert_eq!(ring.write_key().version, 1);
        assert_eq!(*ring.write_key().key, [7; 32]);
    }

    #[test]
    fn a_rotation_in_progress_writes_under_the_pending_key() {
        let json = format!(
            r#"{{"vault_key":"{}","vault_key_version":"2","pending_key":"{}","pending_key_version":"3"}}"#,
            b64(1),
            b64(2)
        );
        let ring = SyncKeyring::from_secrets_json(json.as_bytes()).unwrap();
        assert_eq!(ring.active.version, 2);
        assert_eq!(ring.write_key().version, 3);
        assert_eq!(*ring.write_key().key, [2; 32]);
    }

    #[test]
    fn a_pending_key_without_its_version_is_ignored() {
        let json = format!(r#"{{"vault_key":"{}","pending_key":"{}"}}"#, b64(1), b64(2));
        let ring = SyncKeyring::from_secrets_json(json.as_bytes()).unwrap();
        assert_eq!(ring.write_key().version, 1);
    }

    #[test]
    fn a_missing_or_short_active_key_fails_closed() {
        assert!(SyncKeyring::from_secrets_json(br#"{"device_private_key":"x"}"#).is_err());
        let short = URL_SAFE_NO_PAD.encode([1u8; 16]);
        let json = format!(r#"{{"vault_key":"{short}"}}"#);
        assert!(SyncKeyring::from_secrets_json(json.as_bytes()).is_err());
        let json = format!(r#"{{"vault_key":"{}","vault_key_version":"0"}}"#, b64(1));
        assert!(SyncKeyring::from_secrets_json(json.as_bytes()).is_err());
    }
}
