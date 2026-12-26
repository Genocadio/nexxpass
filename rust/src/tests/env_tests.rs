//! Environment records (`docs/cli-env.md`): `.env` parsing and writing,
//! `${VAR}` expansion, validation, diffs, the per-variable sync merge, and
//! storing and resolving a stage.

#[cfg(test)]
mod tests {
    use crate::api::env::*;
    use crate::api::records::{add_record, get_record, update_record};
    use crate::api::trash::trash_record;
    use crate::api::types::{EnvVar as ApiVar, EnvironmentData as ApiEnv, NewRecord, RecordType};
    use crate::api::vault::{create_vault, set_db_path, unlock_vault};
    use crate::vault::env::{diff, dotenv, is_valid_key, is_valid_name, resolve, validate};
    use crate::vault::records::{EnvVar, EnvironmentData, RecordPlaintext};
    use crate::vault::sync_merge::three_way_merge;

    fn var(key: &str, value: &str) -> EnvVar {
        let mut v = EnvVar::default();
        v.key = key.into();
        v.value = value.into();
        v.secret = true;
        v
    }

    // ── .env ──────────────────────────────────────────────────────────────

    #[test]
    fn parses_common_dotenv_shapes() {
        let text = "\u{feff}# Database\nDATABASE_URL=postgres://u:p@db/app\n\
            export PORT=8080\nNAME='it''s literal $HOME'\n\
            GREETING=\"line1\\nline2 \\\"q\\\"\"\nMULTI=\"a\nb\"\n\
            # OLD_KEY=gone\nPLAIN=value # trailing note\nEMPTY=\n\nbad line\n";
        let p = dotenv::parse(text);
        let keys: Vec<_> = p.entries.iter().map(|e| e.key.as_str()).collect();
        assert_eq!(
            keys,
            [
                "DATABASE_URL",
                "PORT",
                "NAME",
                "GREETING",
                "MULTI",
                "OLD_KEY",
                "PLAIN",
                "EMPTY"
            ]
        );
        let get = |k: &str| p.entries.iter().find(|e| e.key == k).unwrap();
        assert_eq!(get("DATABASE_URL").note, "Database");
        assert!(get("DATABASE_URL").secret);
        assert!(!get("PORT").secret, "PORT is plain configuration");
        assert_eq!(get("NAME").value, "it");
        assert_eq!(get("GREETING").value, "line1\nline2 \"q\"");
        assert_eq!(get("MULTI").value, "a\nb");
        assert!(get("OLD_KEY").disabled);
        assert_eq!(get("PLAIN").value, "value");
        assert_eq!(get("PLAIN").note, "trailing note");
        assert_eq!(get("EMPTY").value, "");
        assert_eq!(p.warnings.len(), 1, "{:?}", p.warnings);
    }

    #[test]
    fn a_repeated_key_keeps_the_last_value_and_warns() {
        let p = dotenv::parse("A=1\nA=2\n");
        assert_eq!(p.entries.len(), 1);
        assert_eq!(p.entries[0].value, "2");
        assert_eq!(p.warnings.len(), 1);
    }

    #[test]
    fn format_reads_back_unchanged() {
        let mut disabled = var("OLD", "x");
        disabled.disabled = true;
        let mut noted = var("TOKEN", "a b \"c\" \\ $d\nnext");
        noted.note = "first\nsecond".into();
        let entries = vec![
            noted,
            var("URL", "https://x.dev/a?b=c"),
            disabled,
            var("E", ""),
        ];
        let back = dotenv::parse(&dotenv::format(&entries));
        assert!(back.warnings.is_empty(), "{:?}", back.warnings);
        assert_eq!(back.entries.len(), entries.len());
        for (a, b) in entries.iter().zip(back.entries.iter()) {
            assert_eq!(a.key, b.key);
            assert_eq!(a.value, b.value, "value of {}", a.key);
            assert_eq!(a.note, b.note);
            assert_eq!(a.disabled, b.disabled);
        }
    }

    // ── ${VAR} ────────────────────────────────────────────────────────────

