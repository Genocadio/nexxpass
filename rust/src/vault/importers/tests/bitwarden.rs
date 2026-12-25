//! Bitwarden JSON import tests.

use super::*;

#[test]
fn test_parse_bitwarden_json() {
    let bw_json = r#"{
        "encrypted": false,
        "items": [
            {
                "type": 1,
                "name": "GitHub Account",
                "notes": "Work git account",
                "login": {
                    "username": "octocat",
                    "password": "supersecretpassword",
                    "totp": "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP",
                    "uris": [
                        { "uri": "https://github.com/login", "match": 0 },
                        { "uri": "https://gist.github.com", "match": null }
                    ]
                }
            },
            {
                "type": 3,
                "name": "Corporate Visa",
                "notes": "Company card",
                "card": {
                    "cardholderName": "Octo Cat",
                    "brand": "Visa",
                    "number": "4111111111111111",
                    "expMonth": "12",
                    "expYear": "2028",
                    "code": "123"
                }
            },
            {
                "type": 4,
                "name": "Work Profile",
                "identity": {
                    "title": "Mr",
                    "firstName": "Octo",
                    "middleName": "The",
                    "lastName": "Cat",
                    "address1": "123 Octo Lane",
                    "city": "San Francisco",
                    "state": "CA",
                    "postalCode": "94107",
                    "country": "US",
                    "company": "GitHub Inc",
                    "email": "octo@github.com",
                    "phone": "555-0199",
                    "ssn": "000-00-0000"
                }
            },
            {
                "type": 2,
                "name": "Server SSH Keys Note",
                "notes": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGitHubTestKey"
            }
        ]
    }"#;

    let records = parse_bitwarden_json(bw_json.as_bytes()).expect("Bitwarden JSON parse failed");
    assert_eq!(records.len(), 4);

    // Record 1: Login
    assert_eq!(records[0].title, "GitHub Account");
    assert_eq!(records[0].username, "octocat");
    assert_eq!(records[0].password, "supersecretpassword");
    assert_eq!(records[0].url.as_deref(), Some("https://github.com/login"));
    assert_eq!(records[0].uris.len(), 2);
    assert_eq!(
        records[0].totp_secret.as_deref(),
        Some("otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP")
    );
    assert_eq!(records[0].record_type, RecordType::Login);

    // Record 2: Card
    assert_eq!(records[1].title, "Corporate Visa");
    assert_eq!(records[1].record_type, RecordType::Card);
    let card = records[1].card.as_ref().unwrap();
    assert_eq!(card.cardholder_name, "Octo Cat");
    assert_eq!(card.brand.as_deref(), Some("Visa"));
    assert_eq!(card.number, "4111111111111111");
    assert_eq!(card.exp_month, Some(12));
    assert_eq!(card.exp_year, Some(2028));
    assert_eq!(card.code, "123");

    // Record 3: Identity
    assert_eq!(records[2].title, "Work Profile");
    assert_eq!(records[2].record_type, RecordType::Identity);
    let id = records[2].identity.as_ref().unwrap();
    assert_eq!(id.given_name, "Octo");
    assert_eq!(id.family_name, "Cat");
    assert_eq!(id.full_name, "Octo The Cat");
    assert_eq!(id.email, "octo@github.com");
    assert_eq!(id.street_address, "123 Octo Lane");
    assert_eq!(id.locality, "San Francisco");
    assert_eq!(id.region, "CA");
    assert_eq!(id.postal_code, "94107");
    assert_eq!(id.company, "GitHub Inc");
    assert_eq!(id.ssn, "000-00-0000");

    // Record 4: Secure Note
    assert_eq!(records[3].title, "Server SSH Keys Note");
    assert_eq!(records[3].record_type, RecordType::SecureNote);
    assert_eq!(
        records[3]
            .secure_note
            .as_ref()
            .map(|note| note.body.as_str()),
        Some("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGitHubTestKey")
    );
    assert_eq!(
        records[3].notes.as_deref(),
        Some("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGitHubTestKey")
    );
}

