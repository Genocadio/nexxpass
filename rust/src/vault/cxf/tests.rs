use super::*;
use crate::vault::records::RecordType;

/// Minimal valid CXF document around one account's items.
fn doc(items: Json) -> Vec<u8> {
    json!({
        "version": { "major": 1, "minor": 0 },
        "exporterRpId": "source.example.com",
        "exporterDisplayName": "Source Manager",
        "timestamp": 1_705_228_800u64,
        "accounts": [{
            "id": "DZSXp7iBQY-Fg-OofakQtQ",
            "username": "jane",
            "email": "jane@example.com",
            "collections": [],
            "items": items,
        }],
    })
    .to_string()
    .into_bytes()
}

/// The parsed record as the import pipeline will store it, so the
/// vault's payload rules can be asserted too. Built by mutation: the
/// record type zeroizes on drop, which rules out functional update.
fn to_plaintext(rec: &ImportedRecord) -> RecordPlaintext {
    let mut pt = RecordPlaintext::default();
    pt.schema_version = crate::vault::records::RECORD_SCHEMA_VERSION;
    pt.uuid = uuid::Uuid::new_v4().to_string();
    pt.title = rec.title.clone();
    pt.notes = rec.notes.clone();
    pt.url = rec.url.clone();
    pt.tags = rec.tags.clone();
    pt.favorite = rec.favorite;
    pt.archived = rec.archived;
    pt.created_at = rec.created_at.unwrap_or(1);
    pt.updated_at = rec.updated_at.unwrap_or(1);
    pt.record_type = rec.record_type;
    pt.login = crate::api::internal::build_import_login(rec);
    pt.uris = rec.uris.clone();
    pt.secure_note = rec.secure_note.clone();
    pt.card = rec.card.clone();
    pt.identity = rec.identity.clone();
    pt.passkey = rec.passkey.clone();
    pt
}

fn assert_valid(recs: &[ImportedRecord]) {
    for rec in recs {
        crate::api::convert::validate_record_payload(&to_plaintext(rec))
            .unwrap_or_else(|e| panic!("record {:?} failed validation: {e}", rec.title));
    }
}

#[test]
fn detects_cxf_header_but_not_plain_1password_json() {
    assert!(looks_like_cxf(&json!({
        "version": {"major": 1, "minor": 0},
        "exporterRpId": "x.example",
        "accounts": [],
    })));
    // 1Password JSON also has `accounts` — it must not look like CXF.
    assert!(!looks_like_cxf(&json!({
        "accounts": [{"vaults": []}],
    })));
    assert!(!looks_like_cxf(&json!({"items": [], "folders": []})));
}

#[test]
fn rejects_unsupported_major_version() {
    let payload = json!({
        "version": { "major": 2, "minor": 0 },
        "exporterRpId": "x.example",
        "accounts": [],
    })
    .to_string();
    let err = parse(payload.as_bytes()).expect_err("major 2 must be refused");
    assert!(err.contains('2'), "names the version: {err}");
}

#[test]
fn parses_login_with_scope_and_metadata() {
    let payload = doc(json!([{
        "id": "aXRlbTE",
        "creationAt": 1_705_142_400u64,
        "modifiedAt": 1_705_228_800u64,
        "title": "GitHub Login",
        "scope": { "urls": ["https://github.com", "https://github.com", ""], "androidApps": [] },
        "credentials": [{
            "type": "basic-auth",
            "username": { "fieldType": "string", "value": "octocat" },
            "password": { "fieldType": "concealed-string", "value": " sup3r secret " }
        }],
        "tags": ["work"],
        "favorite": true,
    }]));
    let records = parse(&payload).expect("parse");
    assert_eq!(records.len(), 1);
    let rec = &records[0];
    assert_eq!(rec.record_type, RecordType::Login);
    assert_eq!(rec.title, "GitHub Login");
    assert_eq!(rec.username, "octocat");
    // Passwords keep their spaces — only empties are dropped.
    assert_eq!(rec.password, " sup3r secret ");
    assert_eq!(rec.created_at, Some(1_705_142_400));
    assert_eq!(rec.updated_at, Some(1_705_228_800));
    assert_eq!(rec.tags, vec!["work".to_string()]);
    assert!(rec.favorite);
    // Duplicate/blank scope URLs collapse to one association.
    assert_eq!(rec.uris.len(), 1);
    assert_eq!(rec.uris[0].uri, "https://github.com");
    assert_eq!(rec.url.as_deref(), Some("https://github.com"));
    assert_valid(&records);
}

