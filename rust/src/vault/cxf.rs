//! FIDO Credential Exchange Format (CXF 1.0) — the document Android's
//! Credentials Transfer APIs (`androidx.credentials:providerevents`) move
//! between credential providers, and the payload format of the FIDO
//! Credential Exchange Protocol.
//!
//! Spec: https://fidoalliance.org/specs/cx/cxf-v1.0-ps-20250814.html
//!
//! Both roles of a transfer live in this module:
//!
//!  * **Importer** — [`parse`] turns the exporter's CXF document (the string
//!    `ProviderEventsManager.importCredentials` hands back, or a file a user
//!    picked) into the same [`ImportedRecord`]s the file parsers produce, so
//!    the scan → folder choice → conflict review → apply pipeline runs
//!    unchanged.
//!  * **Exporter** — [`build`] serializes unlocked-vault records into a CXF
//!    document for the export activity to return to the OS.
//!
//! Credential types mapped 1:1 in both directions: `basic-auth`, `passkey`,
//! `totp`, `note`, `credit-card`, `address`, `person-name`,
//! `identity-document`, `passport`, `drivers-license`. Types with no CXF
//! counterpart here (SSH keys, Wi-Fi, databases, API credentials) are left
//! out of a transfer rather than half-carried — see `docs/credential-transfer.md`.
//!
//! Composition rules, both directions:
//!
//!  * An item's `credentials` array is a set. A `basic-auth` with a
//!    co-located `passkey` and `totp` folds into one login record; a note
//!    sitting beside any credential attaches to the record that item
//!    produced (its `notes` field); credentials that are unrelated
//!    (a login and an address in one item) split into separate records —
//!    the freedom CXF §3.3 gives importers.
//!  * A note *by itself* is a secure-note record, and vice versa.
//!
//! Spec rules the code follows:
//!
//!  * §2.1.1 — unknown credential types and field types are ignored, never
//!    fatal to the document.
//!  * §3.3.12 — passkey `key` is base64url(PKCS#8 DER): imported through
//!    [`import_p256_scalar`], re-wrapped from our raw scalar by
//!    [`pkcs8_from_scalar`]. A passkey's `CredentialScope` does not apply,
//!    so passkey-only items are exported without one.
//!  * CXF carries no signature counter, so imported passkeys start at 0 —
//!    the counter only ever increases from there.
//!
//! Deliberate field-level loss (the NexxPass JSON export carries these):
//! an identity's `email`/`company`/`gender` and non-passport dates have no
//! CXF home; a card's physical/virtual designation shares `cardType` with
//! the brand, so the brand wins; a `SecureNote`'s auxiliary `notes` field
//! yields to its body; custom fields, security questions and password
//! history are not part of a CXF transfer.

use serde_json::{json, Map, Value as Json};

use crate::vault::fido2::{b64u_encode, cose_from_scalar, import_p256_scalar, pkcs8_from_scalar};
use crate::vault::importers::{normalize_b64_to_b64u, ImportedRecord};
use crate::vault::records::{
    CardData, IdentityData, PasskeyData, RecordPlaintext, RecordType, RecordUri, SecureNoteData,
    SecureNoteFormat, UriMatchMode,
};
use crate::vault::totp;

macro_rules! debug_eprintln {
    ($($arg:tt)*) => {
        if cfg!(debug_assertions) {
            eprintln!($($arg)*);
        }
    };
}

/// `exporterRpId` stamped on exports — the package id in rpId shape.
pub const EXPORTER_RP_ID: &str = "com.nexxserve.nexxpass";
/// `exporterDisplayName` stamped on exports.
pub const EXPORTER_DISPLAY_NAME: &str = "NexxPass";

// ── Detection ───────────────────────────────────────────────────────────────

/// True when `v` carries the CXF header shape.
///
/// Runs *before* the 1Password JSON test in `detect_format`: both documents
/// have a top-level `accounts` array, but only CXF also has `exporterRpId`
/// and a `version` object.
pub fn looks_like_cxf(v: &Json) -> bool {
    v.get("exporterRpId").and_then(Json::as_str).is_some()
        && v.get("accounts").and_then(Json::as_array).is_some()
        && v.pointer("/version/major").is_some()
}

