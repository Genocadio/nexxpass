//! v1 → v2 migration tests (`docs/vault-format.md` §8.7).
//!
//! A genuine v1 vault fixture is built directly against the storage and v1
//! record/header APIs, so the migration is exercised on real v1 bytes rather
//! than a synthesised v2 vault.

#[cfg(test)]
mod tests {
    use crate::api::{records::*, types::*, vault::*};
    use crate::database;
    use crate::errors::{IntegrityFailureKind, NexxError};
    use crate::vault::crypto::{derive_kek, generate_dek, wrap_dek_with_nonce};
    use crate::vault::header::{
        header_aad_for_slot, KeySlot, VaultHeader, AEAD_ID_XCHACHA20_POLY1305,
        DEFAULT_KDF_ITERATIONS, DEFAULT_KDF_MEMORY_KIB, DEFAULT_KDF_PARALLELISM, FORMAT_VERSION_V1,
        KDF_ID_ARGON2ID, SLOT_TYPE_ANDROID_KEYSTORE, SLOT_TYPE_MASTER_PASSWORD,
    };
    use crate::vault::manifest::{encrypt_manifest, Manifest, ManifestEntry};
    use crate::vault::records::{encrypt_record, RecordPlaintext, RecordType};
    use rand::rngs::OsRng;
    use rand::RngCore;
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    /// Serialize against the other suites that use the global vault session.
    fn lock_session(path: &str) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path.to_string());
        guard
    }

    fn new_plaintext(uuid: &str, title: &str, secret: &str) -> RecordPlaintext {
        RecordPlaintext {
            schema_version: crate::vault::records::RECORD_SCHEMA_VERSION,
            uuid: uuid.to_string(),
            title: title.to_string(),
            notes: Some("note".to_string()),
            url: Some("https://example.com".to_string()),
            tags: vec!["tag".to_string()],
            favorite: false,
            archived: false,
            created_at: 100,
            updated_at: 200,
            record_type: RecordType::Login,
            login: Some(crate::vault::records::LoginData {
                username: "user".to_string(),
                password: secret.to_string(),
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

    /// Build a real v1 vault by hand: v1 header, v1 records, v1 manifest.
    fn build_v1_vault(
        path: &str,
        password: &[u8],
        records: &[RecordPlaintext],
        with_fake_biometric: bool,
    ) {
        std::fs::remove_file(path).ok();
        let conn = database::open_db(path).expect("open v1 db");
        assert!(
            database::schema_version(&conn).expect("schema") < database::SCHEMA_VERSION_V2,
            "fixture must start as a v1 database"
        );

        let mut salt = [0u8; 16];
        OsRng.fill_bytes(&mut salt);
        let dek = generate_dek();

        let mut master_nonce = [0u8; 24];
        OsRng.fill_bytes(&mut master_nonce);
        let mut header = VaultHeader {
            format_version: FORMAT_VERSION_V1,
            profile: 0,
            kdf_id: KDF_ID_ARGON2ID,
            kdf_memory_kib: DEFAULT_KDF_MEMORY_KIB,
            kdf_iterations: DEFAULT_KDF_ITERATIONS,
            kdf_parallelism: DEFAULT_KDF_PARALLELISM,
            kdf_salt: salt,
            aead_id: AEAD_ID_XCHACHA20_POLY1305,
            slots: vec![KeySlot {
                slot_id: 1,
                slot_type: SLOT_TYPE_MASTER_PASSWORD,
                nonce: master_nonce,
                wrapped_dek: [0u8; 48],
            }],
        };

        let master_aad = header_aad_for_slot(&header, 0);
        let kek = derive_kek(password, &header).expect("derive kek");
        header.slots[0].wrapped_dek =
            wrap_dek_with_nonce(&kek, &dek, &master_aad, master_nonce).expect("wrap master");

        if with_fake_biometric {
            let mut bio_nonce = [0u8; 24];
            OsRng.fill_bytes(&mut bio_nonce);
            header.slots.push(KeySlot {
                slot_id: 2,
                slot_type: SLOT_TYPE_ANDROID_KEYSTORE,
                nonce: bio_nonce,
                wrapped_dek: [0u8; 48],
            });
            let bio_secret = [0x5Au8; 32];
            let bio_aad = header_aad_for_slot(&header, 1);
            header.slots[1].wrapped_dek =
                wrap_dek_with_nonce(&bio_secret, &dek, &bio_aad, bio_nonce)
                    .expect("wrap biometric");
        }

        let header_bytes = header.to_bytes();
        database::save_header(&conn, &header_bytes).expect("save header");

        let mut manifest = Manifest::new();
        for pt in records {
            let (nonce, ciphertext, hash) =
                encrypt_record(&dek, &header_bytes, pt, 1).expect("encrypt v1 record");
            manifest.entries.push(ManifestEntry {
                uuid: pt.uuid.clone(),
                record_version: 1,
                ciphertext_hash: hash.to_hex().to_string(),
            });
            database::upsert_record(
                &conn,
                &database::RawRecord {
                    uuid: pt.uuid.clone(),
                    nonce: nonce.to_vec(),
                    ciphertext,
                    record_version: 1,
                    updated_at: pt.updated_at,
                },
            )
            .expect("upsert v1 record");
        }

        let (m_nonce, m_ct) =
            encrypt_manifest(&dek, &header_bytes, &manifest).expect("encrypt manifest");
        database::save_manifest(&conn, manifest.manifest_version as i64, &m_nonce, &m_ct)
            .expect("save manifest");

        if with_fake_biometric {
            database::save_biometric_meta(
                &conn,
                &database::BiometricMetaRow {
                    key_alias: "alias".to_string(),
                    gcm_iv: vec![1u8; 12],
                    wrapped_secret: vec![2u8; 48],
                    enrolled_at: 0,
                    backing: "hardware".to_string(),
                },
            )
            .expect("save biometric meta");
        }
    }

    #[test]
    fn test_migrate_v1_to_v2_preserves_records() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_session(&path);
        build_v1_vault(
            &path,
            b"migratepw",
            &[
                new_plaintext("u1", "GitHub", "pw1"),
                new_plaintext("u2", "Email", "pw2"),
            ],
            false,
        );

        migrate_vault_to_v2(path.clone(), b"migratepw".to_vec()).expect("migrate");

        {
            let conn = database::open_db(&path).expect("open migrated db");
            assert_eq!(
                database::schema_version(&conn).expect("schema"),
                database::SCHEMA_VERSION_V2
            );
            let header = VaultHeader::from_bytes(&database::load_header(&conn).expect("header"))
                .expect("parse");
            assert_eq!(
                header.format_version,
                crate::vault::header::FORMAT_VERSION_V2
            );
            assert_eq!(header.slots.len(), 1, "biometric slot absent in fixture");
        }

        unlock_vault(path.clone(), b"migratepw".to_vec()).expect("unlock migrated vault");
        let items = list_records().expect("list");
        assert_eq!(items.len(), 2, "both records must survive migration");

        let r = get_record("u1".to_string()).expect("get u1");
        assert_eq!(r.title, "GitHub");
        assert_eq!(r.password, "pw1");
        assert_eq!(r.notes.as_deref(), Some("note"));
        lock_vault().expect("lock");
    }

    #[test]
    fn test_unlock_migrates_v1_without_a_second_client_call() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_session(&path);
        build_v1_vault(
            &path,
            b"autoupgrade",
            &[new_plaintext("u1", "One", "p")],
            false,
        );

        unlock_vault(path.clone(), b"autoupgrade".to_vec()).expect("unlock and migrate");

        let conn = database::open_db(&path).expect("open migrated db");
        assert_eq!(
            database::schema_version(&conn).expect("schema"),
            database::SCHEMA_VERSION_V2
        );
        assert_eq!(list_records().expect("list").len(), 1);
        lock_vault().expect("lock");
    }

    #[test]
    fn test_migrate_is_idempotent() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_session(&path);
        build_v1_vault(&path, b"idem", &[new_plaintext("u1", "One", "p")], false);

        migrate_vault_to_v2(path.clone(), b"idem".to_vec()).expect("first");
        migrate_vault_to_v2(path.clone(), b"idem".to_vec()).expect("second is a no-op");

        unlock_vault(path.clone(), b"idem".to_vec()).expect("unlock");
        assert_eq!(list_records().expect("list").len(), 1);
        lock_vault().expect("lock");
    }

    #[test]
    fn test_migrate_drops_biometric_slot_and_blob() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_session(&path);
        build_v1_vault(&path, b"biopw", &[new_plaintext("u1", "One", "p")], true);

        // Sanity: the fixture really has slot 2 and a biometric blob.
        {
            let conn = database::open_db(&path).expect("open");
            let header = VaultHeader::from_bytes(&database::load_header(&conn).expect("header"))
                .expect("parse");
            assert_eq!(header.slots.len(), 2);
            assert!(database::load_biometric_meta(&conn)
                .expect("meta")
                .is_some());
        }

        migrate_vault_to_v2(path.clone(), b"biopw".to_vec()).expect("migrate");

        let conn = database::open_db(&path).expect("open migrated");
        let header =
            VaultHeader::from_bytes(&database::load_header(&conn).expect("header")).expect("parse");
        assert_eq!(header.slots.len(), 1, "biometric slot must be dropped");
        assert_eq!(header.slots[0].slot_type, SLOT_TYPE_MASTER_PASSWORD);
        assert!(
            database::load_biometric_meta(&conn)
                .expect("meta")
                .is_none(),
            "stale biometric blob must be cleared"
        );
    }

    #[test]
    fn test_migrate_wrong_password_rejected_and_vault_untouched() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_session(&path);
        build_v1_vault(&path, b"rightpw", &[new_plaintext("u1", "One", "p")], false);

        let result = migrate_vault_to_v2(path.clone(), b"wrongpw".to_vec());
        assert!(
            matches!(result, Err(NexxError::InvalidMasterPassword)),
            "Expected InvalidMasterPassword, got: {:?}",
            result
        );

        // Still a v1 vault and the original password still unlocks it.
        let conn = database::open_db(&path).expect("open");
        assert!(database::schema_version(&conn).expect("schema") < database::SCHEMA_VERSION_V2);
        assert!(
            !std::path::Path::new(&format!("{}.v1.bak", path)).exists(),
            "no backup should be written when the password check fails"
        );
        drop(conn);

        unlock_vault(path.clone(), b"rightpw".to_vec()).expect("v1 vault still unlocks");
        lock_vault().expect("lock");
    }

    #[test]
    fn test_migrate_detects_tampered_v1_record() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_session(&path);
        build_v1_vault(&path, b"tamper", &[new_plaintext("u1", "One", "p")], false);

        {
            let conn = database::open_db(&path).expect("open");
            let mut recs = database::load_all_records(&conn).expect("load");
            recs[0].ciphertext[0] ^= 0xFF;
            database::upsert_record(&conn, &recs[0]).expect("tamper");
        }

        let result = migrate_vault_to_v2(path.clone(), b"tamper".to_vec());
        assert!(
            matches!(
                result,
                Err(NexxError::VaultIntegrityError {
                    kind: IntegrityFailureKind::CiphertextHashMismatch
                })
            ),
            "Tampered v1 record must block migration, got: {:?}",
            result
        );
    }

    #[test]
    fn test_migrate_removes_backup_on_success_and_supports_crud() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_session(&path);
        build_v1_vault(&path, b"crud", &[new_plaintext("u1", "One", "p")], false);

        migrate_vault_to_v2(path.clone(), b"crud".to_vec()).expect("migrate");
        assert!(
            !std::path::Path::new(&format!("{}.v1.bak", path)).exists(),
            "backup must be removed after a successful migration"
        );

        unlock_vault(path.clone(), b"crud".to_vec()).expect("unlock");
        let new_uuid = add_record(NewRecord {
            title: "Added".to_string(),
            username: "user".to_string(),
            password: "newpw".to_string(),
            url: None,
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add after migration");
        assert_eq!(get_record(new_uuid.clone()).expect("get").password, "newpw");

        let mut rec = get_record(new_uuid.clone()).expect("get");
        rec.password = "changed".to_string();
        update_record(rec).expect("update");
        assert_eq!(
            get_record(new_uuid.clone()).expect("get").password,
            "changed"
        );

        delete_record(new_uuid).expect("delete");
        assert!(matches!(
            get_record("u1".to_string()),
            Ok(ref r) if r.password == "p"
        ));
        lock_vault().expect("lock");

        unlock_vault(path.clone(), b"crud".to_vec()).expect("re-unlock");
        assert_eq!(list_records().expect("list").len(), 1);
        lock_vault().expect("lock");
    }
}
