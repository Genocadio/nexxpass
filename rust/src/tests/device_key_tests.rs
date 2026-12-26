//! Device Secret Key tests: the master-password slot with a device key mixed
//! in (`crate::vault::device_key`, `crate::api::device_key`).
//!
//! The device key and the vault path are process globals, so every test
//! takes the serialization lock, registers its own path and starts with no
//! device key held.

#[cfg(test)]
mod tests {
    use crate::api::{
        biometric::*, device_key::*, export::verify_master_password, records::*, types::*, vault::*,
    };
    use crate::database;
    use crate::errors::NexxError;
    use crate::vault::header::{
        VaultHeader, SLOT_TYPE_MASTER_PASSWORD, SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY,
    };
    use tempfile::NamedTempFile;

    const PW: &[u8] = b"weak-pass";

    fn setup() -> (NamedTempFile, String, std::sync::MutexGuard<'static, ()>) {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        set_db_path(path.clone());
        forget_device_key();
        lock_vault().ok();
        (f, path, guard)
    }

    fn master_slot_type(path: &str) -> u8 {
        let conn = database::open_db(path).expect("open");
        let header =
            VaultHeader::from_bytes(&database::load_header(&conn).expect("hdr")).expect("parse");
        header
            .slots
            .iter()
            .find(|s| s.slot_type != crate::vault::header::SLOT_TYPE_ANDROID_KEYSTORE)
            .expect("master slot")
            .slot_type
    }

    fn set_master_slot_type(path: &str, slot_type: u8) {
        let conn = database::open_db(path).expect("open");
        let mut header =
            VaultHeader::from_bytes(&database::load_header(&conn).expect("hdr")).expect("parse");
        header.slots[0].slot_type = slot_type;
        database::save_header(&conn, &header.to_bytes()).expect("save");
    }

    /// A vault holding one record, with the device key switched on; locked,
    /// with the key forgotten. Returns the key and the record's uuid.
    fn vault_with_device_key(path: &str) -> (Vec<u8>, String) {
        create_vault(path.to_string(), PW.to_vec()).expect("create");
        unlock_vault(path.to_string(), PW.to_vec()).expect("unlock");
        let uuid = add_record(NewRecord {
            title: "Probe".into(),
            username: "u".into(),
            password: "hunter2".into(),
            ..Default::default()
        })
        .expect("add");
        let key = generate_device_key();
        enable_device_key(PW.to_vec(), key.clone()).expect("enable");
        lock_vault().expect("lock");
        forget_device_key();
        (key, uuid)
    }

    #[test]
    fn enabling_needs_an_unlocked_vault_and_the_right_password() {
        let (_tmp, path, _g) = setup();
        create_vault(path.clone(), PW.to_vec()).expect("create");
        let key = generate_device_key();
        assert!(matches!(
            enable_device_key(PW.to_vec(), key.clone()),
            Err(NexxError::VaultLocked)
        ));
        unlock_vault(path.clone(), PW.to_vec()).expect("unlock");
        assert!(matches!(
            enable_device_key(b"wrong".to_vec(), key),
            Err(NexxError::InvalidMasterPassword)
        ));
        assert_eq!(master_slot_type(&path), SLOT_TYPE_MASTER_PASSWORD);
        assert!(!device_key_required().expect("required"));
    }

    #[test]
    fn unlock_needs_password_and_key() {
        let (_tmp, path, _g) = setup();
        let (key, uuid) = vault_with_device_key(&path);
        assert_eq!(
            master_slot_type(&path),
            SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY
        );
        assert!(device_key_required().expect("required"));

        // No key: refused before the KDF, and not counted as a failure.
        assert!(matches!(
            unlock_vault(path.clone(), PW.to_vec()),
            Err(NexxError::DeviceKeyMissing)
        ));
        assert_eq!(unlock_throttle_state().expect("state").failed_attempts, 0);

        // Wrong key: indistinguishable from a wrong password.
        provide_device_key(vec![7u8; 32]).expect("provide");
        assert!(matches!(
            unlock_vault(path.clone(), PW.to_vec()),
            Err(NexxError::InvalidMasterPassword)
        ));

        // Right key, wrong password: still refused.
        provide_device_key(key.clone()).expect("provide");
        assert!(matches!(
            unlock_vault(path.clone(), b"wrong".to_vec()),
            Err(NexxError::InvalidMasterPassword)
        ));

        unlock_vault(path.clone(), PW.to_vec()).expect("unlock with key");
        assert_eq!(get_record(uuid).expect("get").password, "hunter2");
        verify_master_password(PW.to_vec()).expect("re-verify with key");
        forget_device_key();
        assert!(matches!(
            verify_master_password(PW.to_vec()),
            Err(NexxError::DeviceKeyMissing)
        ));
    }