#[test]
fn parses_login_with_passkey_and_totp() {
    use base64::engine::general_purpose::STANDARD;
    use base64::Engine as _;

    let scalar = [7u8; 32];
    let pkcs8 = pkcs8_from_scalar(&scalar).expect("pkcs8");
    let credential_bytes = [0xff, 0xee, 0xdd, 0xcc, 0x05];
    let payload = doc(json!([{
        "title": "GitHub",
        "scope": { "urls": ["https://github.com"], "androidApps": [] },
        "credentials": [
            {
                "type": "basic-auth",
                "username": { "fieldType": "string", "value": "octocat" },
                "password": { "fieldType": "concealed-string", "value": "hunter2" }
            },
            {
                "type": "totp",
                "secret": "JBSWY3DPEHPK3PXP",
                "period": 30,
                "digits": 6,
                "algorithm": "sha1",
                "issuer": "GitHub",
                "username": "octocat@example.com"
            },
            {
                "type": "passkey",
                // Standard base64 with padding — a sloppy exporter; the
                // vault's canonical form is base64url.
                "credentialId": STANDARD.encode(credential_bytes),
                "rpId": "github.com",
                "username": { "fieldType": "string", "value": "octocat" },
                "userDisplayName": { "fieldType": "string", "value": "Octo Cat" },
                "userHandle": STANDARD.encode([1u8, 2, 3, 4]),
                "key": base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(&pkcs8)
            },
            { "type": "future-credential", "data": "ignored" }
        ]
    }]));
    let records = parse(&payload).expect("parse");
    // One item, one login — passkey and totp fold in; the unknown type
    // is ignored rather than failing the document.
    assert_eq!(records.len(), 1);
    let rec = &records[0];
    assert_eq!(rec.record_type, RecordType::Login);
    assert_eq!(rec.username, "octocat");
    assert_eq!(rec.password, "hunter2");

    let totp = rec.totp_secret.as_deref().expect("totp");
    // Default parameters but a label: an otpauth URI that keeps it.
    assert!(
        totp.starts_with("otpauth://totp/GitHub:octocat@example.com?secret="),
        "{totp}"
    );
    let parsed = totp::parse_stored(totp).expect("stored parses");
    assert_eq!(parsed.issuer, "GitHub");
    assert_eq!(parsed.account, "octocat@example.com");

    let pk = rec.passkey.as_ref().expect("passkey");
    assert_eq!(pk.rp_id, "github.com");
    assert_eq!(pk.user_name.as_deref(), Some("octocat"));
    assert_eq!(pk.user_display_name.as_deref(), Some("Octo Cat"));
    assert_eq!(pk.user_name.as_deref(), Some("octocat"));
    assert_eq!(
        pk.credential_id,
        base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(credential_bytes)
    );
    assert_eq!(pk.private_key, b64u_encode(&scalar));
    assert_eq!(pk.sign_count, 0, "CXF carries no counter; start at zero");
    assert!(pk.discoverable);
    assert_valid(&records);
}

#[test]
fn parses_standalone_passkey_item() {
    let scalar = [9u8; 32];
    let pkcs8 = pkcs8_from_scalar(&scalar).expect("pkcs8");
    let payload = doc(json!([{
        "title": "Example RP",
        "credentials": [{
            "type": "passkey",
            "credentialId": "AQIDBA",
            "rpId": "example.com",
            "username": "ada",
            "userDisplayName": "Ada",
            "userHandle": "AQID",
            "key": b64u_encode(&pkcs8)
        }]
    }]));
    let records = parse(&payload).expect("parse");
    assert_eq!(records.len(), 1);
    let rec = &records[0];
    assert_eq!(rec.record_type, RecordType::Passkey);
    assert_eq!(rec.title, "Example RP");
    // Parity with `register_passkey`'s standalone shape.
    assert_eq!(rec.url.as_deref(), Some("https://example.com"));
    assert_eq!(rec.uris.len(), 1);
    assert_eq!(rec.username, "");
    let pk = rec.passkey.as_ref().expect("passkey");
    assert_eq!(pk.rp_id, "example.com");
    assert_eq!(pk.private_key, b64u_encode(&scalar));
    assert_valid(&records);
}

