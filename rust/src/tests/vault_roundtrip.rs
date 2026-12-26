//! Vault create/unlock roundtrip tests and record CRUD tests.

#[cfg(test)]
mod tests {
    use crate::api::{records::*, types::*, vault::*};
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        // Remove the file so create_vault can create it fresh.
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    /// Serialize access to the global vault session (the singleton behind
    /// `unlock_vault` → `add_record`/`get_record`/`update_record`). The
    /// biometric tests already serialise on the same lock; tests here must
    /// do the same, otherwise a parallel biometric test can clobber our
    /// session's db_path mid-roundtrip (showing up as a spurious
    /// `VaultNotFound`). The returned guard must outlive the test body.
    fn lock_and_set_path(path: String) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path);
        guard
    }

    #[test]
    fn test_vault_create_and_unlock() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        let pw = b"CorrectHorseBatteryStaple".to_vec();

        assert!(!vault_exists(path.clone()));
        create_vault(path.clone(), pw.clone()).expect("create_vault");
        assert!(vault_exists(path.clone()));

        assert!(!is_unlocked());
        unlock_vault(path.clone(), pw).expect("unlock_vault");
        assert!(is_unlocked());

        lock_vault().expect("lock_vault");
        assert!(!is_unlocked());
    }

    #[test]
    fn test_unlock_wrong_password_fails() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"correctpassword".to_vec()).expect("create");
        let result = unlock_vault(path.clone(), b"wrongpassword".to_vec());
        assert!(
            matches!(result, Err(crate::errors::NexxError::InvalidMasterPassword)),
            "Wrong password must return InvalidMasterPassword, got: {:?}",
            result
        );
    }

    #[test]
    fn test_record_add_get_update_delete() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw1234567890".to_vec()).expect("create");
        unlock_vault(path.clone(), b"pw1234567890".to_vec()).expect("unlock");

        // Add
        let uuid = add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "user@example.com".to_string(),
            password: "s3cret!".to_string(),
            url: Some("https://github.com".to_string()),
            notes: None,
            tags: vec!["dev".to_string()],
            ..Default::default()
        })
        .expect("add_record");

        // List
        let list = list_records().expect("list_records");
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].uuid, uuid);
        assert_eq!(list[0].title, "GitHub");

        // Get
        let rec = get_record(uuid.clone()).expect("get_record");
        assert_eq!(rec.password, "s3cret!");
        assert_eq!(rec.url, Some("https://github.com".to_string()));

        // Update
        let mut updated = rec.clone();
        updated.password = "n3wS3cret!".to_string();
        update_record(updated).expect("update_record");

        let updated_rec = get_record(uuid.clone()).expect("get after update");
        assert_eq!(updated_rec.password, "n3wS3cret!");

        // Delete
        delete_record(uuid.clone()).expect("delete_record");
        let list_after = list_records().expect("list after delete");
        assert_eq!(list_after.len(), 0);

        lock_vault().expect("lock");
    }

    /// The list projection's `has_totp` flag drives the 2FA filter and the
    /// row badge, so it must track the stored key for every record type and
    /// clear again when the key is removed.
    #[test]
    fn test_list_reports_has_totp() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw1234567890".to_vec()).expect("create");
        unlock_vault(path.clone(), b"pw1234567890".to_vec()).expect("unlock");

        // A login with 2FA linked, and one without.
        let with_2fa = add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "ada@example.com".to_string(),
            password: "pw".to_string(),
            totp_secret: Some("JBSWY3DPEHPK3PXP".to_string()),
            ..Default::default()
        })
        .expect("add with 2fa");
        let without = add_record(NewRecord {
            title: "Plain".to_string(),
            username: "bob@example.com".to_string(),
            password: "pw".to_string(),
            ..Default::default()
        })
        .expect("add without");

        let flag = |uuid: &str| {
            let list = list_records().expect("list");
            list.iter()
                .find(|r| r.uuid == uuid)
                .expect("record in list")
                .has_totp
        };
        assert!(flag(&with_2fa), "a login with a linked key reports 2FA");
        assert!(!flag(&without), "a login without a key reports none");

        // Removing the key clears the flag on the next listing.
        let mut rec = get_record(with_2fa.clone()).expect("get");
        rec.totp_secret = None;
        update_record(rec).expect("update");
        assert!(!flag(&with_2fa), "clearing the key clears the flag");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_records_persist_across_restart() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"persistpw".to_vec()).expect("create");
        unlock_vault(path.clone(), b"persistpw".to_vec()).expect("unlock");

        let uuid = add_record(NewRecord {
            title: "Persisted".to_string(),
            username: "persisted@example.com".to_string(),
            password: "persisted_password".to_string(),
            url: None,
            notes: Some("test note".to_string()),
            tags: vec![],
            ..Default::default()
        })
        .expect("add");

        lock_vault().expect("lock");

        // Re-unlock (simulates app restart)
        unlock_vault(path.clone(), b"persistpw".to_vec()).expect("re-unlock");
        let rec = get_record(uuid).expect("get after restart");
        assert_eq!(rec.title, "Persisted");
        assert_eq!(rec.notes, Some("test note".to_string()));

        lock_vault().expect("lock");
    }

    #[test]
    fn test_vault_already_exists_error() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw".to_vec()).expect("first create");
        let result = create_vault(path.clone(), b"pw".to_vec());
        assert!(matches!(
            result,
            Err(crate::errors::NexxError::VaultAlreadyExists)
        ));
    }

    #[test]
    fn test_change_master_password_roundtrip() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        let old_pw = b"oldpassword123".to_vec();
        let new_pw = b"newpassword456".to_vec();

        create_vault(path.clone(), old_pw.clone()).expect("create");
        unlock_vault(path.clone(), old_pw.clone()).expect("unlock");

        let uuid = add_record(NewRecord {
            title: "RotateMe".to_string(),
            username: "user@example.com".to_string(),
            password: "super-secret-value".to_string(),
            url: None,
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add");

        lock_vault().expect("lock");

        // Change the master password.
        change_master_password(path.clone(), old_pw.clone(), new_pw.clone())
            .expect("change master password");

        // The old password must no longer unlock the vault.
        let old_result = unlock_vault(path.clone(), old_pw.clone());
        assert!(
            matches!(
                old_result,
                Err(crate::errors::NexxError::InvalidMasterPassword)
            ),
            "Old password must be rejected after rotation, got: {:?}",
            old_result
        );

        // The new password unlocks, and existing records still decrypt.
        unlock_vault(path.clone(), new_pw.clone()).expect("new password unlocks");
        assert!(is_unlocked());
        let rec = get_record(uuid).expect("get after rotation");
        assert_eq!(rec.title, "RotateMe");
        assert_eq!(rec.password, "super-secret-value");

        lock_vault().expect("lock");
    }
}
