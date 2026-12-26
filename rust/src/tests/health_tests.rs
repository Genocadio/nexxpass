//! Password-health (analytics) tests.
//!
//! The report is what the analytics screen renders, so these pin down the
//! counts — and, above all, that **no password ever crosses the bridge**.

#[cfg(test)]
mod tests {
    use crate::api::{passwords::*, records::*, types::*, vault::*};
    use crate::errors::NexxError;
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    fn lock_and_set_path(path: &str) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path.to_string());
        guard
    }

    fn add_login(title: &str, password: &str, totp: Option<&str>) {
        add_record(NewRecord {
            title: title.to_string(),
            username: format!("{title}@example.com"),
            password: password.to_string(),
            url: Some(format!("https://{}.example.com", title.to_lowercase())),
            notes: None,
            totp_secret: totp.map(str::to_string),
            tags: vec![],
            ..Default::default()
        })
        .expect("add login");
    }

    #[test]
    fn test_password_health_counts_weak_reused_and_no_2fa() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // Weak, and shared with the entry below.
        add_login("Alpha", "short", None);
        add_login("Beta", "short", None);
        // Strong and protected by an authenticator.
        add_login(
            "Gamma",
            "correct-horse-battery-staple-9!",
            Some("JBSWY3DPEHPK3PXP"),
        );
        // A login with no password at all: counted, never scored.
        add_login("Delta", "", None);
        // Not a login: a card's number and an authenticator's key are not
        // passwords, so neither may appear in the audit.
        add_record(NewRecord {
            title: "Card".to_string(),
            record_type: RecordType::Card,
            card: Some(crate::api::types::CardData {
                number: "4111111111111111".to_string(),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add card");

        let health = password_health().expect("health");

        assert_eq!(health.total, 3, "three logins carry a password");
        assert_eq!(health.empty, 1, "Delta has no password");
        assert_eq!(
            health.score_counts.iter().sum::<i32>(),
            health.total,
            "the histogram must account for every scored entry"
        );
        assert_eq!(health.weak.len(), 2, "'short' is weak, twice");
        assert!(
            health.weak.iter().all(|i| i.score <= 1),
            "only score 0..=1 counts as weak"
        );
        assert_eq!(health.reused.len(), 1, "one password is shared");
        assert_eq!(health.reused[0].items.len(), 2);
        assert_eq!(health.reused_count, 2);
        assert_eq!(
            health.no_two_factor, 3,
            "Alpha, Beta and Delta lack a key; the card is not a login"
        );

        // Everything the screen needs to render a row — and nothing else.
        for item in health
            .weak
            .iter()
            .chain(health.reused.iter().flat_map(|g| g.items.iter()))
        {
            assert!(!item.uuid.is_empty());
            assert!(!item.title.is_empty());
            assert!(!item.crack_time.is_empty(), "a verdict is always shown");
        }

        lock_vault().expect("lock");
    }

    #[test]
    fn test_password_health_on_an_empty_vault() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        let health = password_health().expect("health");
        assert_eq!(health.total, 0);
        assert_eq!(health.empty, 0);
        assert_eq!(health.weak, Vec::<PasswordHealthItem>::new());
        assert!(health.reused.is_empty());
        assert_eq!(health.reused_count, 0);
        assert_eq!(health.no_two_factor, 0);
        assert_eq!(health.score_counts.len(), 5);

        lock_vault().expect("lock");
    }

    #[test]
    fn test_password_health_requires_an_unlocked_vault() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        lock_vault().expect("lock");

        assert!(matches!(password_health(), Err(NexxError::VaultLocked)));
    }
}
