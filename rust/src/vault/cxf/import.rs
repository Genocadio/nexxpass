//! CXF import: walking accounts and items into `ImportedRecord`s.

use super::*;

/// Parses a CXF 1.0 document into records for the import pipeline.
pub fn parse(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let text = std::str::from_utf8(payload).map_err(|e| format!("Invalid UTF-8: {e}"))?;
    let root: Json = serde_json::from_str(text).map_err(|e| format!("Invalid CXF JSON: {e}"))?;

    if let Some(major) = root.pointer("/version/major").and_then(Json::as_u64) {
        if major != 1 {
            return Err(format!(
                "This transfer uses Credential Exchange format {major}.x, which this \
                 version of NexxPass cannot read."
            ));
        }
    }
    let Some(accounts) = root.get("accounts").and_then(Json::as_array) else {
        return Err("The transferred document has no accounts list.".to_string());
    };

    let mut records = Vec::new();
    for account in accounts {
        let Some(items) = account.get("items").and_then(Json::as_array) else {
            continue;
        };
        for item in items {
            collect_item(item, &mut records);
        }
    }
    debug_eprintln!("[import] cxf produced {} records", records.len());
    Ok(records)
}

/// Emits the record(s) one CXF `Item` maps to.
pub(super) fn collect_item(item: &Json, out: &mut Vec<ImportedRecord>) {
    let Some(creds) = item.get("credentials").and_then(Json::as_array) else {
        return;
    };

    // ── classify the item's credential set (first of each kind wins) ──
    let mut basic_auths: Vec<&Json> = Vec::new();
    let mut passkey_cred: Option<&Json> = None;
    let mut totp_cred: Option<&Json> = None;
    let mut note_cred: Option<&Json> = None;
    let mut card_cred: Option<&Json> = None;
    let mut address_cred: Option<&Json> = None;
    let mut person_cred: Option<&Json> = None;
    let mut id_doc_cred: Option<&Json> = None;
    let mut passport_cred: Option<&Json> = None;
    let mut license_cred: Option<&Json> = None;

    for c in creds {
        match c.get("type").and_then(Json::as_str).unwrap_or("") {
            "basic-auth" => basic_auths.push(c),
            "passkey" => {
                passkey_cred.get_or_insert(c);
            }
            "totp" => {
                totp_cred.get_or_insert(c);
            }
            "note" => {
                note_cred.get_or_insert(c);
            }
            "credit-card" => {
                card_cred.get_or_insert(c);
            }
            "address" => {
                address_cred.get_or_insert(c);
            }
            "person-name" => {
                person_cred.get_or_insert(c);
            }
            "identity-document" => {
                id_doc_cred.get_or_insert(c);
            }
            "passport" => {
                passport_cred.get_or_insert(c);
            }
            "drivers-license" => {
                license_cred.get_or_insert(c);
            }
            other => debug_eprintln!("[import] cxf credential type ignored: {other}"),
        }
    }

    // ── parse each payload (failures are per-credential, never per-item) ──
    let passkey = passkey_cred.and_then(parse_passkey);
    let totp_value = totp_cred.and_then(parse_totp_value);
    let note_body = note_cred.and_then(|n| {
        n.get("content")
            .map(|c| field_value(Some(c)).unwrap_or_default())
    });
    let card = card_cred.and_then(parse_card).filter(|c| {
        let keep = !c.number.is_empty() || !c.cardholder_name.is_empty();
        if !keep {
            debug_eprintln!("[import] cxf credit-card skipped: no number or holder");
        }
        keep
    });
    let identity = parse_identity(
        address_cred,
        person_cred,
        id_doc_cred,
        passport_cred,
        license_cred,
    );

    // ── emit ──
    // The first record this item produces is where a co-located note lands;
    // if the item produced none, the note becomes a secure-note record.
    let first = out.len();

    for (i, ba) in basic_auths.iter().enumerate() {
        let username = field_value(ba.get("username")).unwrap_or_default();
        let password = field_value(ba.get("password")).unwrap_or_default();
        let fallback = if username.is_empty() {
            "Imported login"
        } else {
            username.as_str()
        };
        let mut rec = base_record(item, RecordType::Login, fallback);
        rec.username = username;
        rec.password = password;
        if i == 0 {
            rec.totp_secret = totp_value.clone();
            rec.passkey = passkey.clone();
        }
        out.push(rec);
    }

    if basic_auths.is_empty() {
        // Standalone passkey — mirror the record shape `register_passkey`
        // creates: the user name lives on the credential, not the record
        // root, and the record points at the RP's origin.
        if let Some(pk) = passkey.clone() {
            let fallback = pk
                .user_display_name
                .clone()
                .or_else(|| pk.user_name.clone())
                .unwrap_or_else(|| pk.rp_id.clone());
            let mut rec = base_record(item, RecordType::Passkey, &fallback);
            let origin = format!("https://{}", pk.rp_id);
            rec.url = Some(origin.clone());
            rec.uris = vec![RecordUri {
                uri: origin,
                match_mode: UriMatchMode::Domain,
                pattern: String::new(),
            }];
            rec.passkey = Some(pk);
            out.push(rec);
        }

        // Standalone TOTP — an authenticator key with no login around it.
        if let Some(value) = totp_value.clone() {
            let label = totp_cred.map(totp_label).unwrap_or_default();
            let (account, issuer) = match label {
                (Some(a), Some(i)) => (a, i),
                (Some(a), None) => (a, String::new()),
                (None, Some(i)) => (String::new(), i),
                (None, None) => (String::new(), String::new()),
            };
            let fallback = if !issuer.is_empty() {
                issuer.as_str()
            } else if !account.is_empty() {
                account.as_str()
            } else {
                "Authenticator"
            };
            let mut rec = base_record(item, RecordType::Authenticator, fallback);
            rec.username = account;
            rec.totp_secret = Some(value);
            out.push(rec);
        }
    }

    if let Some(body) = note_body.clone() {
        if out.len() == first {
            // The item was nothing but a note: it becomes a secure note.
            let mut rec = base_record(item, RecordType::SecureNote, "Note");
            rec.secure_note = Some(SecureNoteData {
                body,
                format: SecureNoteFormat::PlainText,
            });
            out.push(rec);
        }
        // Otherwise the body is attached as `notes` below, on the first
        // record this item produced.
    }

    if let Some(id) = identity.clone() {
        let fallback = if id.full_name.is_empty() {
            "Imported identity"
        } else {
            id.full_name.as_str()
        };
        let mut rec = base_record(item, RecordType::Identity, fallback);
        rec.identity = Some(id);
        if let Some(c) = card.clone() {
            rec.card = Some(c);
        }
        out.push(rec);
    } else if let Some(c) = card.clone() {
        let holder = c.cardholder_name.clone();
        let fallback = if holder.is_empty() {
            "Imported card"
        } else {
            holder.as_str()
        };
        let mut rec = base_record(item, RecordType::Card, fallback);
        rec.card = Some(c);
        out.push(rec);
    }

    // A note beside whatever this item produced belongs on that record; the
    // note-only case was handled above.
    if let (Some(body), true) = (note_body, out.len() > first) {
        out[first].notes = Some(body);
    }
}

