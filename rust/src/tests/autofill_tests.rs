//! Autofill tests (Task 4).
//!
//! Tests the domain matching and record filtering logic used by the
//! Android AutofillService to present matching credentials.

#[cfg(test)]
mod tests {
    use crate::api::core::*;
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    fn lock_and_set_path(path: &str) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::core::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path.to_string());
        guard
    }

    #[test]
    fn test_fill_records_for_domain_exact_match() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "user@example.com".to_string(),
            password: "secret123".to_string(),
            url: Some("https://github.com/login".to_string()),
            notes: None,
            tags: vec![],
        })
        .expect("add github");

        add_record(NewRecord {
            title: "GitLab".to_string(),
            username: "gl@example.com".to_string(),
            password: "gl-secret".to_string(),
            url: Some("https://gitlab.com/sign_in".to_string()),
            notes: None,
            tags: vec![],
        })
        .expect("add gitlab");

        let matches = fill_records_for_domain("github.com".to_string()).expect("fill");
        assert_eq!(matches.len(), 1);
        assert_eq!(matches[0].title, "GitHub");
        assert_eq!(matches[0].username, "user@example.com");
        assert_eq!(matches[0].url, Some("https://github.com/login".to_string()));

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_domain_subdomain_match() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Google".to_string(),
            username: "me@gmail.com".to_string(),
            password: "gpass".to_string(),
            url: Some("https://accounts.google.com/signin".to_string()),
            notes: None,
            tags: vec![],
        })
        .expect("add google");

        // Query with the parent domain — should match the subdomain.
        let matches = fill_records_for_domain("google.com".to_string()).expect("fill");
        assert_eq!(matches.len(), 1);
        assert_eq!(matches[0].title, "Google");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_domain_no_match() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "user@example.com".to_string(),
            password: "secret123".to_string(),
            url: Some("https://github.com/login".to_string()),
            notes: None,
            tags: vec![],
        })
        .expect("add github");

        let matches = fill_records_for_domain("gitlab.com".to_string()).expect("fill");
        assert!(matches.is_empty(), "Unrelated domain must not match");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_domain_records_without_url_excluded() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "No URL Record".to_string(),
            username: "user".to_string(),
            password: "pass".to_string(),
            url: None,
            notes: None,
            tags: vec![],
        })
        .expect("add no-url");

        let matches = fill_records_for_domain("github.com".to_string()).expect("fill");
        assert!(matches.is_empty(), "Records without URL must not match");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_record_password_returns_decrypted_password() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        let uuid = add_record(NewRecord {
            title: "Test".to_string(),
            username: "user".to_string(),
            password: "my-secret-pw".to_string(),
            url: Some("https://example.com".to_string()),
            notes: None,
            tags: vec![],
        })
        .expect("add");

        let pw = fill_record_password(uuid).expect("fill password");
        assert_eq!(String::from_utf8(pw).unwrap(), "my-secret-pw");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_record_password_fails_when_locked() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        // Don't unlock — vault is locked.

        let result = fill_record_password("nonexistent".to_string());
        assert!(
            matches!(result, Err(crate::errors::NexxError::VaultLocked)),
            "Must fail with VaultLocked when vault is locked, got: {:?}",
            result
        );
    }

    #[test]
    fn test_fill_records_for_domain_fails_when_locked() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        // Don't unlock — vault is locked.

        let result = fill_records_for_domain("github.com".to_string());
        assert!(
            matches!(result, Err(crate::errors::NexxError::VaultLocked)),
            "Must fail with VaultLocked when vault is locked, got: {:?}",
            result
        );
    }
}
