//! Runs the shared autofill cases in `docs/vectors/autofill-match.json`
//! against the real matcher (`fill_records_for_request`) with an unlocked
//! vault. The file is the single list of what may be offered where; the
//! Flutter bridge and the native path both call this matcher.

#[cfg(test)]
mod tests {
    use crate::api::{autofill::*, records::*, types::*, vault::*};
    use serde_json::Value;
    use std::collections::HashMap;
    use tempfile::NamedTempFile;

    const VECTORS: &str = include_str!("../../../docs/vectors/autofill-match.json");

    fn s(v: &Value, key: &str) -> String {
        v.get(key)
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string()
    }

    fn record_for(v: &Value) -> NewRecord {
        let title = s(v, "title");
        let url = v.get("url").and_then(Value::as_str).map(str::to_string);
        let uris = v
            .get("uris")
            .and_then(Value::as_array)
            .map(|list| {
                list.iter()
                    .map(|u| RecordUri {
                        uri: s(u, "uri"),
                        match_mode: s(u, "match"),
                        pattern: String::new(),
                    })
                    .collect()
            })
            .unwrap_or_default();
        let base = NewRecord {
            title: title.clone(),
            url,
            uris,
            ..Default::default()
        };
        match s(v, "type").as_str() {
            "login" => NewRecord {
                username: s(v, "username"),
                password: "pw".into(),
                ..base
            },
            "card" => NewRecord {
                record_type: RecordType::Card,
                card: Some(CardData {
                    cardholder_name: "ADA LOVELACE".into(),
                    number: "4111111111111111".into(),
                    exp_month: Some(3),
                    exp_year: Some(2029),
                    code: "123".into(),
                    brand: Some("Visa".into()),
                    ..Default::default()
                }),
                ..base
            },
            "identity" => NewRecord {
                record_type: RecordType::Identity,
                identity: Some(IdentityData {
                    full_name: "Ada Lovelace".into(),
                    email: "ada@example.com".into(),
                    ..Default::default()
                }),
                ..base
            },
            "environment" => NewRecord {
                record_type: RecordType::Environment,
                environment: Some(EnvironmentData {
                    project: "github.com".into(),
                    stage: "development".into(),
                    protected: false,
                    entries: vec![EnvVar {
                        key: "TOKEN".into(),
                        value: "t".into(),
                        secret: true,
                        note: String::new(),
                        disabled: false,
                    }],
                }),
                ..base
            },
            "ssh_key" => NewRecord {
                record_type: RecordType::SshKey,
                ssh_key: Some(SshKeyData {
                    private_key: "-----BEGIN OPENSSH PRIVATE KEY-----".into(),
                    ..Default::default()
                }),
                ..base
            },
            "authenticator" => NewRecord {
                record_type: RecordType::Authenticator,
                login: Some(LoginData {
                    totp: Some("JBSWY3DPEHPK3PXP".into()),
                    ..Default::default()
                }),
                ..base
            },
            "wifi" => NewRecord {
                record_type: RecordType::Wifi,
                wifi: Some(WifiData {
                    ssid: "home".into(),
                    security: "wpa2".into(),
                    password: Some("pw".into()),
                    ..Default::default()
                }),
                ..base
            },
            other => panic!("unknown record type in vectors: {other}"),
        }
    }

    #[test]
    fn shared_autofill_vectors() {
        let doc: Value = serde_json::from_str(VECTORS).expect("vectors parse");
        let f = NamedTempFile::new().expect("tmp");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        let _guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        set_db_path(path.clone());
        create_vault(path.clone(), b"testpass".to_vec()).expect("create");
        unlock_vault(path.clone(), b"testpass".to_vec()).expect("unlock");

        let mut id_of_uuid = HashMap::new();
        for r in doc["records"].as_array().expect("records") {
            let uuid = add_record(record_for(r)).expect("add record");
            id_of_uuid.insert(uuid, s(r, "id"));
        }

        let mut failures = Vec::new();
        for case in doc["cases"].as_array().expect("cases") {
            let q = &case["query"];
            let got: Vec<String> = fill_records_for_request(
                s(q, "domain"),
                s(q, "package"),
                s(q, "form"),
                s(q, "scheme"),
            )
            .expect("fill")
            .into_iter()
            .map(|m| id_of_uuid[&m.uuid].clone())
            .collect();
            let mut want: Vec<String> = case["expect"]
                .as_array()
                .expect("expect")
                .iter()
                .map(|v| v.as_str().unwrap().to_string())
                .collect();
            let mut got_cmp = got.clone();
            if case.get("unordered").and_then(Value::as_bool) == Some(true) {
                got_cmp.sort();
                want.sort();
            }
            if got_cmp != want {
                failures.push(format!("{}: got {got:?}, want {want:?}", s(case, "name")));
            }
        }
        lock_vault().expect("lock");
        assert!(
            failures.is_empty(),
            "autofill vectors:\n{}",
            failures.join("\n")
        );
    }
}
