//! Tests for vault export (JSON and encrypted .nxp) and import roundtrip.

#[cfg(test)]
mod tests {
    use crate::api::{export::*, folders::*, import::*, records::*, types::*, vault::*};
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    fn lock_and_set_path(path: String) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path);
        guard
    }

    #[test]
    fn test_verify_master_password() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        let master_pw = b"CorrectMasterPassword123".to_vec();

        create_vault(path.clone(), master_pw.clone()).expect("create");
        unlock_vault(path, master_pw.clone()).expect("unlock");

        // Verification of correct password succeeds.
        assert!(verify_master_password(master_pw).is_ok());

        // Verification of wrong password fails.
        let wrong_pw = b"WrongPassword999".to_vec();
        assert!(matches!(
            verify_master_password(wrong_pw),
            Err(crate::errors::NexxError::InvalidMasterPassword)
        ));
    }

    #[test]
    fn test_export_vault_json_and_import_roundtrip() {
        let (_tmp1, path1) = temp_db_path();
        let _guard = lock_and_set_path(path1.clone());
        let master_pw = b"VaultPasswordA123".to_vec();

        create_vault(path1.clone(), master_pw.clone()).expect("create");
        unlock_vault(path1, master_pw).expect("unlock");

        let folder_id = add_folder("Work".to_string(), None).expect("add_folder");

        let new_rec = NewRecord {
            title: "GitHub".to_string(),
            username: "octocat".to_string(),
            password: "hunter2password".to_string(),
            url: Some("https://github.com".to_string()),
            tags: vec!["dev".to_string()],
            record_type: RecordType::Login,
            folder_uuid: Some(folder_id),
            ..Default::default()
        };
        add_record(new_rec).expect("add_record");

        // Export as plain JSON.
        let json_export = export_vault_json().expect("export_vault_json");
        assert!(json_export.contains("\"format\": \"nexxpass\""));
        assert!(json_export.contains("GitHub"));
        assert!(json_export.contains("octocat"));
        assert!(json_export.contains("Work"));

        // Now create a second vault and import this JSON into it.
        let (_tmp2, path2) = temp_db_path();
        set_db_path(path2.clone());
        let master_pw2 = b"VaultPasswordB456".to_vec();
        create_vault(path2.clone(), master_pw2.clone()).expect("create 2");
        unlock_vault(path2, master_pw2).expect("unlock 2");

        let scan = scan_import(json_export.as_bytes().to_vec(), ImportFormat::AutoDetect)
            .expect("scan_import");
        assert!(scan.format.contains("NexxPassJson"));
        assert_eq!(scan.total_found, 1);
        assert_eq!(scan.candidates.len(), 1);
        assert_eq!(scan.candidates[0].title, "GitHub");

        let result = apply_import(
            json_export.as_bytes().to_vec(),
            ImportFormat::NexxPassJson,
            vec![],
            None,
            true,
        )
        .expect("apply_import");

        assert_eq!(result.imported_count, 1);
        let imported_records = list_records().expect("list_records");
        assert_eq!(imported_records.len(), 1);
        assert_eq!(imported_records[0].title, "GitHub");

        let folders = list_folders().expect("list_folders");
        assert!(folders.iter().any(|f| f.name == "Work"));
    }

    #[test]
    fn test_export_vault_encrypted_nxp_and_decrypt() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        let master_pw = b"PrimaryVaultPassword789".to_vec();

        create_vault(path.clone(), master_pw.clone()).expect("create");
        unlock_vault(path, master_pw).expect("unlock");

        let rec = NewRecord {
            title: "ProtonMail".to_string(),
            username: "user@pm.me".to_string(),
            password: "supersecuremailpass".to_string(),
            url: Some("https://mail.proton.me".to_string()),
            record_type: RecordType::Login,
            ..Default::default()
        };
        add_record(rec).expect("add_record");

        let backup_pw = "MyExportBackupPassPhrase42!".to_string();
        let nxp_bytes = export_vault_encrypted(backup_pw.clone()).expect("export_vault_encrypted");

        // Verify .nxp structure
        assert!(nxp_bytes.len() >= 50 + 24 + 16);
        assert_eq!(&nxp_bytes[0..4], b"NEXP");
        let version = u16::from_be_bytes([nxp_bytes[4], nxp_bytes[5]]);
        assert_eq!(version, 1);

        // Wrong password fails to decrypt
        let wrong_pw = "WrongBackupPass111".to_string();
        assert!(matches!(
            decrypt_nxp_export(nxp_bytes.clone(), wrong_pw),
            Err(crate::errors::NexxError::InvalidMasterPassword)
        ));

        // Corrupted file fails to decrypt
        let mut corrupted = nxp_bytes.clone();
        let last_idx = corrupted.len() - 1;
        corrupted[last_idx] ^= 0xFF;
        assert!(matches!(
            decrypt_nxp_export(corrupted, backup_pw.clone()),
            Err(crate::errors::NexxError::InvalidMasterPassword)
        ));

        // Correct password decrypts and recovers original data
        let decrypted_json = decrypt_nxp_export(nxp_bytes, backup_pw).expect("decrypt_nxp_export");
        assert!(decrypted_json.contains("\"format\": \"nexxpass\""));
        assert!(decrypted_json.contains("ProtonMail"));
        assert!(decrypted_json.contains("user@pm.me"));
    }
}
