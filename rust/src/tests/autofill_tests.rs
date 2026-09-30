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

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new()).expect("fill");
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
        let matches =
            fill_records_for_domain("google.com".to_string(), String::new()).expect("fill");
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

        let matches =
            fill_records_for_domain("gitlab.com".to_string(), String::new()).expect("fill");
        assert!(matches.is_empty(), "Unrelated domain must not match");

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
        })
        .expect("add pta");

        // Same browser package, different site: no match.
        let matches = fill_records_for_domain(
            "saucedemo.com".to_string(),
            "com.android.chrome".to_string(),
        )
        .expect("fill other domain");
        assert!(
            matches.is_empty(),
            "a capture note must not leak a record to a disagreeing site"
        );

        // Its own site still matches via the domain branch.
        let matches =
            fill_records_for_domain("practicetestautomation.com".to_string(), String::new())
                .expect("fill own domain");
        assert_eq!(matches.len(), 1);

        // The native path (no queried domain) still honours the capture note.
        let matches = fill_records_for_domain(String::new(), "com.android.chrome".to_string())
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
        })
        .expect("add app-a record");

        // The sibling app (same vendor segment, different app) sees nothing.
        let matches = fill_records_for_domain(String::new(), "com.example.logintestb".to_string())
            .expect("fill for sibling");
        assert!(
            matches.is_empty(),
            "one app's credential must never be offered to a sibling app"
        );

        // The owning app still matches its own record.
        let matches = fill_records_for_domain(String::new(), "com.example.logintesta".to_string())
            .expect("fill for owner");
        assert_eq!(matches.len(), 1);

        // The package-shaped title must not read as a web domain either: the
        // vendor segment "example" may not match a visit to example.com.
        let matches = fill_records_for_domain("example.com".to_string(), String::new())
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
        })
        .expect("add no-url");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new()).expect("fill");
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
        })
        .expect("add spotify");

        // Package "com.spotify.music" → label "spotify" → matches title "Spotify".
        let matches =
            fill_records_for_domain(String::new(), "com.spotify.music".to_string()).expect("fill");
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
        })
        .expect("add github");

        // Package match via the "Captured from" notes pattern.
        let matches =
            fill_records_for_domain(String::new(), "com.github.android".to_string()).expect("fill");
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
        })
        .expect("add notes");

        // Unrelated package must not match.
        let matches =
            fill_records_for_domain(String::new(), "com.spotify.music".to_string()).expect("fill");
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
        })
        .expect("add github");

        add_record(NewRecord {
            title: "Spotify".to_string(),
            username: "sp@example.com".to_string(),
            password: "pw-sp".to_string(),
            url: None,
            notes: None,
            tags: vec![],
        })
        .expect("add spotify");

        // A domain-bearing request identifies as a website, so the package
        // carried alongside it is ignored: the URL-less Spotify record (an
        // app identity) must not appear, only the GitHub site match.
        let matches =
            fill_records_for_domain("github.com".to_string(), "com.spotify.music".to_string())
                .expect("fill");
        assert_eq!(matches.len(), 1);
        assert_eq!(matches[0].title, "GitHub");

        // The same package with no domain is a native-app request and still
        // matches its own record.
        let matches =
            fill_records_for_domain(String::new(), "com.spotify.music".to_string()).expect("fill");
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
        })
        .expect("add app record");

        // Even with the capturing package in hand, a website query must not
        // match the app capture by package note.
        let matches =
            fill_records_for_domain("someapp.com".to_string(), "com.someapp.client".to_string())
                .expect("fill web");
        assert!(
            matches.is_empty(),
            "an app capture must not be offered by package on a website"
        );

        // Without a domain the same package matches its own capture.
        let matches = fill_records_for_domain(String::new(), "com.someapp.client".to_string())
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
        })
        .expect("add record");

        // Package label is "slack" (com.slack.android), so step 4 is reached.
        let matches =
            fill_records_for_domain(String::new(), "com.slack.android".to_string()).expect("fill");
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
            // Domain label is "slack" — agrees with the package label.
            url: Some("https://acme.slack.com/".to_string()),
            notes: None,
            tags: vec![],
        })
        .expect("add record");

        let matches =
            fill_records_for_domain(String::new(), "com.slack.android".to_string()).expect("fill");
        assert_eq!(matches.len(), 1, "agreeing URL domain must match");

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
        })
        .expect("add record");

        let matches =
            fill_records_for_domain(String::new(), "com.spotify.music".to_string()).expect("fill");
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
        })
        .expect("add record");

        let matches =
            fill_records_for_domain(String::new(), "com.android.chrome".to_string()).expect("fill");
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
        })
        .expect("add record");

        let matches =
            fill_records_for_domain(String::new(), "com.spotify.music".to_string()).expect("fill");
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

        let result = fill_records_for_domain("github.com".to_string(), String::new());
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
        })
        .expect("add record");

        // Another tenant of the same public suffix: no match.
        let matches =
            fill_records_for_domain("bar.github.io".to_string(), String::new()).expect("fill");
        assert!(
            matches.is_empty(),
            "a shared public suffix must not link unrelated sites"
        );

        // Its own host and subdomains still match.
        let matches =
            fill_records_for_domain("foo.github.io".to_string(), String::new()).expect("fill");
        assert_eq!(matches.len(), 1);
        let matches = fill_records_for_domain("login.foo.github.io".to_string(), String::new())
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
        })
        .expect("add record");

        let matches = fill_records_for_domain("brand.de".to_string(), String::new()).expect("fill");
        assert!(
            matches.is_empty(),
            "different ccTLDs are different services"
        );

        let matches =
            fill_records_for_domain("brand.co.uk".to_string(), String::new()).expect("fill");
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
        })
        .expect("add legacy");

        add_record(NewRecord {
            title: "Sub".to_string(),
            username: "sub".to_string(),
            password: "pw".to_string(),
            url: Some("https://auth.github.com".to_string()),
            notes: None,
            tags: vec![],
        })
        .expect("add sub");

        add_record(NewRecord {
            title: "Exact".to_string(),
            username: "exact".to_string(),
            password: "pw".to_string(),
            url: Some("https://github.com/login".to_string()),
            notes: None,
            tags: vec![],
        })
        .expect("add exact");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new()).expect("fill");
        assert_eq!(matches.len(), 3, "all three records match");
        assert_eq!(matches[0].title, "Exact");
        assert!(
            matches[0].match_score > matches[1].match_score
                && matches[1].match_score > matches[2].match_score,
            "scores must be strictly descending: {:?}",
            matches.iter().map(|m| m.match_score).collect::<Vec<_>>()
        );
        assert_eq!(matches[2].title, "GitHub");
        assert_eq!(matches[2].username, "legacy");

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
        })
        .expect("add record");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new()).expect("fill");
        assert!(
            matches.is_empty(),
            "notes must not leak a record to a disagreeing site"
        );

        let matches =
            fill_records_for_domain("example.com".to_string(), String::new()).expect("fill");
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
        })
        .expect("add record");

        let matches =
            fill_records_for_domain("github.com".to_string(), String::new()).expect("fill");
        assert_eq!(matches.len(), 1, "userinfo and port must be stripped");

        lock_vault().expect("lock");
    }
}