// ── Bitwarden passkeys (fido2Credentials) ────────────────────────────────

/// A real unencrypted PKCS8 `ECPrivateKey` (P-256) around `scalar` —
/// the shape WebAuthn's `exportKey("pkcs8")` produces and Bitwarden's
/// plaintext exports carry as `keyValue`. Delegates to the production
/// encoder so the two can never drift.
fn pkcs8_p256(scalar: &[u8]) -> Vec<u8> {
    crate::vault::fido2::pkcs8_from_scalar(scalar).expect("scalar")
}

#[test]
fn test_bitwarden_json_imports_passkey_on_login() {
    use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
    use base64::Engine as _;

    let scalar = [7u8; 32];
    let pkcs8 = pkcs8_p256(&scalar);
    // Bytes whose standard base64 uses '+', '/' and '=' padding — the
    // alphabet mismatch the normaliser must erase.
    let credential_bytes = [0xff, 0xee, 0xdd, 0xcc, 0x05];
    let user_handle_bytes = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06];

    let json = serde_json::json!({
        "encrypted": false,
        "items": [{
            "type": 1,
            "name": "GitHub Account",
            "login": {
                "username": "octocat",
                "password": "supersecretpassword",
                "uris": [{ "uri": "https://github.com" }],
                "fido2Credentials": [{
                    "credentialId": STANDARD.encode(credential_bytes),
                    "keyType": "public-key",
                    "keyAlgorithm": "ECDSA",
                    "keyCurve": "P-256",
                    "keyValue": STANDARD.encode(&pkcs8),
                    "rpId": "github.com",
                    "rpName": "GitHub",
                    "userHandle": STANDARD.encode(user_handle_bytes),
                    "userName": "octocat@example.com",
                    "userDisplayName": "Octo Cat",
                    "counter": "7",
                    "discoverable": "true"
                }]
            }
        }]
    })
    .to_string();

    let records = parse_bitwarden_json(json.as_bytes()).expect("parse");
    assert_eq!(records.len(), 1);
    let rec = &records[0];
    // The login itself is untouched by the credential.
    assert_eq!(rec.record_type, RecordType::Login);
    assert_eq!(rec.username, "octocat");
    assert_eq!(rec.password, "supersecretpassword");

    let pk = rec.passkey.as_ref().expect("passkey imported");
    assert_eq!(pk.rp_id, "github.com");
    assert_eq!(pk.rp_name.as_deref(), Some("GitHub"));
    assert_eq!(pk.user_name.as_deref(), Some("octocat@example.com"));
    assert_eq!(pk.user_display_name.as_deref(), Some("Octo Cat"));
    assert_eq!(pk.sign_count, 7);
    assert!(pk.discoverable);
    // Standard base64 comes out as canonical base64url…
    assert_eq!(pk.credential_id, URL_SAFE_NO_PAD.encode(credential_bytes));
    assert_ne!(pk.credential_id, STANDARD.encode(credential_bytes));
    assert_eq!(
        pk.user_id.as_deref(),
        Some(URL_SAFE_NO_PAD.encode(user_handle_bytes).as_str())
    );
    // …and the key round-trips to the raw scalar with a matching COSE.
    assert_eq!(pk.private_key, crate::vault::fido2::b64u_encode(&scalar));
    assert_eq!(
        pk.public_key_cose,
        crate::vault::fido2::b64u_encode(
            &crate::vault::fido2::cose_from_scalar(&scalar).expect("cose")
        )
    );
}