#[test]
fn bad_passkey_key_keeps_the_login() {
    let payload = doc(json!([{
        "title": "Example",
        "credentials": [
            { "type": "basic-auth", "username": "ada", "password": "pw" },
            { "type": "passkey", "credentialId": "AQID", "rpId": "example.com",
              "username": "ada", "userDisplayName": "Ada", "userHandle": "",
              "key": "still-encrypted|blob" }
        ]
    }]));
    let records = parse(&payload).expect("parse");
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].record_type, RecordType::Login);
    assert_eq!(records[0].password, "pw");
    assert!(records[0].passkey.is_none());
    assert_valid(&records);
}

#[test]
fn nondefault_totp_parameters_survive_an_otpauth_uri() {
    let payload = doc(json!([{
        "title": "Bank",
        "credentials": [{
            "type": "totp",
            "secret": "JBSWY3DPEHPK3PXP",
            "period": 60,
            "digits": 8,
            "algorithm": "sha256",
            "issuer": "Banks R Us"
        }]
    }]));
    let records = parse(&payload).expect("parse");
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].record_type, RecordType::Authenticator);
    let stored = records[0].totp_secret.as_deref().expect("totp");
    let parsed = totp::parse_stored(stored).expect("stored parses");
    assert_eq!(parsed.params.period, 60);
    assert_eq!(parsed.params.digits, 8);
    assert!(matches!(
        parsed.params.algorithm,
        totp::TotpAlgorithm::Sha256
    ));
    assert_eq!(parsed.issuer, "Banks R Us");
    assert_valid(&records);
}

#[test]
fn unknown_algorithm_totp_is_ignored_but_the_login_imports() {
    let payload = doc(json!([{
        "title": "Example",
        "credentials": [
            { "type": "basic-auth", "username": "ada", "password": "pw" },
            { "type": "totp", "secret": "JBSWY3DPEHPK3PXP", "period": 30,
              "digits": 6, "algorithm": "md5" }
        ]
    }]));
    let records = parse(&payload).expect("parse");
    assert_eq!(records.len(), 1);
    assert!(
        records[0].totp_secret.is_none(),
        "§3.3.16: unknown algorithm ignored"
    );
    assert_eq!(records[0].password, "pw");
}

#[test]
fn note_beside_a_login_becomes_its_notes() {
    let payload = doc(json!([{
        "title": "Example",
        "credentials": [
            { "type": "basic-auth", "username": "ada", "password": "pw" },
            { "type": "note", "content": { "fieldType": "string", "value": "recovery codes" } }
        ]
    }]));
    let records = parse(&payload).expect("parse");
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].record_type, RecordType::Login);
    assert_eq!(records[0].notes.as_deref(), Some("recovery codes"));
    assert_valid(&records);
}

#[test]
fn note_alone_is_a_secure_note() {
    let payload = doc(json!([{
        "title": "Gym locker",
        "credentials": [
            { "type": "note", "content": { "fieldType": "string", "value": "42-17-9" } }
        ]
    }]));
    let records = parse(&payload).expect("parse");
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].record_type, RecordType::SecureNote);
    assert_eq!(
        records[0].secure_note.as_ref().expect("note").body,
        "42-17-9"
    );
    assert_valid(&records);
}

