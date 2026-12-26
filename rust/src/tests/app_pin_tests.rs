//! App logins pinned to a signing certificate (`android://<digest>@<package>`).

#[cfg(test)]
mod tests {
    use crate::api::{autofill::*, internal::*, match_ranks::*, records::*, types::*, vault::*};
    use base64::Engine;
    use tempfile::NamedTempFile;

    const REAL: [u8; 32] = [7u8; 32];
    const FAKE: [u8; 32] = [9u8; 32];

    fn b64(d: &[u8]) -> String {
        base64::engine::general_purpose::URL_SAFE.encode(d)
    }

    fn facet(pkg: &str, certs: &[&[u8]]) -> String {
        let joined: Vec<String> = certs.iter().map(|c| b64(c)).collect();
        format!("android://{}@{pkg}", joined.join(","))
    }

    fn uri(u: &str) -> RecordUri {
        RecordUri {
            uri: u.to_string(),
            match_mode: "exact".to_string(),
            pattern: String::new(),
        }
    }

    fn with_vault(records: Vec<NewRecord>, f: impl FnOnce()) {
        let tmp = NamedTempFile::new().expect("tmp");
        let path = tmp.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        let _guard = TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
        set_db_path(path.clone());
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path, b"testpass".to_vec()).expect("unlock");
        for r in records {
            add_record(r).expect("add");
        }
        f();
        lock_vault().expect("lock");
    }

    fn login(title: &str, uris: Vec<RecordUri>) -> NewRecord {
        NewRecord {
            title: title.to_string(),
            username: "me".to_string(),
            password: "pw".to_string(),
            uris,
            ..Default::default()
        }
    }

    fn titles(package: String) -> Vec<String> {
        fill_records_for_domain(String::new(), package, "login".to_string())
            .expect("fill")
            .into_iter()
            .map(|r| r.title)
            .collect()
    }

    #[test]
    fn caller_and_uri_forms_parse() {
        let c = parse_app_caller(&facet("Com.Bank.App", &[&REAL, &FAKE]));
        assert_eq!(c.package, "com.bank.app");
        assert_eq!(c.certs, Some(vec![REAL.to_vec(), FAKE.to_vec()]));
        assert_eq!(parse_app_caller(" com.bank.app ").certs, None);

        // Standard and URL-safe base64, padded or not, and colon hex all read.
        let std = base64::engine::general_purpose::STANDARD_NO_PAD.encode([0xfbu8; 32]);
        let hex = vec!["FB"; 32].join(":");
        for digest in [std, b64(&[0xfb; 32]), hex] {
            assert_eq!(
                parse_app_uri(&format!("android://{digest}@com.bank.app/")),
                Some(AppUri::Pinned {
                    package: "com.bank.app".into(),
                    cert: vec![0xfb; 32]
                })
            );
        }
        assert_eq!(
            parse_app_uri("androidapp://com.bank.app"),
            Some(AppUri::Unpinned("com.bank.app".into()))
        );
        // A digest that is not 32 bytes is kept, and never matches.
        assert_eq!(
            parse_app_uri("android://AAAA@com.bank.app"),
            Some(AppUri::Pinned {
                package: "com.bank.app".into(),
                cert: vec![]
            })
        );
        assert_eq!(parse_app_uri("https://bank.example"), None);
    }

    #[test]
    fn a_pinned_login_fills_only_the_app_with_that_certificate() {
        let pinned = facet("com.bank.app", &[&REAL]);
        with_vault(vec![login("Bank", vec![uri(&pinned)])], || {
            assert_eq!(titles(facet("com.bank.app", &[&REAL])), ["Bank"]);
            // Rotated key: the old certificate is still in the app's history.
            assert_eq!(titles(facet("com.bank.app", &[&REAL, &FAKE])), ["Bank"]);
            // Same package name, another signer: a look-alike.
            assert!(titles(facet("com.bank.app", &[&FAKE])).is_empty());
            // A caller that cannot show a certificate proves nothing.
            assert!(titles("com.bank.app".to_string()).is_empty());
            // Nor does a title or label match get it in by the back door.
            assert!(titles(facet("com.bank.app", &[])).is_empty());
        });
    }

    #[test]
    fn a_bare_package_entry_stands_aside_once_pinned() {
        let uris = vec![
            uri("androidapp://com.bank.app"),
            uri(&facet("com.bank.app", &[&REAL])),
        ];
        with_vault(vec![login("Bank", uris)], || {
            assert!(titles(facet("com.bank.app", &[&FAKE])).is_empty());
            assert_eq!(titles(facet("com.bank.app", &[&REAL])), ["Bank"]);
        });
    }

    #[test]
    fn unpinned_logins_keep_matching_by_package() {
        with_vault(
            vec![login("Chat", vec![uri("androidapp://com.chat.app")])],
            || {
                assert_eq!(titles("com.chat.app".to_string()), ["Chat"]);
                assert_eq!(titles(facet("com.chat.app", &[&FAKE])), ["Chat"]);
                assert!(titles(facet("com.other.app", &[&FAKE])).is_empty());
            },
        );
    }

    #[test]
    fn two_builds_of_one_app_can_both_be_pinned() {
        // The Play build and an F-Droid rebuild share a package, not a key.
        let uris = vec![
            uri(&facet("org.app", &[&REAL])),
            uri(&facet("org.app", &[&FAKE])),
        ];
        with_vault(vec![login("App", uris)], || {
            assert_eq!(titles(facet("org.app", &[&REAL])), ["App"]);
            assert_eq!(titles(facet("org.app", &[&FAKE])), ["App"]);
        });
    }

    #[test]
    fn an_app_identity_never_fills_a_website() {
        let pinned = facet("com.bank.app", &[&REAL]);
        with_vault(vec![login("Bank", vec![uri(&pinned)])], || {
            let web = fill_records_for_domain(
                "com.bank.app".to_string(),
                String::new(),
                "login".to_string(),
            )
            .expect("fill");
            assert!(web.is_empty(), "an android:// facet is not a host");
        });
    }
}
