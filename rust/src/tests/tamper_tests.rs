//! Tamper detection tests (AGENTS2 §18).
//!
//! These tests verify that:
//!   - Tampered record ciphertext fails authentication
//!   - Tampered header (flip a byte of kdf_memory_kib) fails to unlock
//!   - Deleted record row is detected by manifest check
//!   - Record rolled back to older ciphertext is detected
//!   - Record ciphertext copied onto wrong UUID fails to decrypt
//!   - Unsupported format_version is rejected

#[cfg(test)]
mod tests {
    use crate::api::core::*;
    use crate::database;
    use crate::errors::{IntegrityFailureKind, NexxError};
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    fn setup_vault_with_record(path: &str) -> String {
        create_vault(path.to_string(), b"tampertest".to_vec()).expect("create");
        unlock_vault(path.to_string(), b"tampertest".to_vec()).expect("unlock");
        let uuid = add_record(NewRecord {
            title: "TamperTarget".to_string(),
            username: "user".to_string(),
            password: "secret".to_string(),
            url: None,
            notes: None,
            tags: vec![],
        })
        .expect("add");
        lock_vault().expect("lock");
        uuid
    }

    #[test]
    fn test_tampered_record_ciphertext_fails() {
        let (_tmp, path) = temp_db_path();
        let uuid = setup_vault_with_record(&path);

        // Directly tamper with the record ciphertext in SQLite.
        {
            let conn = database::open_db(&path).expect("open db");
            let records = database::load_all_records(&conn).expect("load");
            let mut rec = records.into_iter().find(|r| r.uuid == uuid).expect("find");
            rec.ciphertext[0] ^= 0xFF; // flip a byte
            database::upsert_record(&conn, &rec).expect("upsert tampered");
        }

        // Unlock should fail — manifest hash won't match.
        let result = unlock_vault(path.clone(), b"tampertest".to_vec());
        assert!(
            matches!(
                result,
                Err(NexxError::VaultIntegrityError {
                    kind: IntegrityFailureKind::CiphertextHashMismatch
                })
            ),
            "Expected CiphertextHashMismatch, got: {:?}",
            result
        );
    }

    #[test]
    fn test_tampered_header_fails_unlock() {
        let (_tmp, path) = temp_db_path();
        create_vault(path.clone(), b"headertest".to_vec()).expect("create");

        // Load the header and flip a byte in kdf_memory_kib (offset 12).
        {
            let conn = database::open_db(&path).expect("open db");
            let mut header_bytes = database::load_header(&conn).expect("load header");
            header_bytes[12] ^= 0x01; // flip one bit in kdf_memory_kib
            database::save_header(&conn, &header_bytes).expect("save tampered header");
        }

        // Unlock must fail because KEK derivation will use wrong parameters,
        // and the DEK unwrap (AEAD) will fail authentication.
        let result = unlock_vault(path.clone(), b"headertest".to_vec());
        assert!(result.is_err(), "Tampered header must cause unlock to fail");
        // Accept either InvalidMasterPassword (AEAD tag mismatch) or CryptoError
        // (argon2 param error from malformed memory value).
        assert!(
            matches!(
                result,
                Err(NexxError::InvalidMasterPassword) | Err(NexxError::CryptoError(_))
            ),
            "Got unexpected error: {:?}",
            result
        );
    }

    #[test]
    fn test_deleted_record_detected_by_manifest() {
        let (_tmp, path) = temp_db_path();
        let uuid = setup_vault_with_record(&path);

        // Delete the record row directly without updating the manifest.
        {
            let conn = database::open_db(&path).expect("open db");
            conn.execute(
                "DELETE FROM records WHERE uuid = ?1",
                rusqlite::params![uuid],
            )
            .expect("direct delete");
        }

        // Unlock must detect the missing record.
        let result = unlock_vault(path.clone(), b"tampertest".to_vec());
        assert!(
            matches!(
                result,
                Err(NexxError::VaultIntegrityError {
                    kind: IntegrityFailureKind::MissingRecord
                })
            ),
            "Expected MissingRecord, got: {:?}",
            result
        );
    }

    #[test]
    fn test_extra_record_without_manifest_entry_detected() {
        let (_tmp, path) = temp_db_path();
        setup_vault_with_record(&path);

        // Insert a record row that doesn't appear in the manifest.
        {
            let conn = database::open_db(&path).expect("open db");
            let fake_nonce = vec![0u8; 24];
            let fake_ct = vec![0u8; 48];
            conn.execute(
                "INSERT INTO records (uuid, nonce, ciphertext, record_version, updated_at)
                 VALUES ('fake-uuid', ?1, ?2, 1, 0)",
                rusqlite::params![fake_nonce, fake_ct],
            )
            .expect("inject fake record");
        }

        let result = unlock_vault(path.clone(), b"tampertest".to_vec());
        assert!(
            matches!(
                result,
                Err(NexxError::VaultIntegrityError {
                    kind: IntegrityFailureKind::UnexpectedRecord
                })
            ),
            "Expected UnexpectedRecord, got: {:?}",
            result
        );
    }