// ── Import ──────────────────────────────────────────────────────────────────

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
fn collect_item(item: &Json, out: &mut Vec<ImportedRecord>) {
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
fn base_record(item: &Json, record_type: RecordType, fallback_title: &str) -> ImportedRecord {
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
fn scope_urls(item: &Json) -> Vec<String> {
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
fn scope_app_uris(item: &Json) -> Vec<RecordUri> {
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
fn field_value(v: Option<&Json>) -> Option<String> {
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

fn str_of(v: &Json, key: &str) -> Option<String> {
    v.get(key)
        .and_then(Json::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

/// Parses a passkey credential; `None` (with a debug line) when the key
/// material cannot be represented, so the rest of the item still imports.
fn parse_passkey(cred: &Json) -> Option<PasskeyData> {
    // Diagnostics: an exporter that nests or renames these fields would
    // otherwise skip silently, leaving the vault holding passkeys that
    // predate the import. Log the raw wire values so an import review can
    // compare them against what the RP later sends in allowCredentials.
    let credential_id = match str_of(cred, "credentialId") {
        Some(v) => v,
        None => {
            debug_eprintln!(
                "[import] cxf passkey skipped: no credentialId (keys: {:?})",
                cred.as_object().map(|o| o.keys().collect::<Vec<_>>())
            );
            return None;
        }
    };
    let rp_id = match str_of(cred, "rpId") {
        Some(v) => crate::vault::fido2::canonical_rp_id(&v),
        None => {
            debug_eprintln!("[import] cxf passkey skipped: no rpId");
            return None;
        }
    };
    let key = match str_of(cred, "key") {
        Some(v) => v,
        None => {
            debug_eprintln!("[import] cxf passkey skipped: no key (rpId={rp_id})");
            return None;
        }
    };
    let scalar = match import_p256_scalar(&key) {
        Ok(s) => s,
        Err(e) => {
            debug_eprintln!("[import] cxf passkey skipped: {e}");
            return None;
        }
    };
    let cose = match cose_from_scalar(&scalar) {
        Ok(c) => c,
        Err(e) => {
            debug_eprintln!("[import] cxf passkey skipped: {e}");
            return None;
        }
    };
    let stored_id = normalize_b64_to_b64u(&credential_id);
    debug_eprintln!(
        "[import] cxf passkey rpId={rp_id} rawId={credential_id} storedId={stored_id}{}",
        if stored_id == credential_id {
            ""
        } else {
            " (normalized)"
        }
    );
    Some(PasskeyData {
        credential_id: stored_id,
        rp_id,
        // CXF has no rp name field; the item title usually carries it and
        // displays instead.
        rp_name: None,
        user_id: str_of(cred, "userHandle").map(|s| normalize_b64_to_b64u(&s)),
        // CXF exporters normally write these as strings, but some transfer
        // providers wrap identity fields in EditableField objects. Read both
        // forms so imported passkeys retain the account identity in NexxPass.
        user_name: field_value(cred.get("username")),
        user_display_name: field_value(cred.get("userDisplayName")),
        private_key: b64u_encode(&scalar),
        public_key_cose: b64u_encode(&cose),
        sign_count: 0,
        discoverable: true,
        transports: vec!["internal".to_string()],
        prf_cred_with_uv: hmac_cred(cred, "credWithUV"),
        prf_cred_without_uv: hmac_cred(cred, "credWithoutUV"),
    })
}

/// One `fido2Extensions.hmacCredentials` secret (the PRF / hmac-secret
/// pair, CXF §3.3), normalized to base64url. Only HMAC-SHA256 with a 32-byte
/// secret is what NexxPass evaluates; anything else is left behind rather
/// than kept as a secret that would give a site different keys.
fn hmac_cred(cred: &Json, slot: &str) -> Option<String> {
    let hmac = cred.get("fido2Extensions")?.get("hmacCredentials")?;
    let algorithm = str_of(hmac, "algorithm").unwrap_or_else(|| "hmac-sha256".into());
    if !algorithm.eq_ignore_ascii_case("hmac-sha256") {
        debug_eprintln!("[import] cxf passkey hmac {algorithm} not supported; PRF dropped");
        return None;
    }
    let value = normalize_b64_to_b64u(&str_of(hmac, slot)?);
    match crate::vault::fido2::b64u_decode(&value) {
        Ok(bytes) if bytes.len() == crate::vault::fido2::PRF_SECRET_LEN => Some(value),
        _ => {
            debug_eprintln!("[import] cxf passkey {slot} is not a 32-byte secret; PRF dropped");
            None
        }
    }
}

/// The stored authenticator for a TOTP credential: a bare base32 key when
/// everything is default, otherwise an `otpauth://` URI that preserves the
/// parameters and label. Returns `None` when §3.3.16 says to ignore the
/// credential (undecodable secret, unknown algorithm).
fn parse_totp_value(cred: &Json) -> Option<String> {
    let secret = field_value(cred.get("secret"))?;
    if totp::decode_base32(&secret).is_err() {
        debug_eprintln!("[import] cxf totp skipped: secret is not base32");
        return None;
    }
    let period = cred
        .get("period")
        .and_then(Json::as_u64)
        .unwrap_or(u64::from(totp::DEFAULT_PERIOD));
    let digits = cred.get("digits").and_then(Json::as_u64).unwrap_or(6);
    let algorithm = cred
        .get("algorithm")
        .and_then(Json::as_str)
        .unwrap_or("sha1")
        .to_ascii_lowercase();
    if !matches!(algorithm.as_str(), "sha1" | "sha256" | "sha512") {
        debug_eprintln!("[import] cxf totp skipped: unknown algorithm {algorithm}");
        return None;
    }
    // Keep the stored value valid for our own parser: clamp anything the
    // exporter mangled rather than persisting a URI `parse_stored` rejects.
    let period = if (1..=u64::from(totp::MAX_PERIOD)).contains(&period) {
        period as u32
    } else {
        totp::DEFAULT_PERIOD
    };
    let digits = if (6..=8).contains(&digits) {
        digits as u8
    } else {
        totp::DEFAULT_DIGITS
    };
    // Issuer and account are EditableFields on the wire (plain strings
    // tolerated); `secret` is a plain tstr, read permissively all the same.
    let issuer = field_value(cred.get("issuer")).unwrap_or_default();
    let account = field_value(cred.get("username")).unwrap_or_default();

    if period == totp::DEFAULT_PERIOD
        && digits == totp::DEFAULT_DIGITS
        && algorithm == "sha1"
        && issuer.is_empty()
        && account.is_empty()
    {
        return Some(secret);
    }

    // `Issuer:account`, percent-encoded. With no account the colon still
    // goes in — otherwise every parser (ours included) reads the issuer as
    // the account name. The `issuer` query parameter follows Google's Key
    // Uri Format and carries the same value.
    let label = match (issuer.is_empty(), account.is_empty()) {
        (false, false) => format!("{}:{}", pct(&issuer), pct(&account)),
        (false, true) => format!("{}:", pct(&issuer)),
        (true, false) => pct(&account),
        (true, true) => String::new(),
    };
    let mut query = format!("secret={secret}");
    if period != totp::DEFAULT_PERIOD {
        query.push_str(&format!("&period={period}"));
    }
    if digits != totp::DEFAULT_DIGITS {
        query.push_str(&format!("&digits={digits}"));
    }
    if algorithm != "sha1" {
        query.push_str(&format!("&algorithm={}", algorithm.to_uppercase()));
    }
    if !issuer.is_empty() {
        query.push_str(&format!("&issuer={}", pct(&issuer)));
    }
    Some(format!("otpauth://totp/{label}?{query}"))
}

/// `(account, issuer)` a TOTP credential labels itself with — from the
/// credential fields, falling back to an `otpauth://`-shaped secret's own
/// label parts.
fn totp_label(cred: &Json) -> (Option<String>, Option<String>) {
    let account = field_value(cred.get("username"));
    let issuer = field_value(cred.get("issuer"));
    if account.is_some() || issuer.is_some() {
        return (account, issuer);
    }
    let parsed = field_value(cred.get("secret"))
        .and_then(|s| totp::parse_stored(&s).ok())
        .map(|p| (nonempty(p.account), nonempty(p.issuer)));
    parsed.unwrap_or((None, None))
}

fn nonempty(s: String) -> Option<String> {
    if s.is_empty() {
        None
    } else {
        Some(s)
    }
}

/// Percent-encodes an `otpauth://` label part. `:` must go — it is the
/// issuer/account separator — while `@` stays, as every consumer (including
/// our own parser) accepts it raw.
fn pct(s: &str) -> String {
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

fn parse_card(c: &Json) -> Option<CardData> {
    let (exp_month, exp_year) = field_value(c.get("expiryDate"))
        .map(|s| parse_year_month(&s))
        .unwrap_or_default();
    let (valid_from_month, valid_from_year) = field_value(c.get("validFrom"))
        .map(|s| parse_year_month(&s))
        .unwrap_or_default();
    // `CardData` zeroizes on drop, so it is built by mutation — functional
    // record update would move fields out of a `Drop` value.
    let mut card = CardData::default();
    card.cardholder_name = field_value(c.get("fullName")).unwrap_or_default();
    card.number = field_value(c.get("number")).unwrap_or_default();
    card.exp_month = exp_month;
    card.exp_year = exp_year;
    card.code = field_value(c.get("verificationNumber")).unwrap_or_default();
    card.brand = field_value(c.get("cardType"));
    card.pin = field_value(c.get("pin")).unwrap_or_default();
    card.valid_from_month = valid_from_month;
    card.valid_from_year = valid_from_year;
    Some(card)
}

/// `year-month`: the spec's `YYYY-MM`, tolerated alongside `MM/YYYY`.
fn parse_year_month(s: &str) -> (Option<u32>, Option<u32>) {
    if let Some((y, m)) = s.split_once('-') {
        if let (Ok(y), Ok(m)) = (y.trim().parse::<u32>(), m.trim().parse::<u32>()) {
            return (Some(m), Some(y));
        }
    }
    if let Some((m, y)) = s.split_once('/') {
        if let (Ok(m), Ok(y)) = (m.trim().parse::<u32>(), y.trim().parse::<u32>()) {
            return (Some(m), Some(y));
        }
    }
    (None, None)
}

#[allow(clippy::too_many_arguments)]
fn parse_identity(
    address: Option<&Json>,
    person: Option<&Json>,
    id_doc: Option<&Json>,
    passport: Option<&Json>,
    license: Option<&Json>,
) -> Option<IdentityData> {
    if address.is_none()
        && person.is_none()
        && id_doc.is_none()
        && passport.is_none()
        && license.is_none()
    {
        return None;
    }
    let mut id = IdentityData::default();
    if let Some(a) = address {
        if let Some(street) = field_value(a.get("streetAddress")) {
            // Export joins the lines with `\n`; split only once so an
            // apartment line survives as `extended_address`.
            let mut lines = street.splitn(2, '\n');
            id.street_address = lines.next().unwrap_or_default().to_string();
            id.extended_address = lines.next().unwrap_or_default().to_string();
        }
        id.postal_code = field_value(a.get("postalCode")).unwrap_or_default();
        id.locality = field_value(a.get("city")).unwrap_or_default();
        id.region = field_value(a.get("territory")).unwrap_or_default();
        id.country = field_value(a.get("country")).unwrap_or_default();
        id.phone = field_value(a.get("tel")).unwrap_or_default();
    }
    if let Some(p) = person {
        id.prefix = field_value(p.get("title")).unwrap_or_default();
        id.given_name = field_value(p.get("given")).unwrap_or_default();
        id.family_name = field_value(p.get("surname")).unwrap_or_default();
        id.full_name = field_value(p.get("fullName")).unwrap_or_default();
        if id.full_name.is_empty() {
            id.full_name = join_nonempty(&[id.given_name.as_str(), id.family_name.as_str()], " ");
        }
    }
    if let Some(d) = id_doc {
        id.ssn = field_value(d.get("identificationNumber"))
            .or_else(|| field_value(d.get("documentNumber")))
            .unwrap_or_default();
        id.date_of_birth = field_value(d.get("birthDate")).unwrap_or_default();
    }
    if let Some(p) = passport {
        id.passport_number = field_value(p.get("passportNumber")).unwrap_or_default();
        id.passport_issuing_country = field_value(p.get("issuingCountry")).unwrap_or_default();
        id.passport_issue_date = field_value(p.get("issueDate")).unwrap_or_default();
        id.passport_expiry_date = field_value(p.get("expiryDate")).unwrap_or_default();
        id.passport_issuing_authority = field_value(p.get("issuingAuthority")).unwrap_or_default();
    }
    if let Some(l) = license {
        id.license_number = field_value(l.get("licenseNumber")).unwrap_or_default();
        id.license_issuing_region = field_value(l.get("territory")).unwrap_or_default();
        id.license_issue_date = field_value(l.get("issueDate")).unwrap_or_default();
        id.license_expiry_date = field_value(l.get("expiryDate")).unwrap_or_default();
    }
    Some(id)
}

// ── Export ──────────────────────────────────────────────────────────────────

/// Serializes vault records into a CXF 1.0 document.
///
/// `records` should already exclude trash. Record types CXF cannot express
/// here (SSH keys, Wi-Fi, databases, API credentials) produce no item, so a
/// transfer never fails because of one.
pub fn build(records: &[RecordPlaintext], now: i64) -> Result<String, String> {
    let mut items = Vec::new();
    for pt in records {
        if pt.trashed_at.is_some() {
            continue;
        }
        match item_for_record(pt) {
            Some(item) => items.push(item),
            None => debug_eprintln!(
                "[export] cxf skips {:?} (type {:?})",
                pt.title,
                pt.record_type
            ),
        }
    }

    // Stable ids: §3.1 says identifiers SHOULD be the same across exports of
    // the same data, so item ids derive from the record uuid and the account
    // id from the exporter id alone.
    let account_id =
        b64u_encode(&blake3::hash(format!("cxf|{EXPORTER_RP_ID}").as_bytes()).as_bytes()[..16]);
    let doc = json!({
        "version": { "major": 1u64, "minor": 0u64 },
        "exporterRpId": EXPORTER_RP_ID,
        "exporterDisplayName": EXPORTER_DISPLAY_NAME,
        "timestamp": now.max(0),
        "accounts": [{
            "id": account_id,
            "username": "",
            "email": "",
            "collections": [],
            "items": items,
        }],
    });
    serde_json::to_string(&doc).map_err(|e| format!("CXF serialization error: {e}"))
}

fn item_for_record(pt: &RecordPlaintext) -> Option<Json> {
    let mut creds: Vec<Json> = Vec::new();
    // §3.3.12: a passkey's CredentialScope does not apply, so items holding
    // nothing else carry no scope (the spec's own example does the same).
    let mut scope_applies = true;

    match pt.record_type {
        RecordType::Login | RecordType::Authenticator => {
            let login = pt.login.as_ref()?;
            let mut basic = Map::new();
            basic.insert("type".into(), json!("basic-auth"));
            put_field(&mut basic, "username", "string", &login.username);
            put_field(&mut basic, "password", "concealed-string", &login.password);
            if basic.len() > 1 {
                creds.push(Json::Object(basic));
            }
            if let Some(stored) = login.totp.as_deref() {
                if let Some(c) = totp_cred(stored, &login.username) {
                    creds.push(c);
                } else {
                    debug_eprintln!(
                        "[export] cxf drops unusable authenticator on {:?}",
                        pt.title
                    );
                }
            }
            if let Some(pk) = pt.passkey.as_ref() {
                if let Some(c) = passkey_cred(pk) {
                    creds.push(c);
                }
            }
        }
        RecordType::Passkey => {
            creds.push(passkey_cred(pt.passkey.as_ref()?)?);
            scope_applies = false;
        }
        RecordType::SecureNote => {
            let note = pt.secure_note.as_ref()?;
            creds.push(json!({
                "type": "note",
                "content": edit("string", &note.body),
            }));
        }
        RecordType::Card => {
            creds.push(card_cred(pt.card.as_ref()?)?);
        }
        RecordType::Identity => {
            let id = pt.identity.as_ref()?;
            creds.extend(identity_creds(id));
            if let Some(card) = pt.card.as_ref().and_then(card_cred) {
                creds.push(card);
            }
        }
        // SSH keys, Wi-Fi, databases and API credentials have no CXF
        // counterpart in this implementation; see the module docs.
        _ => return None,
    }

    // A record's own `notes` travel as a co-located note credential, which
    // `collect_item` folds back into `notes` on import. On a secure note
    // the body already uses that credential, so the auxiliary field goes.
    if matches!(pt.record_type, RecordType::SecureNote) {
        if pt.notes.as_deref().is_some_and(|n| !n.is_empty()) {
            debug_eprintln!(
                "[export] cxf drops auxiliary notes on secure note {:?}",
                pt.title
            );
        }
    } else if let Some(notes) = pt.notes.as_deref().filter(|n| !n.is_empty()) {
        creds.push(json!({ "type": "note", "content": edit("string", notes) }));
    }

    if creds.is_empty() {
        return None;
    }

    let mut item = Map::new();
    item.insert("id".into(), Json::String(record_item_id(pt)));
    item.insert("creationAt".into(), json!(pt.created_at.max(0)));
    item.insert("modifiedAt".into(), json!(pt.updated_at.max(0)));
    item.insert("title".into(), Json::String(pt.title.clone()));
    if scope_applies {
        if let Some(scope) = scope_for(pt) {
            item.insert("scope".into(), scope);
        }
    }
    item.insert("credentials".into(), Json::Array(creds));
    if !pt.tags.is_empty() {
        item.insert("tags".into(), json!(pt.tags));
    }
    if pt.favorite {
        item.insert("favorite".into(), Json::Bool(true));
    }
    Some(Json::Object(item))
}

fn record_item_id(pt: &RecordPlaintext) -> String {
    match uuid::Uuid::parse_str(&pt.uuid) {
        Ok(u) => b64u_encode(u.as_bytes()),
        Err(_) => b64u_encode(&blake3::hash(pt.uuid.as_bytes()).as_bytes()[..16]),
    }
}

/// The item's `scope`: every website and Android app association the record
/// carries, de-duplicated, `None` when there are none (the member is
/// optional) and regex-scoped entries skipped — a pattern is not a URI.
fn scope_for(pt: &RecordPlaintext) -> Option<Json> {
    let legacy = pt
        .url
        .as_deref()
        .filter(|u| !u.is_empty())
        .map(|u| RecordUri {
            uri: u.to_string(),
            match_mode: UriMatchMode::Domain,
            pattern: String::new(),
        });
    let mut urls: Vec<String> = Vec::new();
    let mut apps: Vec<String> = Vec::new();
    {
        // Scoped so the closure's borrows end before `urls`/`apps` are read.
        let mut take = |u: &RecordUri| {
            if u.match_mode == UriMatchMode::Regex {
                return;
            }
            if let Some(bundle) = u.uri.strip_prefix("androidapp://") {
                if !bundle.is_empty() && !apps.iter().any(|a| a == bundle) {
                    apps.push(bundle.to_string());
                }
            } else if !u.uri.is_empty() && !urls.contains(&u.uri) {
                urls.push(u.uri.clone());
            }
        };
        if let Some(u) = legacy.as_ref() {
            take(u);
        }
        if let Some(login) = pt.login.as_ref() {
            for u in &login.uris {
                take(u);
            }
        }
        for u in &pt.uris {
            take(u);
        }
    }
    if urls.is_empty() && apps.is_empty() {
        return None;
    }
    Some(json!({
        "urls": urls,
        "androidApps": apps.iter().map(|b| json!({ "bundleId": b })).collect::<Vec<_>>(),
    }))
}

fn edit(field_type: &str, value: &str) -> Json {
    json!({ "fieldType": field_type, "value": value })
}

fn edit_opt(field_type: &str, value: &str) -> Option<Json> {
    if value.is_empty() {
        None
    } else {
        Some(edit(field_type, value))
    }
}

fn put_field(m: &mut Map<String, Json>, key: &str, field_type: &str, value: &str) {
    if let Some(f) = edit_opt(field_type, value) {
        m.insert(key.to_string(), f);
    }
}

#[cfg(test)]
pub(crate) fn passkey_cred_for_test(pk: &PasskeyData) -> Option<Json> {
    passkey_cred(pk)
}

#[cfg(test)]
pub(crate) fn parse_passkey_for_test(cred: &Json) -> Option<PasskeyData> {
    parse_passkey(cred)
}

fn passkey_cred(pk: &PasskeyData) -> Option<Json> {
    let scalar = match import_p256_scalar(&pk.private_key) {
        Ok(s) => s,
        Err(e) => {
            debug_eprintln!("[export] cxf passkey dropped for {:?}: {e}", pk.rp_id);
            return None;
        }
    };
    let pkcs8 = match pkcs8_from_scalar(&scalar) {
        Ok(b) => b,
        Err(e) => {
            debug_eprintln!("[export] cxf passkey dropped for {:?}: {e}", pk.rp_id);
            return None;
        }
    };
    let user_name = pk.user_name.clone().unwrap_or_default();
    let display = pk
        .user_display_name
        .clone()
        .or_else(|| pk.user_name.clone())
        .unwrap_or_default();
    let mut cred = json!({
        "type": "passkey",
        "credentialId": pk.credential_id,
        "rpId": pk.rp_id,
        "username": user_name,
        "userDisplayName": display,
        "userHandle": pk.user_id.clone().unwrap_or_default(),
        "key": b64u_encode(&pkcs8),
    });
    // The PRF secrets, so the new manager derives the same keys for sites
    // that encrypt with this passkey. Both slots or neither.
    if let (Some(with_uv), Some(without_uv)) = (&pk.prf_cred_with_uv, &pk.prf_cred_without_uv) {
        cred["fido2Extensions"] = json!({
            "hmacCredentials": {
                "algorithm": "hmac-sha256",
                "credWithUV": with_uv,
                "credWithoutUV": without_uv,
            }
        });
    }
    Some(cred)
}

/// A stored authenticator (`bare base32` or `otpauth://`) as a CXF TOTP
/// credential. `login_username` fills the account slot when the stored
/// value carries no label of its own.
fn totp_cred(stored: &str, login_username: &str) -> Option<Json> {
    let parsed = match totp::parse_stored(stored) {
        Ok(p) => p,
        Err(e) => {
            debug_eprintln!("[export] cxf totp dropped: {e}");
            return None;
        }
    };
    let mut m = Map::new();
    m.insert("type".into(), json!("totp"));
    m.insert("secret".into(), json!(base32_encode(&parsed.params.secret)));
    m.insert("period".into(), json!(parsed.params.period));
    m.insert("digits".into(), json!(parsed.params.digits));
    m.insert(
        "algorithm".into(),
        json!(parsed.params.algorithm.as_str().to_ascii_lowercase()),
    );
    let account = if parsed.account.is_empty() {
        login_username
    } else {
        parsed.account.as_str()
    };
    put_field(&mut m, "username", "string", account);
    put_field(&mut m, "issuer", "string", &parsed.issuer);
    Some(Json::Object(m))
}

fn card_cred(c: &CardData) -> Option<Json> {
    let mut m = Map::new();
    m.insert("type".into(), json!("credit-card"));
    put_field(&mut m, "number", "concealed-string", &c.number);
    put_field(&mut m, "fullName", "string", &c.cardholder_name);
    put_field(
        &mut m,
        "cardType",
        "string",
        c.brand.as_deref().unwrap_or(""),
    );
    put_field(&mut m, "verificationNumber", "concealed-string", &c.code);
    put_field(&mut m, "pin", "concealed-string", &c.pin);
    if let Some(v) = year_month(c.exp_year, c.exp_month) {
        put_field(&mut m, "expiryDate", "year-month", &v);
    }
    if let Some(v) = year_month(c.valid_from_year, c.valid_from_month) {
        put_field(&mut m, "validFrom", "year-month", &v);
    }
    if m.len() == 1 {
        return None;
    }
    Some(Json::Object(m))
}

fn year_month(year: Option<u32>, month: Option<u32>) -> Option<String> {
    Some(format!("{:04}-{:02}", year?, month?))
}

fn identity_creds(id: &IdentityData) -> Vec<Json> {
    let mut creds = Vec::new();

    let street = join_nonempty(
        &[
            id.street_address.as_str(),
            id.extended_address.as_str(),
            id.address_line3.as_str(),
        ],
        "\n",
    );
    let mut address = Map::new();
    address.insert("type".into(), json!("address"));
    put_field(&mut address, "streetAddress", "string", &street);
    put_field(&mut address, "postalCode", "string", &id.postal_code);
    put_field(&mut address, "city", "string", &id.locality);
    put_field(&mut address, "territory", "string", &id.region);
    put_field(&mut address, "country", "country-code", &id.country);
    put_field(&mut address, "tel", "string", &id.phone);
    if address.len() > 1 {
        creds.push(Json::Object(address));
    }

    let full_name = if id.full_name.is_empty() {
        join_nonempty(&[id.given_name.as_str(), id.family_name.as_str()], " ")
    } else {
        id.full_name.clone()
    };
    let mut person = Map::new();
    person.insert("type".into(), json!("person-name"));
    put_field(&mut person, "title", "string", &id.prefix);
    put_field(&mut person, "given", "string", &id.given_name);
    put_field(&mut person, "surname", "string", &id.family_name);
    put_field(&mut person, "fullName", "string", &full_name);
    if person.len() > 1 {
        creds.push(Json::Object(person));
    }

    // The tax id shares the national-id slot with the SSN; on import either
    // lands in `ssn`. Documented loss: they cannot be told apart in CXF.
    let id_number = if id.ssn.is_empty() {
        &id.tax_id
    } else {
        &id.ssn
    };
    if !id_number.is_empty() || !id.date_of_birth.is_empty() {
        let mut doc = Map::new();
        doc.insert("type".into(), json!("identity-document"));
        put_field(&mut doc, "identificationNumber", "string", id_number);
        put_field(&mut doc, "birthDate", "date", &id.date_of_birth);
        creds.push(Json::Object(doc));
    }

    if !id.passport_number.is_empty()
        || !id.passport_issuing_country.is_empty()
        || !id.passport_issue_date.is_empty()
        || !id.passport_expiry_date.is_empty()
        || !id.passport_issuing_authority.is_empty()
    {
        let mut p = Map::new();
        p.insert("type".into(), json!("passport"));
        put_field(&mut p, "passportNumber", "string", &id.passport_number);
        put_field(
            &mut p,
            "issuingCountry",
            "country-code",
            &id.passport_issuing_country,
        );
        put_field(&mut p, "issueDate", "date", &id.passport_issue_date);
        put_field(&mut p, "expiryDate", "date", &id.passport_expiry_date);
        put_field(
            &mut p,
            "issuingAuthority",
            "string",
            &id.passport_issuing_authority,
        );
        creds.push(Json::Object(p));
    }

    if !id.license_number.is_empty()
        || !id.license_issuing_region.is_empty()
        || !id.license_issue_date.is_empty()
        || !id.license_expiry_date.is_empty()
    {
        let mut l = Map::new();
        l.insert("type".into(), json!("drivers-license"));
        put_field(&mut l, "licenseNumber", "string", &id.license_number);
        put_field(
            &mut l,
            "territory",
            "subdivision-code",
            &id.license_issuing_region,
        );
        put_field(&mut l, "issueDate", "date", &id.license_issue_date);
        put_field(&mut l, "expiryDate", "date", &id.license_expiry_date);
        creds.push(Json::Object(l));
    }

    creds
}

fn join_nonempty(parts: &[&str], sep: &str) -> String {
    parts
        .iter()
        .filter(|p| !p.trim().is_empty())
        .cloned()
        .collect::<Vec<_>>()
        .join(sep)
}

/// RFC 4648 §6, uppercase, unpadded — what `parse_stored` and every
/// authenticator accept.
fn base32_encode(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    let mut out = String::with_capacity(bytes.len().div_ceil(5) * 8);
    let mut bits: u32 = 0;
    let mut nbits: u32 = 0;
    for &b in bytes {
        bits = (bits << 8) | u32::from(b);
        nbits += 8;
        while nbits >= 5 {
            nbits -= 5;
            out.push(ALPHABET[((bits >> nbits) & 0x1f) as usize] as char);
        }
    }
    if nbits > 0 {
        out.push(ALPHABET[((bits << (5 - nbits)) & 0x1f) as usize] as char);
    }
    out
}

// ── Tests ───────────────────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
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
}
