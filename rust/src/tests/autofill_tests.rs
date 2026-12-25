//! Autofill tests (Task 4).
//!
//! Tests the domain matching and record filtering logic used by the
//! Android AutofillService to present matching credentials.

#[cfg(test)]
mod tests {
    use crate::api::{autofill::*, fido2::*, records::*, types::*, vault::*};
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
            ..Default::default()
        })
        .expect("add github");

        add_record(NewRecord {
            title: "GitLab".to_string(),
            username: "gl@example.com".to_string(),
            password: "gl-secret".to_string(),
            url: Some("https://gitlab.com/sign_in".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add gitlab");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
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
            ..Default::default()
        })
        .expect("add google");

        // Asymmetric: a credential saved on a subdomain is NOT offered on the
        // parent domain.
        let matches =
            fill_records_for_domain("google.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
        assert!(
            matches.is_empty(),
            "a subdomain credential must not cover the parent"
        );

        // A credential saved on the parent domain DOES cover its subdomains.
        add_record(NewRecord {
            title: "Google Root".to_string(),
            username: "me@gmail.com".to_string(),
            password: "gpass2".to_string(),
            url: Some("https://google.com".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add google root");
        let matches = fill_records_for_domain(
            "accounts.google.com".to_string(),
            String::new(),
            "login".to_string(),
        )
        .expect("fill subdomain");
        assert_eq!(matches.len(), 2);
        assert_eq!(matches[0].title, "Google");
        assert_eq!(matches[1].title, "Google Root");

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
            ..Default::default()
        })
        .expect("add github");

        let matches =
            fill_records_for_domain("gitlab.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
        assert!(matches.is_empty(), "Unrelated domain must not match");

        lock_vault().expect("lock");
    }

    /// Every record type that holds a secret to *read* rather than a credential
    /// to *fill* must stay out of the picker.
    ///
    /// The typed non-login kinds are neither cards nor identities, so they reach
    /// the same branch as a login: a title or URL naming the requested site is
    /// enough for one to score, and the user is then shown a row that cannot
    /// fill, because `fill_record_password` answers `RecordNotFound` for every
    /// type other than `Login`.
    #[test]
    fn test_fill_records_for_domain_skips_non_fillable_record_types() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // The control: a real login for the site, which must still be offered.
        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "user@example.com".to_string(),
            password: "secret123".to_string(),
            url: Some("https://github.com/login".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add login");

        // One of every non-fillable typed kind, each aimed at the same site the
        // way a real stored record would be — a matching URL, or, for the Wi-Fi
        // entry, a matching title alone, which is the weaker path the matcher
        // falls back to when a record declares no identity at all.
        let note_uuid = add_record(NewRecord {
            title: "GitHub recovery codes".to_string(),
            url: Some("https://github.com/settings".to_string()),
            record_type: RecordType::SecureNote,
            secure_note: Some(SecureNoteData {
                body: "backup codes".to_string(),
                format: "plaintext".to_string(),
            }),
            ..Default::default()
        })
        .expect("add secure note");

        add_record(NewRecord {
            title: "GitHub deploy key".to_string(),
            url: Some("https://github.com/keys".to_string()),
            record_type: RecordType::SshKey,
            ssh_key: Some(SshKeyData {
                private_key: "-----BEGIN OPENSSH PRIVATE KEY-----".to_string(),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add ssh key");

        add_record(NewRecord {
            title: "GitHub".to_string(),
            url: None,
            record_type: RecordType::Wifi,
            wifi: Some(WifiData {
                ssid: "GitHub Guest".to_string(),
                security: "wpa2".to_string(),
                password: Some("hunter2".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add wifi");

        add_record(NewRecord {
            title: "GitHub analytics".to_string(),
            url: Some("https://github.com/".to_string()),
            record_type: RecordType::Database,
            database: Some(DatabaseData {
                engine: "postgres".to_string(),
                password: Some("db-secret".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add database");

        add_record(NewRecord {
            title: "GitHub bot".to_string(),
            url: Some("https://github.com/".to_string()),
            record_type: RecordType::ApiCredential,
            api_credential: Some(ApiCredentialData {
                auth_type: "bearer".to_string(),
                token: Some("ghp_secret".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add api credential");

        // Both form kinds that would otherwise treat these as logins.
        for form_kind in ["login", "any"] {
            let matches = fill_records_for_domain(
                "github.com".to_string(),
                String::new(),
                form_kind.to_string(),
            )
            .expect("fill");

            let titles: Vec<&str> = matches.iter().map(|m| m.title.as_str()).collect();
            assert_eq!(
                matches.len(),
                1,
                "form_kind={form_kind}: only the login may be offered, got {titles:?}"
            );
            assert_eq!(matches[0].title, "GitHub");
            assert_eq!(matches[0].username, "user@example.com");
        }

        // Why they must stay out: selecting one could never fill.
        assert!(
            fill_record_password(note_uuid).is_err(),
            "a secure note has no password to hand back"
        );

        lock_vault().expect("lock");
    }

    /// Regression (found on-device): a credential captured from a browser for
    /// one site was suggested on a *different* site in that browser, because
    /// the fill request still carried the browser package (browser detection
    /// had been silently failing without a `<queries>` manifest entry) and the
    /// "Captured from <package>" note matched. An identity note must never
    /// override a record's own URL when the queried site disagrees with it.
    #[test]
    fn test_capture_note_does_not_override_disagreeing_url_domain() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "practicetestautomation.com".to_string(),
            username: "student".to_string(),
            password: "pta-secret".to_string(),
            url: Some("https://practicetestautomation.com".to_string()),
            notes: Some("Captured from com.android.chrome".to_string()),
            tags: vec![],
            ..Default::default()
        })
        .expect("add pta");

        // Same browser package, different site: no match.
        let matches = fill_records_for_domain(
            "saucedemo.com".to_string(),
            "com.android.chrome".to_string(),
            "login".to_string(),
        )
        .expect("fill other domain");
        assert!(
            matches.is_empty(),
            "a capture note must not leak a record to a disagreeing site"
        );

        // Its own site still matches via the domain branch.
        let matches = fill_records_for_domain(
            "practicetestautomation.com".to_string(),
            String::new(),
            "login".to_string(),
        )
        .expect("fill own domain");
        assert_eq!(matches.len(), 1);

        // The native path (no queried domain) still honours the capture note.
        let matches = fill_records_for_domain(
            String::new(),
            "com.android.chrome".to_string(),
            "login".to_string(),
        )
        .expect("fill by package");
        assert_eq!(matches.len(), 1);

        lock_vault().expect("lock");
    }

    /// Regression (found on-device): `com.example.logintestb` offered the
    /// credentials of `com.example.logintesta`, because both package names
    /// share the vendor segment "example" and the URL-less record's
    /// package-shaped title matched it word-for-word. Two different apps must
    /// never see each other's credentials.
    #[test]
    fn test_sibling_apps_do_not_share_credentials() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "com.example.logintesta".to_string(),
            username: "alice".to_string(),
            password: "secret-a".to_string(),
            url: None,
            notes: Some("Captured from com.example.logintesta".to_string()),
            tags: vec![],
            ..Default::default()
        })
        .expect("add app-a record");

        // The sibling app (same vendor segment, different app) sees nothing.
        let matches = fill_records_for_domain(
            String::new(),
            "com.example.logintestb".to_string(),
            "login".to_string(),
        )
        .expect("fill for sibling");
        assert!(
            matches.is_empty(),
            "one app's credential must never be offered to a sibling app"
        );

        // The owning app still matches its own record.
        let matches = fill_records_for_domain(
            String::new(),
            "com.example.logintesta".to_string(),
            "login".to_string(),
        )
        .expect("fill for owner");
        assert_eq!(matches.len(), 1);

        // The package-shaped title must not read as a web domain either: the
        // vendor segment "example" may not match a visit to example.com.
        let matches = fill_records_for_domain(
            "example.com".to_string(),
            String::new(),
            "login".to_string(),
        )
        .expect("fill for example.com");
        assert!(
            matches.is_empty(),
            "a native app credential must not be offered on a web domain"
        );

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
            ..Default::default()
        })
        .expect("add no-url");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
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
            ..Default::default()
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
    fn test_fill_records_for_package_exact_title_match() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Spotify".to_string(),
            username: "user@example.com".to_string(),
            password: "secret123".to_string(),
            url: None,
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add spotify");

        // Package "com.spotify.music" → label "spotify" → matches title "Spotify".
        let matches = fill_records_for_domain(
            String::new(),
            "com.spotify.music".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1);
        assert_eq!(matches[0].title, "Spotify");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_package_captured_from_notes() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "user@example.com".to_string(),
            password: "secret123".to_string(),
            url: None,
            notes: Some("Captured from com.github.android".to_string()),
            tags: vec!["autofill".to_string()],
            ..Default::default()
        })
        .expect("add github");

        // Package match via the "Captured from" notes pattern.
        let matches = fill_records_for_domain(
            String::new(),
            "com.github.android".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1);
        assert_eq!(matches[0].title, "GitHub");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_package_no_false_positive() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "My Notes".to_string(),
            username: "user".to_string(),
            password: "pass".to_string(),
            url: None,
            notes: Some("Some random notes".to_string()),
            tags: vec![],
            ..Default::default()
        })
        .expect("add notes");

        // Unrelated package must not match.
        let matches = fill_records_for_domain(
            String::new(),
            "com.spotify.music".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert!(matches.is_empty(), "Unrelated package must not match");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_domain_and_package_combined() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "gh@example.com".to_string(),
            password: "pw-gh".to_string(),
            url: Some("https://github.com/login".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add github");

        add_record(NewRecord {
            title: "Spotify".to_string(),
            username: "sp@example.com".to_string(),
            password: "pw-sp".to_string(),
            url: None,
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add spotify");

        // A domain-bearing request identifies as a website, so the package
        // carried alongside it is ignored: the URL-less Spotify record (an
        // app identity) must not appear, only the GitHub site match.
        let matches = fill_records_for_domain(
            "github.com".to_string(),
            "com.spotify.music".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1);
        assert_eq!(matches[0].title, "GitHub");

        // The same package with no domain is a native-app request and still
        // matches its own record.
        let matches = fill_records_for_domain(
            String::new(),
            "com.spotify.music".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1);
        assert_eq!(matches[0].title, "Spotify");

        lock_vault().expect("lock");
    }

    /// Web identity is the domain alone: a package captured alongside a
    /// domain query may never pull a package-only record onto a website
    /// (browsers and WebView hosts change; sites stay), and a native
    /// capture stays invisible to domain queries except through its own
    /// URL/title evidence.
    #[test]
    fn test_domain_query_never_uses_package_identity() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Some App".to_string(),
            username: "user".to_string(),
            password: "pw".to_string(),
            url: None,
            notes: Some("Captured from com.someapp.client".to_string()),
            tags: vec![],
            ..Default::default()
        })
        .expect("add app record");

        // Even with the capturing package in hand, a website query must not
        // match the app capture by package note.
        let matches = fill_records_for_domain(
            "someapp.com".to_string(),
            "com.someapp.client".to_string(),
            "login".to_string(),
        )
        .expect("fill web");
        assert!(
            matches.is_empty(),
            "an app capture must not be offered by package on a website"
        );

        // Without a domain the same package matches its own capture.
        let matches = fill_records_for_domain(
            String::new(),
            "com.someapp.client".to_string(),
            "login".to_string(),
        )
        .expect("fill app");
        assert_eq!(matches.len(), 1);

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_package_url_domain_disagreement_rejected() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // A record that merely shares the app label but names a different
        // service domain must not be offered to that app.
        add_record(NewRecord {
            title: "Slack".to_string(),
            username: "user@example.com".to_string(),
            password: "pw".to_string(),
            url: Some("https://example.com/login".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add record");

        // Package label is "slack" (com.slack.android), so step 4 is reached.
        let matches = fill_records_for_domain(
            String::new(),
            "com.slack.android".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert!(
            matches.is_empty(),
            "label must not match when the record's URL names a different domain"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_package_url_domain_agreement_accepted() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Team Chat".to_string(),
            username: "user@example.com".to_string(),
            password: "pw".to_string(),
            url: Some("https://acme.slack.com/".to_string()),
            // The record also names the app it was captured from, which is
            // what a real native capture now stores.
            uris: vec![uri("androidapp://com.slack.android", "domain", "")],
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add record");

        let matches = fill_records_for_domain(
            String::new(),
            "com.slack.android".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1, "agreeing URL domain must match");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_url_derived_record_still_uses_the_package_fallback() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // A record with a url but no declared URIs: the synthesised URI from
        // `url` must not count as a declared identity and veto the label
        // fallback, or every pre-`uris` record would stop filling in its app.
        add_record(NewRecord {
            title: "Team Chat".to_string(),
            username: "user@example.com".to_string(),
            password: "pw".to_string(),
            url: Some("https://acme.slack.com/".to_string()),
            ..Default::default()
        })
        .expect("add record");

        let matches = fill_records_for_domain(
            String::new(),
            "com.slack.android".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(
            matches.len(),
            1,
            "a record whose url label agrees must still match the app"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_package_without_url_matches_by_title() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // Native-app-only credential: no URL, so the title is the only signal.
        add_record(NewRecord {
            title: "Spotify".to_string(),
            username: "user@example.com".to_string(),
            password: "pw".to_string(),
            url: None,
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add record");

        let matches = fill_records_for_domain(
            String::new(),
            "com.spotify.music".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1, "URL-less record must match by title");

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_package_generic_label_rejected() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // "com.android.chrome" yields the generic label "android", which must
        // not match an unrelated URL-less record that merely mentions it.
        add_record(NewRecord {
            title: "Android Auto Tips".to_string(),
            username: "user".to_string(),
            password: "pw".to_string(),
            url: None,
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add record");

        let matches = fill_records_for_domain(
            String::new(),
            "com.android.chrome".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert!(
            matches.is_empty(),
            "generic package labels must not match by title"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_package_title_match_is_whole_word() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // Title contains "spotify" only as part of a longer word, so the
        // whole-word fallback must reject it.
        add_record(NewRecord {
            title: "Spotifymusic Fan".to_string(),
            username: "user".to_string(),
            password: "pw".to_string(),
            url: None,
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add record");

        let matches = fill_records_for_domain(
            String::new(),
            "com.spotify.music".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert!(
            matches.is_empty(),
            "title fallback must not match a partial word"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_records_for_domain_fails_when_locked() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        // Don't unlock — vault is locked.

        let result =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string());
        assert!(
            matches!(result, Err(crate::errors::NexxError::VaultLocked)),
            "Must fail with VaultLocked when vault is locked, got: {:?}",
            result
        );
    }

    /// Public-suffix isolation: two sites under a shared public suffix
    /// (`*.github.io`) are different registrable domains and must never see
    /// each other's credentials, however much they share the label "github".
    #[test]
    fn test_fill_records_for_domain_public_suffix_isolation() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "My Pages".to_string(),
            username: "user".to_string(),
            password: "pw".to_string(),
            url: Some("https://foo.github.io/app".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add record");

        // Another tenant of the same public suffix: no match.
        let matches = fill_records_for_domain(
            "bar.github.io".to_string(),
            String::new(),
            "login".to_string(),
        )
        .expect("fill");
        assert!(
            matches.is_empty(),
            "a shared public suffix must not link unrelated sites"
        );

        // Its own host and subdomains still match.
        let matches = fill_records_for_domain(
            "foo.github.io".to_string(),
            String::new(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1);
        let matches = fill_records_for_domain(
            "login.foo.github.io".to_string(),
            String::new(),
            "login".to_string(),
        )
        .expect("fill subdomain");
        assert_eq!(matches.len(), 1);

        lock_vault().expect("lock");
    }

    /// The same brand on different TLDs (`brand.co.uk` vs `brand.de`) is not
    /// the same service: base domains must not be compared by label alone.
    #[test]
    fn test_fill_records_for_domain_cc_tld_isolation() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Brand UK".to_string(),
            username: "user".to_string(),
            password: "pw".to_string(),
            url: Some("https://brand.co.uk".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add record");

        let matches =
            fill_records_for_domain("brand.de".to_string(), String::new(), "login".to_string())
                .expect("fill");
        assert!(
            matches.is_empty(),
            "different ccTLDs are different services"
        );

        let matches = fill_records_for_domain(
            "brand.co.uk".to_string(),
            String::new(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1);

        lock_vault().expect("lock");
    }

    /// The returned list is ranked best-match-first: exact host before
    /// subdomain before legacy title-only matches.
    #[test]
    fn test_fill_records_ranked_best_first() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "legacy".to_string(),
            password: "pw".to_string(),
            url: None,
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add legacy");

        add_record(NewRecord {
            title: "Sub".to_string(),
            username: "sub".to_string(),
            password: "pw".to_string(),
            url: Some("https://auth.github.com".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add sub");

        add_record(NewRecord {
            title: "Exact".to_string(),
            username: "exact".to_string(),
            password: "pw".to_string(),
            url: Some("https://github.com/login".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add exact");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
        // The subdomain credential (`auth.github.com`) is not offered on the
        // parent domain under asymmetric matching. Exact + title fallback remain.
        assert_eq!(matches.len(), 2, "exact and title-only records match");
        assert_eq!(matches[0].title, "Exact");
        assert!(
            matches[0].match_score > matches[1].match_score,
            "scores must be strictly descending: {:?}",
            matches.iter().map(|m| m.match_score).collect::<Vec<_>>()
        );
        assert_eq!(matches[1].title, "GitHub");
        assert_eq!(matches[1].username, "legacy");

        lock_vault().expect("lock");
    }

    /// Free-text notes must not override a disagreeing URL: a record for
    /// example.com whose notes merely mention github.com must not be offered
    /// on github.com.
    #[test]
    fn test_notes_do_not_override_disagreeing_url() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Example".to_string(),
            username: "user".to_string(),
            password: "pw".to_string(),
            url: Some("https://example.com".to_string()),
            notes: Some("migrated from github.com".to_string()),
            tags: vec![],
            ..Default::default()
        })
        .expect("add record");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
        assert!(
            matches.is_empty(),
            "notes must not leak a record to a disagreeing site"
        );

        let matches = fill_records_for_domain(
            "example.com".to_string(),
            String::new(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1);

        lock_vault().expect("lock");
    }

    /// URLs are normalised before matching: scheme, userinfo, port and path
    /// are all stripped.
    #[test]
    fn test_fill_records_for_domain_normalises_url_parts() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "GitHub Self Hosted".to_string(),
            username: "user".to_string(),
            password: "pw".to_string(),
            url: Some("https://user:pass@github.com:8443/login".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add record");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
        assert_eq!(matches.len(), 1, "userinfo and port must be stripped");

        lock_vault().expect("lock");
    }
    // ── Multi-URI + per-URI match modes ──────────────────────────────────

    fn uri(uri: &str, mode: &str, pattern: &str) -> RecordUri {
        RecordUri {
            uri: uri.to_string(),
            match_mode: mode.to_string(),
            pattern: pattern.to_string(),
        }
    }

    #[test]
    fn test_multi_uri_record_matches_any_declared_host() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Bank".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            uris: vec![
                uri("https://bank.example.com", "domain", ""),
                uri("https://m.bank.example.com", "domain", ""),
            ],
            ..Default::default()
        })
        .expect("add");

        for host in ["bank.example.com", "m.bank.example.com"] {
            let matches =
                fill_records_for_domain(host.to_string(), String::new(), "login".to_string())
                    .expect("fill");
            assert_eq!(
                matches.len(),
                1,
                "{} should match the multi-URI record",
                host
            );
        }
        // A different registrable domain must not match. (`other.example.com`
        // would *correctly* match under `domain` mode — same eTLD+1 — so the
        // negative case has to leave the registrable domain.)
        assert!(
            fill_records_for_domain(
                "bank.other.test".to_string(),
                String::new(),
                "login".to_string()
            )
            .expect("fill")
            .is_empty(),
            "an undeclared host must not match"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_uri_match_mode_exact_is_narrower_than_domain() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Exact".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            uris: vec![uri("https://shop.example.com", "exact", "")],
            ..Default::default()
        })
        .expect("add");

        assert_eq!(
            fill_records_for_domain(
                "shop.example.com".to_string(),
                String::new(),
                "login".to_string()
            )
            .expect("fill")
            .len(),
            1
        );
        // Same registrable domain, different host: `domain` mode would match
        // this, `exact` must not.
        assert!(
            fill_records_for_domain(
                "cdn.example.com".to_string(),
                String::new(),
                "login".to_string()
            )
            .expect("fill")
            .is_empty(),
            "`exact` must not fall back to the registrable domain"
        );
        // A child host of a declared host: `domain` mode would match this too.
        assert!(
            fill_records_for_domain(
                "a.shop.example.com".to_string(),
                String::new(),
                "login".to_string()
            )
            .expect("fill")
            .is_empty(),
            "`exact` must not widen to subdomains"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_uri_match_mode_never_is_a_hard_deny() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // The `url` field and the title both point at GitHub; the `never` URI
        // must still win.
        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            url: Some("https://github.com".to_string()),
            uris: vec![uri("https://github.com", "never", "")],
            ..Default::default()
        })
        .expect("add");

        assert!(
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill")
                .is_empty(),
            "a `never` URI must not be overridden by the url field or the title"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_uri_match_mode_regex() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Wildcard".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            uris: vec![uri("", "regex", r"[a-z]+\.corp\.example\.com")],
            ..Default::default()
        })
        .expect("add");

        assert_eq!(
            fill_records_for_domain(
                "hr.corp.example.com".to_string(),
                String::new(),
                "login".to_string()
            )
            .expect("fill")
            .len(),
            1
        );
        assert!(fill_records_for_domain(
            "hr.evil.com".to_string(),
            String::new(),
            "login".to_string()
        )
        .expect("fill")
        .is_empty());

        lock_vault().expect("lock");
    }

    #[test]
    fn test_uri_match_mode_regex_invalid_pattern_never_matches() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Broken".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            uris: vec![uri("", "regex", "([unclosed")],
            ..Default::default()
        })
        .expect("add");

        assert!(
            fill_records_for_domain(
                "anything.example.com".to_string(),
                String::new(),
                "login".to_string()
            )
            .expect("fill")
            .is_empty(),
            "an unparseable pattern must not widen what is offered"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_android_app_uri_matches_only_native_requests() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Spotify".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            uris: vec![uri("androidapp://com.spotify.music", "domain", "")],
            ..Default::default()
        })
        .expect("add");

        assert_eq!(
            fill_records_for_domain(
                String::new(),
                "com.spotify.music".to_string(),
                "login".to_string()
            )
            .expect("fill")
            .len(),
            1
        );
        assert!(fill_records_for_domain(
            String::new(),
            "com.other.app".to_string(),
            "login".to_string()
        )
        .expect("fill")
        .is_empty());
        assert!(
            fill_records_for_domain(
                "spotify.com".to_string(),
                String::new(),
                "login".to_string()
            )
            .expect("fill")
            .is_empty(),
            "an app identity must never be offered on a website"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_declared_uri_vetoes_a_native_title_fallback() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // The title and the note both name the *other* app, so the only thing
        // keeping this record out of the Spotify request is its own URI. The
        // native path used to skip the veto because the request had no domain,
        // which let the title fallback offer it anyway.
        add_record(NewRecord {
            title: "Spotify".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            notes: Some("works in com.spotify.music too".to_string()),
            uris: vec![uri("androidapp://com.other.app", "domain", "")],
            ..Default::default()
        })
        .expect("add");

        assert_eq!(
            fill_records_for_domain(
                String::new(),
                "com.other.app".to_string(),
                "login".to_string()
            )
            .expect("fill")
            .len(),
            1,
            "the declared URI must still match its own app"
        );
        assert!(
            fill_records_for_domain(
                String::new(),
                "com.spotify.music".to_string(),
                "login".to_string()
            )
            .expect("fill")
            .is_empty(),
            "a title or note naming the package must not override a declared URI"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_uri_less_record_still_uses_the_title_fallback() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // A record with no URIs has declared no identity, so the title fallback
        // is all it has — and it must keep working.
        add_record(NewRecord {
            title: "Spotify".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            ..Default::default()
        })
        .expect("add");

        assert_eq!(
            fill_records_for_domain(
                String::new(),
                "com.spotify.music".to_string(),
                "login".to_string()
            )
            .expect("fill")
            .len(),
            1
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_legacy_captured_from_note_still_matches_and_surfaces_as_uri() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        // Exactly the shape older builds wrote.
        add_record(NewRecord {
            title: "App".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            notes: Some("Captured from com.legacy.app".to_string()),
            ..Default::default()
        })
        .expect("add");

        let matches = fill_records_for_domain(
            String::new(),
            "com.legacy.app".to_string(),
            "login".to_string(),
        )
        .expect("fill");
        assert_eq!(matches.len(), 1, "legacy capture note must keep matching");

        let uuid = matches[0].uuid.clone();
        lock_vault().expect("lock");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("re-unlock");
        let record = get_record(uuid).expect("get");
        assert!(
            record
                .uris
                .iter()
                .any(|u| u.uri == "androidapp://com.legacy.app"),
            "legacy note must be visible as an androidapp:// URI, got {:?}",
            record.uris
        );
        lock_vault().expect("lock");
    }

    #[test]
    fn test_multi_uri_survives_roundtrip() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        let uuid = add_record(NewRecord {
            title: "Multi".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            uris: vec![
                uri("https://a.example.com", "domain", ""),
                uri("https://b.example.com", "exact", ""),
            ],
            ..Default::default()
        })
        .expect("add");

        let record = get_record(uuid).expect("get");
        assert_eq!(record.uris.len(), 2);
        assert_eq!(record.uris[0].match_mode, "domain");
        assert_eq!(record.uris[1].match_mode, "exact");

        lock_vault().expect("lock");
    }

    // ── Card records ────────────────────────────────────────────────────

    fn card_record(title: &str) -> NewRecord {
        NewRecord {
            title: title.to_string(),
            record_type: RecordType::Card,
            card: Some(CardData {
                cardholder_name: "ADA LOVELACE".to_string(),
                number: "4111111111111111".to_string(),
                exp_month: Some(3),
                exp_year: Some(2029),
                code: "123".to_string(),
                brand: Some("Visa".to_string()),
                ..Default::default()
            }),
            ..Default::default()
        }
    }

    #[test]
    fn test_card_offered_only_on_a_card_form() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(card_record("Visa")).expect("add card");
        add_record(NewRecord {
            title: "Site".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            url: Some("https://shop.example.com".to_string()),
            ..Default::default()
        })
        .expect("add login");

        // A login form must not see the card.
        let on_login = fill_records_for_domain(
            "shop.example.com".to_string(),
            String::new(),
            "login".to_string(),
        )
        .expect("fill");
        assert!(on_login.iter().all(|m| m.record_type == "login"));
        assert_eq!(on_login.len(), 1, "only the login should be offered");

        // A card form must not see the login.
        let on_card = fill_records_for_domain(
            "shop.example.com".to_string(),
            String::new(),
            "card".to_string(),
        )
        .expect("fill");
        assert!(
            on_card.iter().all(|m| m.record_type == "card"),
            "a card form must not offer logins"
        );
        assert_eq!(
            on_card.len(),
            1,
            "the unscoped card should still be offered"
        );
        assert_eq!(on_card[0].title, "Visa");
        assert_eq!(on_card[0].card_brand.as_deref(), Some("Visa"));

        // A brand-new merchant: a card with no URI is still offered, because
        // reusing a card at an unsaved store is the point of storing one.
        let new_merchant = fill_records_for_domain(
            "brand-new.test".to_string(),
            String::new(),
            "card".to_string(),
        )
        .expect("fill");
        assert_eq!(
            new_merchant.len(),
            1,
            "an unscoped card must reach any merchant"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_card_with_declared_uri_is_scoped_like_a_login() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "Corporate card".to_string(),
            record_type: RecordType::Card,
            card: Some(CardData {
                cardholder_name: "CORP".to_string(),
                number: "4111111111111111".to_string(),
                exp_month: Some(1),
                exp_year: Some(2030),
                code: "999".to_string(),
                brand: None,
                ..Default::default()
            }),
            uris: vec![uri("https://corp.example.com", "domain", "")],
            ..Default::default()
        })
        .expect("add");

        assert_eq!(
            fill_records_for_domain(
                "corp.example.com".to_string(),
                String::new(),
                "card".to_string()
            )
            .expect("fill")
            .len(),
            1
        );
        assert!(
            fill_records_for_domain("evil.test".to_string(), String::new(), "card".to_string())
                .expect("fill")
                .is_empty(),
            "a card that declares a URI must not leak to unrelated merchants"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_record_card_returns_expiry_parts() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        let uuid = add_record(card_record("Visa")).expect("add");

        let secrets = fill_record_card(uuid.clone()).expect("card secrets");
        assert_eq!(
            String::from_utf8(secrets.number).unwrap(),
            "4111111111111111"
        );
        assert_eq!(String::from_utf8(secrets.code).unwrap(), "123");
        assert_eq!(
            String::from_utf8(secrets.cardholder_name).unwrap(),
            "ADA LOVELACE"
        );
        assert_eq!(secrets.expiry_month, "03", "month must be zero-padded");
        assert_eq!(secrets.expiry_year, "29", "year must be two digits");

        // A login record has no card data and must not answer.
        let login_uuid = add_record(NewRecord {
            title: "Site".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            ..Default::default()
        })
        .expect("add login");
        assert!(
            fill_record_card(login_uuid).is_err(),
            "a login record must not return card secrets"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_card_expiry_rejects_out_of_range_month() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        let mut record = card_record("Bad month");
        record.card.as_mut().unwrap().exp_month = Some(13);
        let uuid = add_record(record).expect("add");

        let secrets = fill_record_card(uuid).expect("card secrets");
        assert_eq!(
            secrets.expiry_month, "",
            "month 13 must not be rendered as a date"
        );

        lock_vault().expect("lock");
    }

    // ── Identity records ─────────────────────────────────────────────────

    fn identity_record(title: &str) -> NewRecord {
        NewRecord {
            title: title.to_string(),
            record_type: RecordType::Identity,
            identity: Some(IdentityData {
                email: "ada@example.com".to_string(),
                full_name: "Ada Lovelace".to_string(),
                given_name: "Ada".to_string(),
                family_name: "Lovelace".to_string(),
                street_address: "12 Analytical Way".to_string(),
                locality: "London".to_string(),
                region: "Greater London".to_string(),
                country: "GB".to_string(),
                postal_code: "EC1A 1BB".to_string(),
                phone: "+442079460000".to_string(),
                ..Default::default()
            }),
            ..Default::default()
        }
    }

    #[test]
    fn test_identity_offered_only_on_an_identity_form() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(identity_record("Home address")).expect("add identity");
        add_record(card_record("Visa")).expect("add card");
        add_record(NewRecord {
            title: "Site".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            ..Default::default()
        })
        .expect("add login");

        let on_identity = fill_records_for_domain(
            "shop.example.com".to_string(),
            String::new(),
            "identity".to_string(),
        )
        .expect("fill");
        assert!(
            on_identity.iter().all(|m| m.record_type == "identity"),
            "an identity form must not offer cards or logins"
        );
        assert_eq!(on_identity.len(), 1);

        // Neither a card form nor a login form may surface the identity.
        for kind in ["card", "login"] {
            let matches = fill_records_for_domain(
                "shop.example.com".to_string(),
                String::new(),
                kind.to_string(),
            )
            .expect("fill");
            assert!(
                matches.iter().all(|m| m.record_type != "identity"),
                "a {kind} form must not offer identities"
            );
        }

        // A brand-new merchant: an unscoped identity is still offered, because
        // the same address is reused at every checkout.
        assert_eq!(
            fill_records_for_domain(
                "brand-new.test".to_string(),
                String::new(),
                "identity".to_string()
            )
            .expect("fill")
            .len(),
            1,
            "an unscoped identity must reach any merchant"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_identity_with_declared_uri_is_scoped_like_a_login() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            uris: vec![uri("https://corp.example.com", "domain", "")],
            ..identity_record("Work address")
        })
        .expect("add");

        assert_eq!(
            fill_records_for_domain(
                "corp.example.com".to_string(),
                String::new(),
                "identity".to_string()
            )
            .expect("fill")
            .len(),
            1
        );
        assert!(
            fill_records_for_domain(
                "evil.test".to_string(),
                String::new(),
                "identity".to_string()
            )
            .expect("fill")
            .is_empty(),
            "an identity that declares a URI must not leak to unrelated sites"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_fill_record_identity_returns_only_set_fields() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        let uuid = add_record(identity_record("Home address")).expect("add");
        let secrets = fill_record_identity(uuid.clone()).expect("identity secrets");

        let get = |k: &str| {
            secrets
                .get(k)
                .map(|v| String::from_utf8_lossy(v).to_string())
                .unwrap_or_default()
        };
        assert_eq!(get("email"), "ada@example.com");
        assert_eq!(get("locality"), "London");
        assert_eq!(get("postal_code"), "EC1A 1BB");
        assert_eq!(get("ssn"), "", "an unset field must be absent, not blank");
        assert!(
            !secrets.contains_key("ssn"),
            "unset identity fields must not be sent at all"
        );

        // A name typed as one field still fills a first/last pair.
        assert_eq!(get("full_name"), "Ada Lovelace");

        // The multi-line address is synthesised from the parts.
        assert_eq!(
            get("full_address"),
            "12 Analytical Way, London, Greater London, EC1A 1BB, GB",
            "an unset line 2 must not leave a dangling comma"
        );

        // A record with no whole name composes one from its parts.
        let parts_uuid = add_record(NewRecord {
            title: "Parts".to_string(),
            record_type: RecordType::Identity,
            identity: Some(IdentityData {
                given_name: "Grace".to_string(),
                family_name: "Hopper".to_string(),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add");
        let parts = fill_record_identity(parts_uuid).expect("secrets");
        assert_eq!(
            String::from_utf8_lossy(&parts["full_name"]),
            "Grace Hopper",
            "a split name must compose into the whole-name field"
        );

        // A login record has no identity data and must not answer.
        let login_uuid = add_record(NewRecord {
            title: "Site".to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            ..Default::default()
        })
        .expect("add login");
        assert!(
            fill_record_identity(login_uuid).is_err(),
            "a login record must not return identity secrets"
        );

        lock_vault().expect("lock");
    }

    #[test]
    fn test_identity_round_trips_through_crud() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        let uuid = add_record(identity_record("Home address")).expect("add");

        let listed = list_records().expect("list");
        let item = listed.iter().find(|i| i.uuid == uuid).expect("in list");
        assert_eq!(item.record_type, "identity");

        let mut record = get_record(uuid.clone()).expect("get");
        record.identity.as_mut().unwrap().company = "Navy".to_string();
        record.identity.as_mut().unwrap().prefix = "Mx".to_string();
        update_record(record).expect("update");

        let reread = get_record(uuid).expect("get");
        let identity = reread.identity.expect("identity survived the round trip");
        assert_eq!(identity.company, "Navy");
        assert_eq!(identity.prefix, "Mx");
        assert_eq!(identity.locality, "London");
        assert_eq!(reread.record_type, RecordType::Identity);

        lock_vault().expect("lock");
    }

    /// Several logins for one site: the starred one is offered first. A
    /// favourite for a *different* site only title-matches, and its star must
    /// not promote it above an exact match — the star breaks ties, it never
    /// reorders match quality.
    #[test]
    fn test_favorite_breaks_ties_but_never_beats_a_better_match() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        add_record(NewRecord {
            title: "GitHub (personal)".to_string(),
            username: "personal@example.com".to_string(),
            password: "one-secret".to_string(),
            url: Some("https://github.com".to_string()),
            ..Default::default()
        })
        .expect("add personal");

        add_record(NewRecord {
            title: "GitHub (work)".to_string(),
            username: "work@example.com".to_string(),
            password: "two-secret".to_string(),
            url: Some("https://github.com/login".to_string()),
            tags: vec![FAVORITE_TAG.to_string()],
            ..Default::default()
        })
        .expect("add work");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
        assert_eq!(matches.len(), 2);
        assert_eq!(
            matches[0].match_score, matches[1].match_score,
            "same site, same quality"
        );
        assert_eq!(
            matches[0].title, "GitHub (work)",
            "the favourite wins the tie"
        );
        assert!(matches[0].favorite);
        assert!(!matches[1].favorite);

        // A legacy record with no URL of its own: it matches by bare title
        // alone (score 40), and it is starred. (A record that *declared* an
        // unrelated URL would be a hard no — the URL vetoes title matching.)
        add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "fan@example.com".to_string(),
            password: "three-secret".to_string(),
            url: None,
            tags: vec![FAVORITE_TAG.to_string()],
            ..Default::default()
        })
        .expect("add fan");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
        assert_eq!(matches.len(), 3);
        assert_eq!(matches[0].title, "GitHub (work)");
        assert_eq!(matches[1].title, "GitHub (personal)");
        assert_eq!(
            matches[2].title, "GitHub",
            "a star must never outrank a real match"
        );
        assert!(matches[2].favorite);
        assert!(
            matches[2].match_score < matches[1].match_score,
            "title-only match ranks below a real URL match"
        );

        lock_vault().expect("lock");
    }

    /// Creation options whose RP id is the domain under test, so a registered
    /// credential lands on the same site the fill query asks for.
    fn passkey_creation_json(rp: &str) -> String {
        use base64::engine::general_purpose::URL_SAFE_NO_PAD;
        use base64::Engine as _;
        serde_json::json!({
            "rp": { "id": rp, "name": "Example RP" },
            "user": {
                "id": URL_SAFE_NO_PAD.encode(b"user-handle-0001"),
                "name": "alice@example.com",
                "displayName": "Alice"
            },
            "challenge": URL_SAFE_NO_PAD.encode(b"challenge-1"),
            "userVerified": true,
            "authenticatorSelection": {
                "residentKey": "preferred",
                "userVerification": "required"
            }
        })
        .to_string()
    }

    /// A standalone passkey's `https://rp_id` URI must not score it into the
    /// password picker: it has no password to fill (the credential provider
    /// serves it), and an empty-username dead entry would only confuse —
    /// selecting it would make `fill_record_password` fail on the type.
    #[test]
    fn test_standalone_passkey_is_offered_on_no_password_form() {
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
            ..Default::default()
        })
        .expect("add github");

        register_passkey(
            "https://github.com".to_string(),
            passkey_creation_json("github.com"),
            None,
            None,
        )
        .expect("register passkey");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
        assert_eq!(
            matches.len(),
            1,
            "the passkey must not appear as a password suggestion"
        );
        assert_eq!(matches[0].username, "user@example.com");

        lock_vault().expect("lock");
    }

    /// A *login* that also holds a passkey still has a password to fill —
    /// only the standalone `Passkey` type is skipped.
    #[test]
    fn test_login_with_attached_passkey_is_still_offered() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(&path);
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        let uuid = add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "user@example.com".to_string(),
            password: "secret123".to_string(),
            url: Some("https://github.com/login".to_string()),
            notes: None,
            tags: vec![],
            ..Default::default()
        })
        .expect("add github");

        register_passkey(
            "https://github.com".to_string(),
            passkey_creation_json("github.com"),
            Some(uuid.clone()),
            None,
        )
        .expect("attach passkey to login");

        let record = get_record(uuid).expect("get");
        assert_eq!(record.record_type, RecordType::Login);
        assert!(record.passkey.is_some(), "credential attached");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new(), "login".to_string())
                .expect("fill");
        assert_eq!(
            matches.len(),
            1,
            "a login with a passkey keeps its password fill"
        );
        assert_eq!(matches[0].username, "user@example.com");

        lock_vault().expect("lock");
    }
}