/// Common metadata every record an item produces shares.
pub(super) fn base_record(
    item: &Json,
    record_type: RecordType,
    fallback_title: &str,
) -> ImportedRecord {
    let mut title = str_of(item, "title").unwrap_or_default();
    if title.is_empty() {
        title = fallback_title.to_string();
    }
    let tags: Vec<String> = item
        .get("tags")
        .and_then(Json::as_array)
        .map(|a| {
            a.iter()
                .filter_map(Json::as_str)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default();
    let urls = scope_urls(item);
    let url = urls.first().cloned();
    let mut uris: Vec<RecordUri> = urls
        .into_iter()
        .map(|u| RecordUri {
            uri: u,
            match_mode: UriMatchMode::Domain,
            pattern: String::new(),
        })
        .collect();
    uris.extend(scope_app_uris(item));
    ImportedRecord {
        title,
        tags,
        favorite: item
            .get("favorite")
            .and_then(Json::as_bool)
            .unwrap_or(false),
        created_at: item.get("creationAt").and_then(Json::as_i64),
        updated_at: item.get("modifiedAt").and_then(Json::as_i64),
        record_type,
        url,
        uris,
        ..Default::default()
    }
}

/// `scope.urls` — website associations of an item.
pub(super) fn scope_urls(item: &Json) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let Some(urls) = item.pointer("/scope/urls").and_then(Json::as_array) else {
        return out;
    };
    for u in urls.iter().filter_map(Json::as_str) {
        let u = u.trim();
        if !u.is_empty() && !out.iter().any(|x| x == u) {
            out.push(u.to_string());
        }
    }
    out
}

/// `scope.androidApps` — app associations, re-expressed in the
/// `androidapp://<bundleId>` URI form the vault scopes records with.
pub(super) fn scope_app_uris(item: &Json) -> Vec<RecordUri> {
    let Some(apps) = item.pointer("/scope/androidApps").and_then(Json::as_array) else {
        return Vec::new();
    };
    let mut out: Vec<RecordUri> = Vec::new();
    for app in apps {
        let Some(bundle) = str_of(app, "bundleId") else {
            continue;
        };
        let uri = format!("androidapp://{bundle}");
        if !out.iter().any(|r| r.uri == uri) {
            out.push(RecordUri {
                uri,
                match_mode: UriMatchMode::Domain,
                pattern: String::new(),
            });
        }
    }
    out
}

/// One `EditableField` — `{fieldType, value, …}` — as its string value.
/// Bare string values are accepted too, because exporters in the wild send
/// both. Deliberately no trimming: passwords may legitimately begin or end
/// with a space.
pub(super) fn field_value(v: Option<&Json>) -> Option<String> {
    let v = v?;
    let raw: &str = match v {
        Json::String(s) => s.as_str(),
        obj => obj.get("value")?.as_str()?,
    };
    if raw.is_empty() {
        None
    } else {
        Some(raw.to_string())
    }
}

pub(super) fn str_of(v: &Json, key: &str) -> Option<String> {
    v.get(key)
        .and_then(Json::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

pub(super) fn nonempty(s: String) -> Option<String> {
    if s.is_empty() {
        None
    } else {
        Some(s)
    }
}

/// Percent-encodes an `otpauth://` label part. `:` must go — it is the
/// issuer/account separator — while `@` stays, as every consumer (including
/// our own parser) accepts it raw.
pub(super) fn pct(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' | b'@' => {
                out.push(b as char)
            }
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}