#[test]
fn parses_cards_identities_and_app_scope() {
    let payload = doc(json!([
        {
            "title": "Personal Visa",
            "credentials": [{
                "type": "credit-card",
                "number": { "fieldType": "concealed-string", "value": "4111111111111111" },
                "fullName": { "fieldType": "string", "value": "Jane Smith" },
                "cardType": { "fieldType": "string", "value": "Visa" },
                "verificationNumber": { "fieldType": "concealed-string", "value": "123" },
                "expiryDate": { "fieldType": "year-month", "value": "2027-08" }
            }],
            "tags": ["finance"]
        },
        {
            "title": "Jane Smith",
            "scope": { "urls": [], "androidApps": [{"bundleId": "com.example.app"}] },
            "credentials": [
                {
                    "type": "address",
                    "streetAddress": { "fieldType": "string", "value": "1 Main St\nApt 4" },
                    "city": { "fieldType": "string", "value": "Springfield" },
                    "territory": { "fieldType": "string", "value": "IL" },
                    "country": { "fieldType": "country-code", "value": "US" },
                    "postalCode": { "fieldType": "string", "value": "62704" },
                    "tel": { "fieldType": "string", "value": "+1 555 0100" }
                },
                { "type": "person-name", "title": "Ms",
                  "given": { "fieldType": "string", "value": "Jane" },
                  "surname": { "fieldType": "string", "value": "Smith" } },
                { "type": "identity-document",
                  "identificationNumber": { "fieldType": "string", "value": "123-45-6789" },
                  "birthDate": { "fieldType": "date", "value": "1990-04-01" } },
                {
                    "type": "credit-card",
                    "number": { "fieldType": "concealed-string", "value": "5500000000000004" }
                }
            ]
        }
    ]));
    let records = parse(&payload).expect("parse");
    assert_eq!(records.len(), 2, "one item per record here");

    let card = &records[0];
    assert_eq!(card.record_type, RecordType::Card);
    assert_eq!(card.tags, vec!["finance".to_string()]);
    let c = card.card.as_ref().expect("card");
    assert_eq!(c.number, "4111111111111111");
    assert_eq!(c.cardholder_name, "Jane Smith");
    assert_eq!(c.brand.as_deref(), Some("Visa"));
    assert_eq!(c.code, "123");
    assert_eq!(c.exp_month, Some(8));
    assert_eq!(c.exp_year, Some(2027));

    let id = &records[1];
    assert_eq!(id.record_type, RecordType::Identity);
    // App scope becomes the vault's androidapp:// URI form.
    assert_eq!(id.uris.len(), 1);
    assert_eq!(id.uris[0].uri, "androidapp://com.example.app");
    let i = id.identity.as_ref().expect("identity");
    assert_eq!(i.street_address, "1 Main St");
    assert_eq!(i.extended_address, "Apt 4");
    assert_eq!(i.locality, "Springfield");
    assert_eq!(i.region, "IL");
    assert_eq!(i.country, "US");
    assert_eq!(i.phone, "+1 555 0100");
    assert_eq!(i.prefix, "Ms");
    assert_eq!(i.given_name, "Jane");
    assert_eq!(i.family_name, "Smith");
    assert_eq!(i.full_name, "Jane Smith");
    assert_eq!(i.ssn, "123-45-6789");
    assert_eq!(i.date_of_birth, "1990-04-01");
    // The co-located card rides the identity payload (validation allows it).
    assert_eq!(id.card.as_ref().expect("card").number, "5500000000000004");
    assert_valid(&records);
}

