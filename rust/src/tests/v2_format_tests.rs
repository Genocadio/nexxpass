//! Vault Format v2 unit tests (`docs/vault-format.md` §8).
//!
//! These cover the parts of v2 that are independent of a full vault session:
//! header serialisation/rejection rules, padding buckets, and the `rid`-bound
//! record envelope.

#[cfg(test)]
mod tests {
    use crate::errors::NexxError;
    use crate::vault::header::{
        resolve_crypto_profile, KeySlot, VaultHeader, AEAD_ID_XCHACHA20_POLY1305,
        CRYPTO_PROFILE_ARGON2ID_V1, DEFAULT_KDF_ITERATIONS, DEFAULT_KDF_MEMORY_KIB,
        DEFAULT_KDF_PARALLELISM, FORMAT_VERSION_V2, HEADER_BASE_SIZE_V2, KDF_ID_ARGON2ID,
        KEY_SLOT_SIZE, MAGIC, SLOT_TYPE_MASTER_PASSWORD,
    };
    use crate::vault::manifest::{padded_manifest_len, MANIFEST_PAD_MIN, MANIFEST_PAD_STEP};
    use crate::vault::records::{
        decrypt_record_v2, encrypt_record_v2, padded_record_len, LoginData, RecordPlaintext,
        RecordType, RECORD_NONCE_SIZE, RECORD_PAD_MIN, RECORD_PAD_STEP, RECORD_SCHEMA_VERSION,
        RECORD_TAG_SIZE,
    };
    use rand::rngs::OsRng;
    use rand::RngCore;

    fn sample_header() -> VaultHeader {
        let mut salt = [0u8; 16];
        OsRng.fill_bytes(&mut salt);
        VaultHeader::new_v2(
            KDF_ID_ARGON2ID,
            DEFAULT_KDF_MEMORY_KIB,
            DEFAULT_KDF_ITERATIONS,
            DEFAULT_KDF_PARALLELISM,
            salt,
            AEAD_ID_XCHACHA20_POLY1305,
            vec![KeySlot {
                slot_id: 1,
                slot_type: SLOT_TYPE_MASTER_PASSWORD,
                nonce: [7u8; 24],
                wrapped_dek: [9u8; 48],
            }],
        )
        .expect("new_v2")
    }

    fn sample_plaintext(uuid: &str) -> RecordPlaintext {
        RecordPlaintext {
            schema_version: RECORD_SCHEMA_VERSION,
            uuid: uuid.to_string(),
            title: "Title".to_string(),
            notes: None,
            url: Some("https://example.com".to_string()),
            tags: vec!["a".to_string()],
            favorite: false,
            archived: false,
            created_at: 1,
            updated_at: 2,
            record_type: RecordType::Login,
            login: Some(LoginData {
                username: "user".to_string(),
                password: "hunter2".to_string(),
                totp: None,
                uris: vec![],
                second_password: None,
                password_changed_at: None,
            }),
            uris: vec![],
            secure_note: None,
            card: None,
            identity: None,
            ssh_key: None,
            wifi: None,
            database: None,
            api_credential: None,
            environment: None,
            passkey: None,
            custom_fields: vec![],
            security_questions: vec![],
            password_history: vec![],
            linked_records: vec![],
            folder_uuid: None,
            attachments: vec![],
            trashed_at: None,
        }
    }

    #[test]
    fn test_header_v2_roundtrip() {
        let header = sample_header();
        let bytes = header.to_bytes();

        assert_eq!(bytes.len(), HEADER_BASE_SIZE_V2 + KEY_SLOT_SIZE);
        assert_eq!(&bytes[0..8], MAGIC);
        assert_eq!(u16::from_le_bytes([bytes[8], bytes[9]]), FORMAT_VERSION_V2);
        assert_eq!(bytes[10], CRYPTO_PROFILE_ARGON2ID_V1);
        assert_eq!(bytes[27], 0, "reserved byte must be zero");
        assert_eq!(bytes[28], 1, "slot_count");

        let parsed = VaultHeader::from_bytes(&bytes).expect("parse");
        assert_eq!(parsed.format_version, FORMAT_VERSION_V2);
        assert_eq!(parsed.profile, CRYPTO_PROFILE_ARGON2ID_V1);
        assert_eq!(parsed.kdf_memory_kib, DEFAULT_KDF_MEMORY_KIB);
        assert_eq!(parsed.slots.len(), 1);
        assert_eq!(parsed.slots[0].wrapped_dek, [9u8; 48]);
    }