    #[test]
    fn test_rolled_back_record_detected() {
        let (_tmp, path) = temp_db_path();
        let uuid = setup_vault_with_record(&path);

        // Capture the original ciphertext.
        let original_ct = {
            let conn = database::open_db(&path).expect("open db");
            let records = database::load_all_records(&conn).expect("load");
            records
                .iter()
                .find(|r| r.uuid == uuid)
                .expect("find")
                .ciphertext
                .clone()
        };

        // Unlock, update the record (increments version).
        unlock_vault(path.clone(), b"tampertest".to_vec()).expect("unlock");
        let rec = get_record(uuid.clone()).expect("get");
        let mut updated = rec;
        updated.password = "updated_password".to_string();
        update_record(updated).expect("update");
        lock_vault().expect("lock");

        // Roll back the ciphertext to the old version (version counter still says 2,
        // but the ciphertext hash in the manifest is for version 2's ciphertext).
        {
            let conn = database::open_db(&path).expect("open db");
            conn.execute(
                "UPDATE records SET ciphertext = ?1 WHERE uuid = ?2",
                rusqlite::params![original_ct, uuid],
            )
            .expect("rollback ciphertext");
        }

        let result = unlock_vault(path.clone(), b"tampertest".to_vec());
        assert!(
            matches!(
                result,
                Err(NexxError::VaultIntegrityError {
                    kind: IntegrityFailureKind::CiphertextHashMismatch
                })
            ),
            "Expected CiphertextHashMismatch on rollback, got: {:?}",
            result
        );
    }

    #[test]
    fn test_record_ciphertext_copied_onto_different_uuid_fails() {
        // Directly exercise the record encryption layer: ciphertext produced
        // for one UUID must refuse to decrypt under any other UUID/identity,
        // because the UUID is bound into the AEAD additional data
        // (build_record_aad = blake3(header) || uuid || version).
        use crate::vault::records::{decrypt_record, encrypt_record, RecordPlaintext};

        let dek = [0x42u8; 32];
        let header_bytes = b"NexxPass test header bytes for tamper test";
        let version = 1u32;

        let plaintext = RecordPlaintext {
            uuid: "record-uuid-a".to_string(),
            title: "Original".to_string(),
            username: "user".to_string(),
            password: "hunter123".to_string(),
            url: None,
            notes: None,
            totp_secret: None,
            tags: vec![],
            created_at: 42,
            updated_at: 42,
        };

        let (nonce, ciphertext, _) =
            encrypt_record(&dek, header_bytes, &plaintext, version).expect("encrypt");

        // Decrypt under its own UUID — must succeed (sanity).
        let decrypted = decrypt_record(
            &dek,
            header_bytes,
            "record-uuid-a",
            version,
            &nonce,
            &ciphertext,
        )
        .expect("own uuid decrypts");
        assert_eq!(decrypted.password, "hunter123");

        // "Copy" the ciphertext onto a different record uuid — must fail
        // authentication because the AAD no longer matches.
        let stolen = decrypt_record(
            &dek,
            header_bytes,
            "record-uuid-b",
            version,
            &nonce,
            &ciphertext,
        );
        assert!(
            matches!(stolen, Err(NexxError::CryptoError(_))),
            "Ciphertext copied onto a different uuid must fail to decrypt, got: {:?}",
            stolen
        );
    }

    #[test]
    fn test_unsupported_format_version_rejected() {
        let (_tmp, path) = temp_db_path();
        create_vault(path.clone(), b"vertest".to_vec()).expect("create");

        // Overwrite the format_version bytes (offset 8-9) with 0xFF 0xFF.
        {
            let conn = database::open_db(&path).expect("open db");
            let mut header_bytes = database::load_header(&conn).expect("load header");
            header_bytes[8] = 0xFF;
            header_bytes[9] = 0xFF;
            database::save_header(&conn, &header_bytes).expect("save");
        }

        let result = unlock_vault(path.clone(), b"vertest".to_vec());
        assert!(
            matches!(result, Err(NexxError::UnsupportedFormatVersion { .. })),
            "Expected UnsupportedFormatVersion, got: {:?}",
            result
        );
    }
}
