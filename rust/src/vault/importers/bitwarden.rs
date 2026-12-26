//! Bitwarden JSON exports, including passkeys.

use super::*;

pub(super) fn parse_bitwarden_json(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let text = std::str::from_utf8(payload).map_err(|e| format!("Invalid UTF-8: {e}"))?;
    let root: serde_json::Value =
        serde_json::from_str(text).map_err(|e| format!("Invalid JSON: {e}"))?;
    if root.get("encrypted").and_then(|v| v.as_bool()) == Some(true) {
        return Err(
            "Encrypted Bitwarden exports are not supported. Export unencrypted JSON and try again."
                .to_string(),
        );
    }

    let items = if let Some(arr) = root.get("items").and_then(|v| v.as_array()) {
        arr
    } else if let Some(arr) = root.as_array() {
        arr
    } else {
        return Err("Bitwarden JSON must contain an 'items' array".to_string());
    };

    let folder_names: HashMap<String, String> = root
        .get("folders")
        .and_then(|v| v.as_array())
        .map(|folders| {
            folders
                .iter()
                .filter_map(|folder| {
                    Some((
                        folder.get("id")?.as_str()?.to_string(),
                        folder.get("name")?.as_str()?.to_string(),
                    ))
                })
                .collect()
        })
        .unwrap_or_default();

    let mut out = Vec::new();
    for item in items {
        let item_start = out.len();
        let title = item
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or("Untitled")
            .trim()
            .to_string();
        let notes = item
            .get("notes")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string());
        let item_type = item.get("type").and_then(|v| v.as_u64()).unwrap_or(1);

        let favorite = item
            .get("favorite")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        let folder_name = item
            .get("folderId")
            .and_then(|v| v.as_str())
            .and_then(|id| folder_names.get(id))
            .cloned();
        let created_at = item
            .get("creationDate")
            .and_then(|v| v.as_str())
            .and_then(parse_rfc3339_unix);
        let updated_at = item
            .get("revisionDate")
            .and_then(|v| v.as_str())
            .and_then(parse_rfc3339_unix);
        let password_history = bitwarden_password_history(item);
        let item_fields = || {
            json_custom_fields(
                item.get("fields").unwrap_or(&serde_json::Value::Null),
                "bitwarden",
            )
        };

        match item_type {
            1 => {
                // Login
                let login = item.get("login");
                let custom_fields = item_fields();
                let username = login
                    .and_then(|l| l.get("username"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let password = login
                    .and_then(|l| l.get("password"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let totp = login
                    .and_then(|l| l.get("totp"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty());

                let mut uris = Vec::new();
                if let Some(uri_arr) = login.and_then(|l| l.get("uris")).and_then(|v| v.as_array())
                {
                    for u in uri_arr {
                        if let Some(uri_str) = u
                            .get("uri")
                            .and_then(|v| v.as_str())
                            .map(|s| s.trim())
                            .filter(|s| !s.is_empty())
                        {
                            let match_mode = match u.get("match").and_then(|v| v.as_u64()) {
                                Some(1) => UriMatchMode::Host,
                                Some(2) => UriMatchMode::StartsWith,
                                Some(3) => UriMatchMode::Exact,
                                Some(4) => UriMatchMode::Regex,
                                Some(5) => UriMatchMode::Never,
                                _ => UriMatchMode::Domain,
                            };
                            uris.push(RecordUri {
                                uri: uri_str.to_string(),
                                match_mode,
                                pattern: if match_mode == UriMatchMode::Regex {
                                    uri_str.to_string()
                                } else {
                                    String::new()
                                },
                            });
                        }
                    }
                }
                let primary_url = uris.first().map(|u| u.uri.clone());
                let passkey = login.and_then(bitwarden_passkey);

                out.push(ImportedRecord {
                    title,
                    username,
                    password,
                    url: primary_url,
                    notes,
                    totp_secret: totp,
                    tags: Vec::new(),
                    record_type: RecordType::Login,
                    card: None,
                    identity: None,
                    uris,
                    passkey,
                    custom_fields,
                    password_history: password_history.clone(),
                    ..Default::default()
                });
            }
            2 => {
                // Secure Note
                let body = notes.clone().unwrap_or_default();
                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes,
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::SecureNote,
                    card: None,
                    identity: None,
                    uris: Vec::new(),
                    secure_note: Some(SecureNoteData {
                        body,
                        format: SecureNoteFormat::PlainText,
                    }),
                    custom_fields: item_fields(),
                    ..Default::default()
                });
            }
            3 => {
                // Card
                let card = item.get("card");
                let cardholder_name = card
                    .and_then(|c| c.get("cardholderName"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let number = card
                    .and_then(|c| c.get("number"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                // Bitwarden writes these as strings, but hand-edited files and
                // some third-party exporters write numbers — accept both.
                let exp_month = card.and_then(|c| c.get("expMonth")).and_then(json_u32);
                let exp_year = card.and_then(|c| c.get("expYear")).and_then(json_u32);
                let code = card
                    .and_then(|c| c.get("code"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let brand = card
                    .and_then(|c| c.get("brand"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string());
                let pin = card
                    .and_then(|c| c.get("pin"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();

                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes,
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::Card,
                    card: Some(CardData {
                        cardholder_name,
                        number,
                        exp_month,
                        exp_year,
                        code,
                        brand,
                        pin,
                        valid_from_month: None,
                        valid_from_year: None,
                        card_type: String::new(),
                        billing_identity_uuid: None,
                        billing_address_line1: String::new(),
                        billing_address_line2: String::new(),
                        billing_city: String::new(),
                        billing_region: String::new(),
                        billing_postal_code: String::new(),
                        billing_country: String::new(),
                    }),
                    identity: None,
                    uris: Vec::new(),
                    custom_fields: item_fields(),
                    ..Default::default()
                });
            }
            4 => {
                // Identity
                let id = item.get("identity");
                let get = |keys: &[&str]| -> String {
                    keys.iter()
                        .find_map(|k| id.and_then(|i| i.get(*k)).and_then(|v| v.as_str()))
                        .unwrap_or("")
                        .to_string()
                };
                let first = get(&["firstName"]);
                let middle = get(&["middleName"]);
                let last = get(&["lastName"]);
                let prefix = get(&["title"]);
                let full_name = format!("{first} {middle} {last}")
                    .split_whitespace()
                    .collect::<Vec<_>>()
                    .join(" ");

                let street1 = get(&["address1"]);
                let street2 = get(&["address2"]);
                let street3 = get(&["address3"]);
                let city = get(&["city"]);
                let region = get(&["state"]);
                let postal_code = get(&["postalCode"]);
                let country = get(&["country"]);
                let company = get(&["company"]);
                let email = get(&["email"]);
                let phone = get(&["phone"]);
                let ssn = get(&["ssn"]);
                let passport_number = get(&["passportNumber"]);
                let passport_expiry = get(&["passportExpiryDate"]);
                let license_number = get(&["licenseNumber"]);
                let license_expiry = get(&["licenseExpiryDate"]);

                let emails = if email.is_empty() {
                    Vec::new()
                } else {
                    vec![email.clone()]
                };
                let phones = if phone.is_empty() {
                    Vec::new()
                } else {
                    vec![phone.clone()]
                };

                out.push(ImportedRecord {
                    title,
                    username: String::new(),
                    password: String::new(),
                    url: None,
                    notes,
                    totp_secret: None,
                    tags: Vec::new(),
                    record_type: RecordType::Identity,
                    card: None,
                    identity: Some(IdentityData {
                        email,
                        emails,
                        prefix,
                        full_name,
                        given_name: first,
                        middle_name: middle,
                        family_name: last,
                        street_address: street1,
                        extended_address: street2,
                        address_line3: street3,
                        full_address: String::new(),
                        locality: city,
                        region,
                        country,
                        postal_code,
                        phone,
                        phones,
                        company,
                        ssn,
                        passport_number,
                        license_number,
                        linked_card_uuid: None,
                        date_of_birth: get(&["dateOfBirth", "birthdate"]),
                        gender: get(&["gender"]),
                        pronouns: String::new(),
                        passport_issuing_country: String::new(),
                        passport_issuing_authority: String::new(),
                        passport_issue_date: String::new(),
                        passport_expiry_date: passport_expiry,
                        license_issuing_region: String::new(),
                        license_issue_date: String::new(),
                        license_expiry_date: license_expiry,
                        tax_id: String::new(),
                        emergency_contact_name: String::new(),
                        emergency_contact_relationship: String::new(),
                        emergency_contact_phone: String::new(),
                    }),
                    uris: Vec::new(),
                    custom_fields: item_fields(),
                    ..Default::default()
                });
            }
            5 => {
                let ssh = item.get("sshKey");
                if ssh.is_none() {
                    // A type-5 item without key material still has to survive.
                    push_as_note(&mut out, title, notes, item);
                } else {
                    out.push(ImportedRecord {
                        title,
                        notes,
                        record_type: RecordType::SshKey,
                        ssh_key: Some(SshKeyData {
                            private_key: ssh
                                .and_then(|v| v.get("privateKey"))
                                .and_then(|v| v.as_str())
                                .unwrap_or("")
                                .to_string(),
                            public_key: ssh
                                .and_then(|v| v.get("publicKey"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                            fingerprint: ssh
                                .and_then(|v| v.get("fingerprint"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                            key_type: ssh
                                .and_then(|v| v.get("keyType"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                            comment: ssh
                                .and_then(|v| v.get("comment"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                            passphrase: ssh
                                .and_then(|v| v.get("passphrase"))
                                .and_then(|v| v.as_str())
                                .map(str::to_string),
                        }),
                        custom_fields: item_fields(),
                        ..Default::default()
                    });
                }
            }
            // Item types this importer has no payload for (licenses,
            // anything a newer Bitwarden invents) arrive as a secure note
            // holding the item's own note plus every field it carried —
            // never the raw JSON blob this used to write into the note body.
            _ => push_as_note(&mut out, title, notes, item),
        }
        let record = &mut out[item_start];
        record.favorite = favorite;
        record.folder_name = folder_name.clone();
        if created_at.is_some() {
            record.created_at = created_at;
        }
        if updated_at.is_some() {
            record.updated_at = updated_at;
        }
        if record.password_history.is_empty() {
            record.password_history = password_history.clone();
        }
    }

    Ok(out)
}

/// `item.passwordHistory` — the previous passwords Bitwarden kept for a
/// login, dropped by the importer until now.
pub(super) fn bitwarden_password_history(item: &serde_json::Value) -> Vec<PasswordHistoryEntry> {
    let Some(entries) = item.get("passwordHistory").and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    entries
        .iter()
        .filter_map(|entry| {
            let password = entry.get("password").and_then(|v| v.as_str())?;
            if password.is_empty() {
                return None;
            }
            let changed_at = entry
                .get("lastUsedDate")
                .and_then(|v| v.as_str())
                .and_then(parse_rfc3339_unix)
                .unwrap_or(0);
            Some(PasswordHistoryEntry {
                password: password.to_string(),
                changed_at,
            })
        })
        .collect()
}

/// Bitwarden files passkeys under `login.fido2Credentials` (plaintext JSON
/// exports — encrypted exports are rejected up front). Only the first
/// credential is taken: Bitwarden allows one passkey per login, and a
/// credential whose key material cannot be represented (wrong curve, still
/// encrypted) is skipped so the login itself still imports.
pub(super) fn bitwarden_passkey(login: &serde_json::Value) -> Option<PasskeyData> {
    let creds = login.get("fido2Credentials")?.as_array()?;
    let c = creds.first()?;
    let rp_id = crate::vault::fido2::canonical_rp_id(c.get("rpId")?.as_str()?);
    let credential_id = c.get("credentialId")?.as_str()?;

    let curve = c
        .get("keyCurve")
        .and_then(|v| v.as_str())
        .unwrap_or("P-256");
    if !curve.eq_ignore_ascii_case("P-256") {
        debug_eprintln!("[import] bitwarden passkey skipped: unsupported curve {curve}");
        return None;
    }
    let key_encoded = c
        .get("keyValue")
        .or_else(|| c.get("encryptedPrivateKey"))
        .and_then(|v| v.as_str())?;
    let scalar = match crate::vault::fido2::import_p256_scalar(key_encoded) {
        Ok(s) => s,
        Err(e) => {
            debug_eprintln!("[import] bitwarden passkey skipped: {e}");
            return None;
        }
    };
    let cose = match crate::vault::fido2::cose_from_scalar(&scalar) {
        Ok(c) => c,
        Err(e) => {
            debug_eprintln!("[import] bitwarden passkey skipped: {e}");
            return None;
        }
    };

    let sign_count = c
        .get("counter")
        .and_then(|v| v.as_str())
        .and_then(|s| s.parse::<i64>().ok())
        .or_else(|| c.get("counter").and_then(|v| v.as_i64()))
        .unwrap_or(0);
    let discoverable = match c.get("discoverable") {
        Some(serde_json::Value::Bool(b)) => *b,
        Some(serde_json::Value::String(s)) => s.eq_ignore_ascii_case("true"),
        _ => false,
    };

    Some(PasskeyData {
        credential_id: normalize_b64_to_b64u(credential_id),
        rp_id,
        rp_name: str_opt(c, "rpName"),
        user_id: c
            .get("userHandle")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(normalize_b64_to_b64u),
        user_name: str_opt(c, "userName"),
        user_display_name: str_opt(c, "userDisplayName"),
        private_key: crate::vault::fido2::b64u_encode(&scalar),
        public_key_cose: crate::vault::fido2::b64u_encode(&cose),
        sign_count,
        discoverable,
        transports: vec!["internal".to_string()],
        // This format carries no PRF secrets; PRF stays off for the passkey.
        prf_cred_with_uv: None,
        prf_cred_without_uv: None,
    })
}

/// Re-expresses an id exported as standard base64 (Bitwarden, CXF producers
/// that stray from the spec) into the canonical base64url the vault stores —
/// both alphabets decode to the same bytes, but every consumer compares the
/// encoded form. Anything that is not base64 in either alphabet passes
/// through untouched.
pub(crate) fn normalize_b64_to_b64u(raw: &str) -> String {
    use base64::engine::general_purpose::STANDARD_NO_PAD;
    use base64::Engine as _;
    let t = raw.trim();
    let out = if let Ok(bytes) = crate::vault::fido2::b64u_decode(t) {
        crate::vault::fido2::b64u_encode(&bytes)
    } else {
        match STANDARD_NO_PAD.decode(t.trim_end_matches('=')) {
            Ok(bytes) => crate::vault::fido2::b64u_encode(&bytes),
            Err(_) => t.to_string(),
        }
    };
    if out != t {
        // Trace: a stored id that only matches after normalization points at
        // the export side of a credential-id mismatch (see docs/status.md).
        debug_eprintln!("[import] credential id normalized: {t} -> {out}");
    }
    out
}

// ── Chrome & Universal CSV ──────────────────────────────────────────────────