    #[test]
    fn expands_within_the_stage() {
        let entries = vec![
            var("HOST", "api.example.com"),
            var("BASE", "https://${HOST}/v1"),
            var("FULL", "$BASE/users"),
            var("FALLBACK", "${UNSET:-def}"),
            var("PRICE", "\\$5"),
            var("GONE", "${NOPE}"),
        ];
        let r = resolve::resolve(&entries).unwrap();
        let get = |k: &str| r.vars.iter().find(|(key, _)| key == k).unwrap().1.clone();
        assert_eq!(get("BASE"), "https://api.example.com/v1");
        assert_eq!(get("FULL"), "https://api.example.com/v1/users");
        assert_eq!(get("FALLBACK"), "def");
        assert_eq!(get("PRICE"), "$5");
        assert_eq!(get("GONE"), "");
        assert_eq!(r.missing, ["NOPE"]);
    }

    #[test]
    fn a_loop_is_refused() {
        let entries = vec![var("A", "${B}"), var("B", "${A}")];
        assert!(resolve::resolve(&entries).is_err());
    }

    #[test]
    fn disabled_variables_are_left_out() {
        let mut off = var("OFF", "x");
        off.disabled = true;
        let r = resolve::resolve(&[var("ON", "${OFF}"), off]).unwrap();
        assert_eq!(r.vars.len(), 1);
        assert_eq!(r.missing, ["OFF"]);
    }

    // ── validation and diff ───────────────────────────────────────────────

    #[test]
    fn names_and_keys() {
        assert!(is_valid_key("_A1"));
        assert!(!is_valid_key("1A"));
        assert!(!is_valid_key("A-B"));
        assert!(is_valid_name("billing-api"));
        assert!(!is_valid_name("-x"));
        assert!(!is_valid_name("a b"));
        let env = |entries| EnvironmentData {
            project: "p".into(),
            stage: "dev".into(),
            protected: false,
            entries,
        };
        assert!(validate(Some(&env(vec![var("A", "1")]))).is_ok());
        assert!(validate(Some(&env(vec![var("A", "1"), var("A", "2")]))).is_err());
        assert!(validate(Some(&env(vec![var("A B", "1")]))).is_err());
    }

    #[test]
    fn diff_reports_names_only() {
        let d = diff(
            &[var("A", "1"), var("B", "1"), var("C", "x")],
            &[var("B", "2"), var("C", "x"), var("D", "1")],
        );
        assert_eq!(d.only_in_a, ["A"]);
        assert_eq!(d.only_in_b, ["D"]);
        assert_eq!(d.different, ["B"]);
        assert_eq!(d.same, ["C"]);
    }

    // ── sync merge ────────────────────────────────────────────────────────

    fn env_record(entries: Vec<EnvVar>) -> RecordPlaintext {
        let mut pt = RecordPlaintext::default();
        pt.uuid = "u".into();
        pt.title = "billing / dev".into();
        pt.record_type = crate::vault::records::RecordType::Environment;
        pt.environment = Some(EnvironmentData {
            project: "billing".into(),
            stage: "dev".into(),
            protected: false,
            entries,
        });
        pt
    }

    fn keys_values(pt: &RecordPlaintext) -> Vec<(String, String)> {
        pt.environment
            .as_ref()
            .unwrap()
            .entries
            .iter()
            .map(|e| (e.key.clone(), e.value.clone()))
            .collect()
    }

    #[test]
    fn merge_keeps_edits_to_different_variables() {
        let base = env_record(vec![var("A", "1"), var("B", "1"), var("C", "1")]);
        let local = env_record(vec![var("A", "1"), var("B", "local"), var("NEW_L", "x")]);
        let remote = env_record(vec![
            var("A", "remote"),
            var("B", "1"),
            var("C", "1"),
            var("NEW_R", "y"),
        ]);
        let out = three_way_merge(Some(&base), &local, &remote).unwrap();
        assert!(!out.conflicted);
        assert_eq!(
            keys_values(&out.merged),
            [
                ("A".into(), "remote".into()),
                ("B".into(), "local".into()),
                ("NEW_L".into(), "x".into()),
                ("NEW_R".into(), "y".into()),
            ],
            "C was deleted locally and untouched remotely"
        );
    }

    #[test]
    fn merge_flags_two_edits_to_one_variable() {
        let base = env_record(vec![var("A", "1")]);
        let local = env_record(vec![var("A", "local")]);
        let remote = env_record(vec![var("A", "remote")]);
        let out = three_way_merge(Some(&base), &local, &remote).unwrap();
        assert!(out.conflicted);
        assert_eq!(keys_values(&out.merged), [("A".into(), "local".into())]);
    }