    #[test]
    fn a_copied_vault_cannot_be_opened_by_downgrading_the_slot_type() {
        let (_tmp, path, _g) = setup();
        let (_key, _) = vault_with_device_key(&path);
        set_master_slot_type(&path, SLOT_TYPE_MASTER_PASSWORD);
        assert!(matches!(
            unlock_vault(path.clone(), PW.to_vec()),
            Err(NexxError::InvalidMasterPassword)
        ));
    }

    #[test]
    fn enabling_twice_is_refused() {
        let (_tmp, path, _g) = setup();
        let (key, _) = vault_with_device_key(&path);
        provide_device_key(key).expect("provide");
        unlock_vault(path.clone(), PW.to_vec()).expect("unlock");
        assert!(enable_device_key(PW.to_vec(), generate_device_key()).is_err());
        assert_eq!(
            master_slot_type(&path),
            SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY
        );
    }

    #[test]
    fn changing_the_password_keeps_the_device_key() {
        let (_tmp, path, _g) = setup();
        let (key, uuid) = vault_with_device_key(&path);
        provide_device_key(key.clone()).expect("provide");
        change_master_password(path.clone(), PW.to_vec(), b"new-pass".to_vec()).expect("change");
        assert_eq!(
            master_slot_type(&path),
            SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY
        );

        assert!(matches!(
            unlock_vault(path.clone(), PW.to_vec()),
            Err(NexxError::InvalidMasterPassword)
        ));
        unlock_vault(path.clone(), b"new-pass".to_vec()).expect("new password + key");
        assert_eq!(get_record(uuid).expect("get").password, "hunter2");
        lock_vault().expect("lock");

        forget_device_key();
        assert!(matches!(
            unlock_vault(path.clone(), b"new-pass".to_vec()),
            Err(NexxError::DeviceKeyMissing)
        ));
    }

    #[test]
    fn disabling_restores_a_plain_master_password() {
        let (_tmp, path, _g) = setup();
        let (key, uuid) = vault_with_device_key(&path);
        provide_device_key(key).expect("provide");
        unlock_vault(path.clone(), PW.to_vec()).expect("unlock");
        assert!(matches!(
            disable_device_key(b"wrong".to_vec()),
            Err(NexxError::InvalidMasterPassword)
        ));
        disable_device_key(PW.to_vec()).expect("disable");
        assert_eq!(master_slot_type(&path), SLOT_TYPE_MASTER_PASSWORD);
        assert!(!device_key_required().expect("required"));
        lock_vault().expect("lock");

        unlock_vault(path.clone(), PW.to_vec()).expect("unlock without key");
        assert_eq!(get_record(uuid).expect("get").password, "hunter2");
    }

    #[test]
    fn biometric_unlock_does_not_need_the_device_key() {
        let (_tmp, path, _g) = setup();
        let (key, uuid) = vault_with_device_key(&path);
        provide_device_key(key).expect("provide");
        let secret = enroll_biometric_slot(PW.to_vec()).expect("enroll");
        forget_device_key();
        unlock_with_biometric_secret(secret).expect("biometric unlock");
        assert_eq!(get_record(uuid).expect("get").password, "hunter2");
        assert_eq!(
            master_slot_type(&path),
            SLOT_TYPE_MASTER_PASSWORD_DEVICE_KEY
        );
    }

    #[test]
    fn only_32_byte_keys_are_accepted() {
        let (_tmp, _path, _g) = setup();
        assert!(provide_device_key(vec![1u8; 31]).is_err());
        assert!(provide_device_key(vec![1u8; 33]).is_err());
        assert!(provide_device_key(vec![1u8; 32]).is_ok());
        forget_device_key();
    }
}
