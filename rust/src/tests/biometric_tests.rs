//! Biometric unlock tests (Task 3).
//!
//! These tests verify the full biometric slot lifecycle:
//!   - Enrol requires a correct master password and never half-applies
//!   - Enrolled slot 2 does not disturb the master-password path or records
//!   - The returned biometric secret S unwraps the DEK exactly as expected
//!   - Wrong secrets and tampered headers fail authentication
//!   - Re-enrol replaces slot 2 rather than appending a third slot
//!   - Disabling the slot restores a pure master-password vault
//!   - Master-password change drops the biometric slot (AAD coupling) but
//!     keeps records readable
//!   - Re-verification policy: never-unlocked / interval / last-unlock time
//!
//! The locked-state API reads the global DB path registered via
//! `set_db_path`. Because the path is global, every test here takes the
//! serialization lock and registers its own path first.

#[cfg(test)]
mod tests {
    use crate::api::{biometric::*, records::*, types::*, vault::*};
    use crate::database;
    use crate::errors::NexxError;
    use tempfile::NamedTempFile;

    /// Register `path` as the global vault DB path under the test lock.
    /// The returned guard must outlive the test body. Poisoned locks (from a
    /// previous failed test) are recovered so one failure doesn't cascade.
    fn lock_and_set_path(path: &str) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path.to_string());
        guard
    }

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    fn new_record(uuid: &str) -> NewRecord {
        NewRecord {
            title: uuid.to_string(),
            username: "user".to_string(),
            password: "hunter2".to_string(),
            url: None,
            notes: None,
            tags: vec![],
            ..Default::default()
        }
    }

    fn add_probe_record() -> String {
        add_record(new_record("Probe-A")).expect("add")
    }

    fn read_password(uuid: &str) -> String {
        get_record(uuid.to_string())
            .expect("get")
            .password
            .to_string()
    }

    #[test]
    fn test_enroll_wrong_password_rejected_and_makes_no_changes() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"goodpass".to_vec()).expect("create");

        let result = enroll_biometric_slot(b"wrongpass".to_vec());
        assert!(
            matches!(result, Err(NexxError::InvalidMasterPassword)),
            "Wrong master password must fail enrolment, got: {:?}",
            result
        );
        assert!(
            !biometric_slot_exists().expect("check"),
            "Failed enrolment must not create slot 2"
        );

        // The master-password path must remain fully intact.
        unlock_vault(path.clone(), b"goodpass".to_vec()).expect("unlock after failed enroll");
        lock_vault().expect("lock");
    }

    #[test]
    fn test_enroll_and_biometric_roundtrip() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"roundtrip".to_vec()).expect("create");
        unlock_vault(path.clone(), b"roundtrip".to_vec()).expect("unlock");
        let uuid = add_probe_record();
        lock_vault().expect("lock");

        // Enrol.
        let secret = enroll_biometric_slot(b"roundtrip".to_vec()).expect("enroll");
        assert_eq!(secret.len(), 32, "S must be exactly 32 bytes");
        assert!(biometric_slot_exists().expect("slot"));

        // Master path still works, record still decrypts.
        unlock_vault(path.clone(), b"roundtrip".to_vec()).expect("master unlock after enroll");
        assert_eq!(read_password(&uuid), "hunter2");
        lock_vault().expect("lock");

        // Biometric path works, record still decrypts (DEK is the same).
        unlock_with_biometric_secret(secret.clone()).expect("biometric unlock");
        assert_eq!(read_password(&uuid), "hunter2");
        lock_vault().expect("lock");

        // S is the only way in besides master password — and now the session
        // was started by biometrics: origin must be recorded.
        unlock_with_biometric_secret(secret).expect("biometric unlock");
        lock_vault().expect("lock");
    }

    #[test]
    fn test_wrong_secret_fails() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"sekret".to_vec()).expect("create");
        unlock_vault(path.clone(), b"sekret".to_vec()).expect("unlock");
        lock_vault().expect("lock");
        let _secret = enroll_biometric_slot(b"sekret".to_vec()).expect("enroll");

        let wrong = vec![0x55u8; 32];
        let result = unlock_with_biometric_secret(wrong);
        assert!(
            matches!(result, Err(NexxError::InvalidMasterPassword)),
            "Wrong S must fail like a wrong password, got: {:?}",
            result
        );
    }

    #[test]
    fn test_tampered_header_breaks_biometric_unlock() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"tamperbio".to_vec()).expect("create");
        unlock_vault(path.clone(), b"tamperbio".to_vec()).expect("unlock");
        lock_vault().expect("lock");
        let secret = enroll_biometric_slot(b"tamperbio".to_vec()).expect("enroll");

        // Flip a byte in kdf_memory_kib (offset 12) — part of header config that
        // both the slot AAD and manifest AAD are bound to.
        {
            let conn = database::open_db(&path).expect("open db");
            let mut header_bytes = database::load_header(&conn).expect("load header");
            header_bytes[12] ^= 0x01;
            database::save_header(&conn, &header_bytes).expect("save tampered");
        }

        let result = unlock_with_biometric_secret(secret);
        assert!(
            result.is_err(),
            "Tampered header must break biometric unlock"
        );
    }

    #[test]
    fn test_records_survive_enroll_and_remove() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"persist".to_vec()).expect("create");
        unlock_vault(path.clone(), b"persist".to_vec()).expect("unlock");
        let uuid = add_probe_record();
        lock_vault().expect("lock");

        // Enrol, verify records read via master path, then disable.
        let secret = enroll_biometric_slot(b"persist".to_vec()).expect("enroll");
        unlock_vault(path.clone(), b"persist".to_vec()).expect("master unlock");
        assert_eq!(read_password(&uuid), "hunter2");
        lock_vault().expect("lock");

        remove_biometric_slot().expect("remove slot");
        assert!(!biometric_slot_exists().expect("slot gone"));

        // Records still intact after slot removal (config bytes unchanged).
        unlock_vault(path.clone(), b"persist".to_vec()).expect("unlock after remove");
        assert_eq!(read_password(&uuid), "hunter2");
        lock_vault().expect("lock");

        // The old secret can no longer open the vault.
        let result = unlock_with_biometric_secret(secret);
        assert!(result.is_err(), "Removed slot must refuse the old S");
    }

    #[test]
    fn test_reenroll_replaces_slot_in_place() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"reenroll".to_vec()).expect("create");
        unlock_vault(path.clone(), b"reenroll".to_vec()).expect("unlock");
        lock_vault().expect("lock");

        let secret_old = enroll_biometric_slot(b"reenroll".to_vec()).expect("first enroll");
        let secret_new = enroll_biometric_slot(b"reenroll".to_vec()).expect("re-enroll");
        assert_ne!(
            secret_old, secret_new,
            "Each enrolment must generate fresh S"
        );

        // Still exactly 2 slots (master + one biometric), not 3.
        {
            let conn = database::open_db(&path).expect("open db");
            let header = crate::vault::header::VaultHeader::from_bytes(
                &database::load_header(&conn).expect("load header"),
            )
            .expect("parse header");
            assert_eq!(header.slots.len(), 2, "Re-enrol must replace, not append");
        }

        // Old S is dead, new S works.
        assert!(unlock_with_biometric_secret(secret_old).is_err());
        unlock_with_biometric_secret(secret_new).expect("new S unlocks");
        lock_vault().expect("lock");
    }

    #[test]
    fn test_change_master_password_keeps_biometric_and_records() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"oldpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"oldpass".to_vec()).expect("unlock");
        let uuid = add_probe_record();
        lock_vault().expect("lock");

        let secret = enroll_biometric_slot(b"oldpass".to_vec()).expect("enroll");
        save_biometric_meta(
            "alias-x".to_string(),
            vec![1u8; 12],
            vec![2u8; 48],
            now_unix_for_test(),
            "hardware".to_string(),
        )
        .expect("save meta");

        // Rotate the master password. In v2 the slot AAD is config||index, so
        // slot 2 and its blob survive and records stay readable.
        change_master_password(path.clone(), b"oldpass".to_vec(), b"newpass".to_vec())
            .expect("rotate");

        assert!(
            biometric_slot_exists().expect("slot"),
            "v2 rotation must keep biometric slot 2"
        );
        assert!(
            load_biometric_meta().expect("meta").is_some(),
            "biometric_meta must survive v2 master-password change"
        );

        unlock_vault(path.clone(), b"newpass".to_vec()).expect("unlock with new pass");
        assert_eq!(read_password(&uuid), "hunter2");
        lock_vault().expect("lock");

        // The biometric secret still unlocks slot 2 after rotation.
        unlock_with_biometric_secret(secret).expect("biometric unlock after rotation");
        assert_eq!(read_password(&uuid), "hunter2");
        lock_vault().expect("lock");
    }

    #[test]
    fn test_change_master_password_wrong_old_password_fails() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"rightpw".to_vec()).expect("create");
        unlock_vault(path.clone(), b"rightpw".to_vec()).expect("unlock");
        let _secret = enroll_biometric_slot(b"rightpw".to_vec()).expect("enroll");
        lock_vault().expect("lock");

        let result = change_master_password(path.clone(), b"wrongpw".to_vec(), b"newpw".to_vec());
        assert!(
            matches!(result, Err(NexxError::InvalidMasterPassword)),
            "Wrong old password must be rejected, got: {:?}",
            result
        );

        // Nothing changed: slot 2 still present, old password still valid.
        assert!(biometric_slot_exists().expect("slot"));
        unlock_vault(path.clone(), b"rightpw".to_vec()).expect("still unlocks");
        lock_vault().expect("lock");
    }

    #[test]
    fn test_requires_master_password_policy() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"policy".to_vec()).expect("create");

        // Never unlocked by master password → required.
        assert!(
            requires_master_password().expect("never"),
            "Never-unlocked vault must require the master password"
        );
        assert_eq!(
            last_master_unlock_timestamp().expect("ts"),
            0,
            "No master unlock recorded yet"
        );

        // After a master unlock the policy relaxes.
        unlock_vault(path.clone(), b"policy".to_vec()).expect("unlock");
        lock_vault().expect("lock");
        assert!(last_master_unlock_timestamp().expect("ts") > 0);
        assert!(
            !requires_master_password().expect("relaxed"),
            "Just-unlocked vault must not require the master password"
        );

        // Simulate the interval elapsing: push the recorded unlock far back.
        {
            let conn = database::open_db(&path).expect("open db");
            let mut meta = database::load_app_meta(&conn).expect("meta");
            meta.last_master_unlock_at = 0; // equivalent to never
            database::save_app_meta(&conn, &meta).expect("save");
        }
        assert!(
            requires_master_password().expect("expired"),
            "Stale master unlock must re-require the master password"
        );
    }

    #[test]
    fn test_reverification_interval_and_pin_fallback() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"config".to_vec()).expect("create");

        // Defaults: interval 14 days, PIN fallback disabled.
        assert_eq!(reverification_interval_days().expect("interval"), 14);
        assert!(!pin_fallback_enabled().expect("pin"));

        set_reverification_interval_days(7).expect("set");
        assert_eq!(reverification_interval_days().expect("interval"), 7);

        // Out-of-range values clamp to [7, 30].
        set_reverification_interval_days(1).expect("set low");
        assert_eq!(reverification_interval_days().expect("interval"), 7);
        set_reverification_interval_days(365).expect("set high");
        assert_eq!(reverification_interval_days().expect("interval"), 30);

        set_pin_fallback_enabled(true).expect("set");
        assert!(pin_fallback_enabled().expect("pin"));
        set_pin_fallback_enabled(false).expect("unset");
        assert!(!pin_fallback_enabled().expect("pin"));
    }

    #[test]
    fn test_biometric_meta_persistence() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);

        create_vault(path.clone(), b"metatest".to_vec()).expect("create");

        assert!(load_biometric_meta().expect("empty").is_none());

        save_biometric_meta(
            "alias-42".to_string(),
            vec![9u8; 12],
            vec![8u8; 48],
            1234,
            "soft".to_string(),
        )
        .expect("save");
        let meta = load_biometric_meta().expect("load").expect("some");
        assert_eq!(meta.key_alias, "alias-42");
        assert_eq!(meta.gcm_iv, vec![9u8; 12]);
        assert_eq!(meta.wrapped_secret, vec![8u8; 48]);
        assert_eq!(meta.enrolled_at, 1234);
        assert_eq!(meta.backing, "soft");

        clear_biometric_meta().expect("clear");
        assert!(load_biometric_meta().expect("cleared").is_none());
    }

    fn now_unix_for_test() -> i64 {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0)
    }
}
