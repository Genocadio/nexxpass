//! 1Password credit cards and identities.

use super::super::*;
use super::Item;

pub(super) fn card(item: Item<'_>, out: &mut Vec<ImportedRecord>) {
    let Item {
        title,
        notes,
        uris,
        fields,
        consumed,
        security_questions,
        ..
    } = item;
    let mut cardholder_name = String::new();
    let mut number = String::new();
    let mut exp_month = None;
    let mut exp_year = None;
    let mut code = String::new();
    let mut brand = None;
    let mut pin = String::new();
    let mut valid_from_month = None;
    let mut valid_from_year = None;

    for f in &fields {
        let Some(val) = f.value().0 else { continue };
        if f.matches(&["cardholder", "cardholdername"]) && cardholder_name.is_empty() {
            cardholder_name = val;
        } else if f.matches(&["ccnum", "number", "cardnumber"]) && number.is_empty() {
            number = val;
        } else if f.matches(&["cvv", "cvc", "code", "cid", "securitycode"]) && code.is_empty() {
            code = val;
        } else if f.matches(&["type", "brand", "cardtype"]) && brand.is_none() {
            brand = Some(val);
        } else if f.matches(&["pin"]) && pin.is_empty() {
            pin = val;
        } else if f.matches(&["validfrom", "starts", "startdate"]) {
            let (m, y) = parse_expiry(&val);
            valid_from_month = m;
            valid_from_year = y;
        } else if f.matches(&[
            "expiry",
            "exp",
            "expirydate",
            "expiration",
            "expirationdate",
            "validuntil",
        ]) && exp_month.is_none()
            && exp_year.is_none()
        {
            let (m, y) = parse_expiry(&val);
            exp_month = m;
            exp_year = y;
        }
    }

    const CARD_FIELDS: &[&str] = &[
        "cardholder",
        "cardholdername",
        "ccnum",
        "number",
        "cardnumber",
        "cvv",
        "cvc",
        "code",
        "cid",
        "securitycode",
        "type",
        "brand",
        "cardtype",
        "pin",
        "validfrom",
        "starts",
        "startdate",
        "expiry",
        "exp",
        "expirydate",
        "expiration",
        "expirationdate",
        "validuntil",
    ];
    let mut all: Vec<&str> = CARD_FIELDS.to_vec();
    all.extend_from_slice(&consumed);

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
            valid_from_month,
            valid_from_year,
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
        uris: uris.clone(),
        custom_fields: fields_to_custom_fields(fields.iter().copied(), &all, "1password"),
        security_questions,
        ..Default::default()
    });
}