#[test]
fn test_bitwarden_json_unusable_passkey_key_keeps_login() {
    for (key_value, label) in [
        ("2.abc|still-encrypted", "encrypted blob"),
        ("not base64 !!", "invalid base64"),
    ] {
        let json = serde_json::json!({
            "encrypted": false,
            "items": [{
                "type": 1,
                "name": "Example",
                "login": {
                    "username": "ada",
                    "password": "pw",
                    "fido2Credentials": [{
                        "credentialId": "AQID",
                        "keyCurve": "P-256",
                        "keyValue": key_value,
                        "rpId": "example.com"
                    }]
                }
            }]
        })
        .to_string();

        let records = parse_bitwarden_json(json.as_bytes()).expect("parse");
        assert_eq!(records.len(), 1, "{label}");
        assert!(
            records[0].passkey.is_none(),
            "unusable key ({label}) must not produce a credential"
        );
        assert_eq!(records[0].password, "pw", "{label}");
    }
}

#[test]
fn test_bitwarden_json_non_p256_curve_is_skipped() {
    let scalar = [9u8; 32];
    let json = serde_json::json!({
        "encrypted": false,
        "items": [{
            "type": 1,
            "name": "Example",
            "login": {
                "username": "ada",
                "password": "pw",
                "fido2Credentials": [{
                    "credentialId": "AQID",
                    "keyCurve": "K-256",
                    "keyValue": crate::vault::fido2::b64u_encode(&scalar),
                    "rpId": "example.com"
                }]
            }
        }]
    })
    .to_string();

    let records = parse_bitwarden_json(json.as_bytes()).expect("parse");
    assert_eq!(records.len(), 1);
    assert!(records[0].passkey.is_none());
    assert_eq!(records[0].password, "pw");
}

// ── Bitwarden fidelity ──────────────────────────────────────────────────

#[test]
fn test_bitwarden_card_keeps_pin_and_numeric_expiry() {
    let json = br#"{
        "encrypted": false,
        "items": [{
            "type": 3,
            "name": "Team Visa",
            "card": {
                "cardholderName": "Ada Lovelace",
                "number": "4111111111111111",
                "expMonth": 12,
                "expYear": 2030,
                "code": "987",
                "brand": "Visa",
                "pin": "4321"
            }
        }]
    }"#;

    let records = parse_bitwarden_json(json).expect("bitwarden card parse failed");
    let card = records[0].card.as_ref().expect("card payload");
    assert_eq!(card.exp_month, Some(12));
    assert_eq!(card.exp_year, Some(2030));
    assert_eq!(card.pin, "4321");
    assert_eq!(card.brand.as_deref(), Some("Visa"));
}

#[test]
fn test_bitwarden_card_string_expiry_still_parses() {
    let json = br#"{
        "encrypted": false,
        "items": [{
            "type": 3,
            "name": "Card",
            "card": {"number": "4111", "expMonth": "3", "expYear": "2031"}
        }]
    }"#;
    let records = parse_bitwarden_json(json).expect("bitwarden card parse failed");
    let card = records[0].card.as_ref().expect("card payload");
    assert_eq!(card.exp_month, Some(3));
    assert_eq!(card.exp_year, Some(2031));
}

#[test]
fn test_bitwarden_identity_keeps_third_address_line_and_expiry_dates() {
    let json = br#"{
        "encrypted": false,
        "items": [{
            "type": 4,
            "name": "Ada Lovelace",
            "identity": {
                "firstName": "Ada",
                "lastName": "Lovelace",
                "address1": "1 Main St",
                "address2": "Apt 4",
                "address3": "Block C",
                "city": "London",
                "state": "Greater London",
                "postalCode": "N1 7GU",
                "country": "GB",
                "email": "ada@example.com",
                "phone": "555-0100",
                "passportNumber": "P1234567",
                "passportExpiryDate": "2030-01-31",
                "licenseNumber": "L9876",
                "licenseExpiryDate": "2029-12-31",
                "dateOfBirth": "1815-12-10"
            }
        }]
    }"#;

    let records = parse_bitwarden_json(json).expect("bitwarden identity parse failed");
    let id = records[0].identity.as_ref().expect("identity payload");
    assert_eq!(id.address_line3, "Block C");
    assert_eq!(id.extended_address, "Apt 4");
    assert_eq!(id.passport_expiry_date, "2030-01-31");
    assert_eq!(id.license_expiry_date, "2029-12-31");
    assert_eq!(id.date_of_birth, "1815-12-10");
}

