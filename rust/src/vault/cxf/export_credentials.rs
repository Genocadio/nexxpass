//! CXF export: encoding passkey, TOTP, card and identity credentials.

use super::*;

#[cfg(test)]
pub(crate) fn passkey_cred_for_test(pk: &PasskeyData) -> Option<Json> {
    passkey_cred(pk)
}

#[cfg(test)]
pub(crate) fn parse_passkey_for_test(cred: &Json) -> Option<PasskeyData> {
    parse_passkey(cred)
}

pub(super) fn passkey_cred(pk: &PasskeyData) -> Option<Json> {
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
pub(super) fn totp_cred(stored: &str, login_username: &str) -> Option<Json> {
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

pub(super) fn card_cred(c: &CardData) -> Option<Json> {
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

pub(super) fn year_month(year: Option<u32>, month: Option<u32>) -> Option<String> {
    Some(format!("{:04}-{:02}", year?, month?))
}

pub(super) fn identity_creds(id: &IdentityData) -> Vec<Json> {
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