    #[test]
    fn test_header_v2_rejects_nonzero_reserved_byte() {
        let mut bytes = sample_header().to_bytes();
        bytes[27] = 1;
        let result = VaultHeader::from_bytes(&bytes);
        assert!(
            matches!(result, Err(NexxError::CryptoError(_))),
            "Non-zero reserved byte must be rejected, got: {:?}",
            result
        );
    }

    #[test]
    fn test_header_v2_rejects_unknown_profile() {
        let mut bytes = sample_header().to_bytes();
        bytes[10] = 99;
        let result = VaultHeader::from_bytes(&bytes);
        assert!(
            matches!(
                result,
                Err(NexxError::UnsupportedCryptoProfile { found: 99 })
            ),
            "Unknown profile must be rejected, got: {:?}",
            result
        );
    }

    #[test]
    fn test_resolve_crypto_profile_unknown_rejected() {
        assert!(resolve_crypto_profile(CRYPTO_PROFILE_ARGON2ID_V1).is_ok());
        assert!(matches!(
            resolve_crypto_profile(0),
            Err(NexxError::UnsupportedCryptoProfile { found: 0 })
        ));
    }

    #[test]
    fn test_padding_buckets() {
        assert_eq!(padded_record_len(0), RECORD_PAD_MIN);
        assert_eq!(padded_record_len(1), RECORD_PAD_MIN);
        assert_eq!(padded_record_len(RECORD_PAD_MIN), RECORD_PAD_MIN);
        assert_eq!(
            padded_record_len(RECORD_PAD_MIN + 1),
            RECORD_PAD_MIN + RECORD_PAD_STEP
        );
        assert_eq!(
            padded_record_len(RECORD_PAD_MIN + RECORD_PAD_STEP),
            RECORD_PAD_MIN + RECORD_PAD_STEP
        );
        assert_eq!(padded_record_len(5000), 5120);

        assert_eq!(padded_manifest_len(0), MANIFEST_PAD_MIN);
        assert_eq!(
            padded_manifest_len(MANIFEST_PAD_MIN + 1),
            MANIFEST_PAD_MIN + MANIFEST_PAD_STEP
        );
        assert_eq!(padded_manifest_len(5000), 8192);
    }

    #[test]
    fn test_record_envelope_is_padded() {
        let dek = [0x11u8; 32];
        let header_bytes = vec![0u8; 64];
        let pt = sample_plaintext("uuid-a");

        let envelope = encrypt_record_v2(&dek, &header_bytes, 1, &pt).expect("encrypt");
        // 24-byte nonce + padded plaintext + 16-byte tag; the padded payload
        // must be RECORD_PAD_MIN or the next RECORD_PAD_STEP multiple.
        let padded = envelope.len() - RECORD_NONCE_SIZE - RECORD_TAG_SIZE;
        assert!(padded >= RECORD_PAD_MIN, "padded {padded} < floor");
        assert_eq!(
            padded % RECORD_PAD_STEP,
            0,
            "padded {padded} not step-aligned"
        );
        assert_eq!(
            padded,
            padded_record_len(serde_json::to_vec(&pt).unwrap().len())
        );

        let decrypted = decrypt_record_v2(&dek, &header_bytes, 1, &envelope).expect("decrypt");
        assert_eq!(decrypted.uuid, "uuid-a");
        assert_eq!(
            decrypted.login.as_ref().map(|l| l.password.as_str()),
            Some("hunter2")
        );
    }

    #[test]
    fn test_record_envelope_wrong_rid_fails() {
        let dek = [0x22u8; 32];
        let header_bytes = vec![0u8; 64];
        let pt = sample_plaintext("uuid-b");

        let envelope = encrypt_record_v2(&dek, &header_bytes, 1, &pt).expect("encrypt");
        // Storing it under a different row id must fail authentication.
        let stolen = decrypt_record_v2(&dek, &header_bytes, 2, &envelope);
        assert!(
            matches!(stolen, Err(NexxError::CryptoError(_))),
            "Envelope relocated to another rid must fail, got: {:?}",
            stolen
        );
    }
}