#[test]
fn test_bitwarden_unknown_type_keeps_fields_without_json_blob() {
    let json = br#"{
        "encrypted": false,
        "items": [{
            "type": 9,
            "name": "Loyalty card",
            "notes": "keep this note",
            "favorite": true,
            "fields": [{"name": "tier", "value": "gold", "type": 0}],
            "license": {"licenseKey": "ABCD-1234", "productVersion": "2.0"}
        }]
    }"#;

    let records = parse_bitwarden_json(json).expect("bitwarden unknown type parse failed");
    let rec = &records[0];
    assert_eq!(rec.record_type, RecordType::SecureNote);
    assert_eq!(rec.notes.as_deref(), Some("keep this note"));
    assert_eq!(
        rec.secure_note.as_ref().map(|n| n.body.as_str()),
        Some("keep this note")
    );
    assert!(rec.favorite, "favorite flag lost on the fallback record");

    let field = |name: &str| {
        rec.custom_fields
            .iter()
            .find(|f| f.name == name)
            .unwrap_or_else(|| panic!("{name} missing from {:?}", rec.custom_fields))
    };
    assert!(matches!(field("tier").value, CustomFieldValue::Text(ref v) if v == "gold"));
    assert!(matches!(field("licenseKey").value, CustomFieldValue::Text(ref v) if v == "ABCD-1234"));
    assert!(matches!(field("productVersion").value, CustomFieldValue::Text(ref v) if v == "2.0"));

    // The old behaviour dumped the whole item into the note body.
    assert!(!rec.notes.as_deref().unwrap_or("").contains("\"type\": 9"));
    for value in custom_field_values(&records) {
        assert!(!value.trim_start().starts_with('{'), "raw JSON: {value:?}");
    }
}

#[test]
fn test_bitwarden_password_history_and_timestamps_are_imported() {
    let json = br#"{
        "encrypted": false,
        "items": [{
            "type": 1,
            "name": "Site",
            "creationDate": "2023-01-02T03:04:05.000Z",
            "revisionDate": "2024-02-03T04:05:06+02:00",
            "login": {"username": "ada", "password": "current"},
            "passwordHistory": [
                {"lastUsedDate": "2023-06-01T00:00:00Z", "password": "previous"},
                {"lastUsedDate": "broken", "password": "ancient"}
            ]
        }]
    }"#;

    let records = parse_bitwarden_json(json).expect("bitwarden history parse failed");
    let rec = &records[0];
    assert!(rec.created_at.is_some(), "creationDate dropped");
    assert!(rec.updated_at.is_some(), "revisionDate dropped");
    assert!(rec.created_at.unwrap() < rec.updated_at.unwrap());
    assert_eq!(rec.password_history.len(), 2);
    assert_eq!(rec.password_history[0].password, "previous");
    assert!(rec.password_history[0].changed_at > 1_680_000_000);
    assert_eq!(rec.password_history[1].changed_at, 0);
}

#[test]
fn test_bitwarden_ssh_item_without_key_material_becomes_a_note() {
    let json = br#"{
        "encrypted": false,
        "items": [{
            "type": 5,
            "name": "Broken SSH item",
            "notes": "exported without keys",
            "favorite": true
        }]
    }"#;
    let records = parse_bitwarden_json(json).expect("parse");
    assert_eq!(records[0].record_type, RecordType::SecureNote);
    assert!(records[0].ssh_key.is_none());
    assert!(records[0].secure_note.is_some());
    assert!(records[0].favorite, "favorite flag dropped by the fallback");
    assert_eq!(records[0].notes.as_deref(), Some("exported without keys"));
}
