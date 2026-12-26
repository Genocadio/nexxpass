//! CXF import: decoding passkey, TOTP, card and identity credentials.

use super::*;

/// Parses a passkey credential; `None` (with a debug line) when the key
/// material cannot be represented, so the rest of the item still imports.
pub(super) fn parse_passkey(cred: &Json) -> Option<PasskeyData> {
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
pub(super) fn hmac_cred(cred: &Json, slot: &str) -> Option<String> {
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
pub(super) fn parse_totp_value(cred: &Json) -> Option<String> {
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
pub(super) fn totp_label(cred: &Json) -> (Option<String>, Option<String>) {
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

pub(super) fn parse_card(c: &Json) -> Option<CardData> {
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
pub(super) fn parse_year_month(s: &str) -> (Option<u32>, Option<u32>) {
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
pub(super) fn parse_identity(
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