pub(super) fn identity(item: Item<'_>, out: &mut Vec<ImportedRecord>) {
    let Item {
        title,
        notes,
        uris,
        fields,
        consumed,
        security_questions,
        ..
    } = item;
    let mut first = String::new();
    let mut middle = String::new();
    let mut last = String::new();
    let mut prefix = String::new();
    let mut street1 = String::new();
    let mut street2 = String::new();
    let mut street3 = String::new();
    let mut city = String::new();
    let mut state = String::new();
    let mut zip = String::new();
    let mut country = String::new();
    let mut company = String::new();
    let mut emails = Vec::new();
    let mut phones = Vec::new();
    let mut ssn = String::new();
    let mut passport_number = String::new();
    let mut passport_expiry = String::new();
    let mut license_number = String::new();
    let mut license_expiry = String::new();
    let mut date_of_birth = String::new();
    let mut gender = String::new();
    let mut tax_id = String::new();

    for f in &fields {
        let Some(val) = f.value().0 else { continue };
        if f.matches(&["firstname", "first_name"]) && first.is_empty() {
            first = val;
        } else if f.matches(&["initial", "middlename", "middle_name"]) && middle.is_empty() {
            middle = val;
        } else if f.matches(&["lastname", "last_name"]) && last.is_empty() {
            last = val;
        } else if f.matches(&["title", "prefix"]) && prefix.is_empty() {
            prefix = val;
        } else if f.matches(&["street", "address", "address1"]) && street1.is_empty() {
            street1 = val;
        } else if f.matches(&["address2", "address_2", "addressline2", "extendedaddress"])
            && street2.is_empty()
        {
            street2 = val;
        } else if f.matches(&["address3", "addressline3"]) && street3.is_empty() {
            street3 = val;
        } else if f.matches(&["city", "locality"]) && city.is_empty() {
            city = val;
        } else if f.matches(&["state", "province", "region"]) && state.is_empty() {
            state = val;
        } else if f.matches(&["zip", "postalcode", "postal_code", "zipcode"]) && zip.is_empty() {
            zip = val;
        } else if f.matches(&["country"]) && country.is_empty() {
            country = val;
        } else if f.matches(&["company", "org", "organisation", "organization"])
            && company.is_empty()
        {
            company = val;
        } else if f.matches(&["email", "email_address"]) {
            if emails.len() < 8 && !emails.contains(&val) {
                emails.push(val);
            }
        } else if f.matches(&[
            "phone",
            "defphone",
            "cellphone",
            "homephone",
            "workphone",
            "mobilephone",
            "facsimile",
            "fax",
        ]) {
            if phones.len() < 8 && !phones.contains(&val) {
                phones.push(val);
            }
        } else if f.matches(&["ssn", "socialsecurity", "social_security"]) && ssn.is_empty() {
            ssn = val;
        } else if f.matches(&["tax", "taxid", "tax_id", "ein"]) && tax_id.is_empty() {
            tax_id = val;
        } else if f.matches(&["passport", "passportnumber", "passport_number"])
            && passport_number.is_empty()
        {
            passport_number = val;
        } else if f.matches(&[
            "passportexpiry",
            "passportexpirydate",
            "passport_expiry",
            "passportexpires",
        ]) && passport_expiry.is_empty()
        {
            passport_expiry = val;
        } else if f.matches(&["license", "licensenumber", "licence", "drivinglicense"])
            && license_number.is_empty()
        {
            license_number = val;
        } else if f.matches(&[
            "licenseexpiry",
            "licenseexpirydate",
            "licenceexpiry",
            "licenseexpirydate",
        ]) && license_expiry.is_empty()
        {
            license_expiry = val;
        } else if f.matches(&["birthday", "dateofbirth", "dob", "birthdate"])
            && date_of_birth.is_empty()
        {
            date_of_birth = val;
        } else if f.matches(&["sex", "gender"]) && gender.is_empty() {
            gender = val;
        }
    }

    let full_name = format!("{first} {middle} {last}")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    let primary_email = emails.first().cloned().unwrap_or_default();
    let primary_phone = phones.first().cloned().unwrap_or_default();

    const IDENTITY_FIELDS: &[&str] = &[
        "firstname",
        "first_name",
        "initial",
        "middlename",
        "middle_name",
        "lastname",
        "last_name",
        "title",
        "prefix",
        "street",
        "address",
        "address1",
        "address2",
        "address_2",
        "addressline2",
        "extendedaddress",
        "address3",
        "addressline3",
        "city",
        "locality",
        "state",
        "province",
        "region",
        "zip",
        "postalcode",
        "postal_code",
        "zipcode",
        "country",
        "company",
        "org",
        "organisation",
        "organization",
        "email",
        "email_address",
        "phone",
        "defphone",
        "cellphone",
        "homephone",
        "workphone",
        "mobilephone",
        "facsimile",
        "fax",
        "ssn",
        "socialsecurity",
        "social_security",
        "tax",
        "taxid",
        "tax_id",
        "ein",
        "passport",
        "passportnumber",
        "passport_number",
        "passportexpiry",
        "passportexpirydate",
        "passport_expiry",
        "passportexpires",
        "license",
        "licensenumber",
        "licence",
        "drivinglicense",
        "licenseexpiry",
        "licenseexpirydate",
        "licenceexpiry",
        "birthday",
        "dateofbirth",
        "dob",
        "birthdate",
        "sex",
        "gender",
    ];
    let mut all: Vec<&str> = IDENTITY_FIELDS.to_vec();
    all.extend_from_slice(&consumed);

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
            email: primary_email,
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
            region: state,
            country,
            postal_code: zip,
            phone: primary_phone,
            phones,
            company,
            ssn,
            passport_number,
            license_number,
            linked_card_uuid: None,
            date_of_birth,
            gender,
            pronouns: String::new(),
            passport_issuing_country: String::new(),
            passport_issuing_authority: String::new(),
            passport_issue_date: String::new(),
            passport_expiry_date: passport_expiry,
            license_issuing_region: String::new(),
            license_issue_date: String::new(),
            license_expiry_date: license_expiry,
            tax_id,
            emergency_contact_name: String::new(),
            emergency_contact_relationship: String::new(),
            emergency_contact_phone: String::new(),
        }),
        uris: uris.clone(),
        custom_fields: fields_to_custom_fields(fields.iter().copied(), &all, "1password"),
        security_questions,
        ..Default::default()
    });
}