#[test]
fn build_roundtrip_preserves_credentials() {
    let scalar = [3u8; 32];
    let pkcs8 = pkcs8_from_scalar(&scalar).expect("pkcs8");
    // Import a document, rebuild it, import again: the second parse must
    // see the same secrets — the direction a user actually cares about.
    let first = parse(&doc(json!([
        {
            "title": "GitHub",
            "scope": { "urls": ["https://github.com"], "androidApps": [{"bundleId": "com.github.android"}] },
            "credentials": [
                { "type": "basic-auth", "username": "octocat", "password": "hunter2" },
                { "type": "totp", "secret": "JBSWY3DPEHPK3PXP", "period": 60,
                  "digits": 8, "algorithm": "sha256", "issuer": "GitHub",
                  "username": "octocat@example.com" },
                { "type": "passkey", "credentialId": "AQIDBA", "rpId": "github.com",
                  "username": "octocat", "userDisplayName": "Octo",
                  "userHandle": "AQID", "key": b64u_encode(&pkcs8) }
            ],
            "tags": ["work"]
        },
        {
            "title": "Standalone RP",
            "credentials": [{ "type": "passkey", "credentialId": "BAUGBw",
                "rpId": "standalone.example", "username": "grace",
                "userDisplayName": "Grace", "userHandle": "AQID",
                "key": b64u_encode(&pkcs8) }]
        },
        { "title": "Note only",
          "credentials": [{ "type": "note", "content": "don't forget" }] },
        {
            "title": "Visa",
            "credentials": [{ "type": "credit-card",
                "number": "4111111111111111", "fullName": "Jane",
                "expiryDate": { "fieldType": "year-month", "value": "2027-08" } }]
        }
    ])))
    .expect("first parse");

    let plaintexts: Vec<RecordPlaintext> = first.iter().map(to_plaintext).collect();
    let exported = build(&plaintexts, 1_705_228_800).expect("build");
    let second = parse(exported.as_bytes()).expect("re-parse");

    assert_eq!(second.len(), first.len());
    let login = second
        .iter()
        .find(|r| r.record_type == RecordType::Login)
        .expect("login round-tripped");
    assert_eq!(login.username, "octocat");
    assert_eq!(login.password, "hunter2");
    assert_eq!(login.tags, vec!["work".to_string()]);
    assert_eq!(login.uris.len(), 2, "website + app scope");
    assert!(login
        .uris
        .iter()
        .any(|u| u.uri == "androidapp://com.github.android"));

    let totp = totp::parse_stored(login.totp_secret.as_deref().expect("totp")).expect("parse");
    assert_eq!(totp.params.period, 60);
    assert_eq!(totp.params.digits, 8);
    assert!(matches!(totp.params.algorithm, totp::TotpAlgorithm::Sha256));
    assert_eq!(totp.issuer, "GitHub");

    let pk = login.passkey.as_ref().expect("passkey");
    assert_eq!(
        pk.private_key,
        b64u_encode(&scalar),
        "scalar survives PKCS#8 wrapping"
    );
    assert_eq!(pk.rp_id, "github.com");

    let standalone = second
        .iter()
        .find(|r| r.record_type == RecordType::Passkey && r.title == "Standalone RP")
        .expect("standalone passkey");
    let exported_doc: Json = serde_json::from_str(&exported).expect("json");
    let items = exported_doc
        .pointer("/accounts/0/items")
        .and_then(Json::as_array)
        .expect("items");
    let standalone_item = items
        .iter()
        .find(|i| i["title"] == "Standalone RP")
        .expect("item");
    assert!(
        standalone_item.get("scope").is_none(),
        "§3.3.12: passkey-only items carry no scope"
    );
    assert_eq!(standalone.uris.len(), 1);

    let note = second
        .iter()
        .find(|r| r.record_type == RecordType::SecureNote)
        .expect("note");
    assert_eq!(
        note.secure_note.as_ref().expect("body").body,
        "don't forget"
    );

    let card = second
        .iter()
        .find(|r| r.record_type == RecordType::Card)
        .expect("card");
    let c = card.card.as_ref().expect("card");
    assert_eq!(c.number, "4111111111111111");
    assert_eq!(c.exp_year, Some(2027));
    assert_eq!(c.exp_month, Some(8));
}

#[test]
fn build_skips_trash_and_unsupported_types() {
    let mut login = crate::vault::records::LoginData::default();
    login.username = "x".into();
    let mut trashed = RecordPlaintext::default();
    trashed.title = "In the trash".into();
    trashed.record_type = RecordType::Login;
    trashed.login = Some(login);
    trashed.trashed_at = Some(1_705_000_000);

    let mut ssh_key = crate::vault::records::SshKeyData::default();
    ssh_key.private_key = "pem".into();
    let mut ssh = RecordPlaintext::default();
    ssh.title = "Server key".into();
    ssh.record_type = RecordType::SshKey;
    ssh.ssh_key = Some(ssh_key);

    let exported = build(&[trashed, ssh], 0).expect("build");
    let doc: Json = serde_json::from_str(&exported).expect("json");
    let items = doc
        .pointer("/accounts/0/items")
        .and_then(Json::as_array)
        .expect("items");
    assert!(items.is_empty(), "nothing exportable in that pair");
    assert_eq!(doc["version"]["major"], 1);
    assert_eq!(doc["exporterRpId"], EXPORTER_RP_ID);
}

#[test]
fn totp_secret_is_valid_base32() {
    // "Hello!" bytes — padded and unpadded encodings both decode back.
    let encoded = base32_encode(b"Hello!");
    assert_eq!(encoded, "JBSWY3DPEE======".trim_end_matches('='));
    assert_eq!(totp::decode_base32(&encoded).expect("decode"), b"Hello!");
}