    // ── stored records ────────────────────────────────────────────────────

    fn api_var(key: &str, value: &str, secret: bool) -> ApiVar {
        ApiVar {
            key: key.into(),
            value: value.into(),
            secret,
            note: String::new(),
            disabled: false,
        }
    }

    fn new_stage(project: &str, stage: &str, entries: Vec<ApiVar>) -> NewRecord {
        NewRecord {
            title: format!("{project} / {stage}"),
            record_type: RecordType::Environment,
            login: None,
            environment: Some(ApiEnv {
                project: project.into(),
                stage: stage.into(),
                protected: stage == "production",
                entries,
            }),
            ..Default::default()
        }
    }

    fn with_vault(f: impl FnOnce()) {
        let tmp = tempfile::NamedTempFile::new().expect("tmp");
        let db = tmp.path().to_str().unwrap().to_string();
        std::fs::remove_file(&db).ok();
        let _g = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        set_db_path(db.clone());
        create_vault(db.clone(), b"env-tests".to_vec()).unwrap();
        unlock_vault(db, b"env-tests".to_vec()).unwrap();
        f();
    }

    #[test]
    fn stages_store_list_and_resolve() {
        with_vault(|| {
            let dev = add_record(new_stage(
                "billing",
                "development",
                vec![
                    api_var("HOST", "localhost", false),
                    api_var("URL", "http://${HOST}:3000", true),
                ],
            ))
            .unwrap();
            add_record(new_stage(
                "billing",
                "production",
                vec![api_var("HOST", "prod", false)],
            ))
            .unwrap();

            let stages = env_list_stages().unwrap();
            assert_eq!(stages.len(), 2);
            assert_eq!(stages[0].stage, "development");
            assert!(stages[1].protected);

            let r = env_resolve_stage("billing".into(), "development".into()).unwrap();
            assert_eq!(r.vars[1].value, "http://localhost:3000");
            assert!(r.vars[1].secret);
            assert!(!r.vars[0].secret);

            let rec = get_record(dev.clone()).unwrap();
            assert_eq!(rec.environment.as_ref().unwrap().entries.len(), 2);
            let mut edited = rec.clone();
            edited
                .environment
                .as_mut()
                .unwrap()
                .entries
                .push(api_var("NEW", "1", true));
            update_record(edited).unwrap();
            let r = env_resolve_stage("billing".into(), "development".into()).unwrap();
            assert_eq!(r.vars.len(), 3);

            trash_record(dev).unwrap();
            assert!(env_resolve_stage("billing".into(), "development".into()).is_err());
            assert_eq!(env_list_stages().unwrap().len(), 1);
        });
    }

    #[test]
    fn stages_are_never_offered_to_autofill() {
        with_vault(|| {
            let mut rec = new_stage("site", "dev", vec![api_var("TOKEN", "t", true)]);
            rec.uris = vec![crate::api::types::RecordUri {
                uri: "https://example.com".into(),
                match_mode: "domain".into(),
                pattern: String::new(),
            }];
            add_record(rec).unwrap();
            let found = crate::api::autofill::fill_records_for_domain(
                "example.com".into(),
                String::new(),
                "any".into(),
            )
            .unwrap();
            assert!(found.is_empty());
            let mut named = new_stage("site", "qa", vec![api_var("A", "1", false)]);
            named.title = "site · qa".into();
            add_record(named).unwrap();
            let listed = crate::api::records::list_records().unwrap();
            let sub = |title: &str| {
                listed
                    .iter()
                    .find(|r| r.title == title)
                    .map(|r| r.username.clone())
                    .unwrap()
            };
            assert_eq!(sub("site / dev"), "site · dev · 1 variable");
            // A default title already names the stage.
            assert_eq!(sub("site · qa"), "1 variable");
        });
    }

    #[test]
    fn invalid_stages_are_refused_on_save() {
        with_vault(|| {
            let dup = new_stage(
                "p",
                "dev",
                vec![api_var("A", "1", true), api_var("A", "2", true)],
            );
            assert!(add_record(dup).is_err());
            assert!(add_record(new_stage("bad name", "dev", vec![])).is_err());
        });
    }
}
