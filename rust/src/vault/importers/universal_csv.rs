//! CSV exports: Chrome, Firefox, Safari, Bitwarden, 1Password and generic columns.

use super::*;

pub(super) fn parse_universal_csv(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let mut rdr = csv::ReaderBuilder::new()
        .flexible(true)
        .has_headers(true)
        .trim(csv::Trim::All)
        .from_reader(payload);

    let headers = rdr
        .headers()
        .map_err(|e| format!("Failed to read CSV headers: {e}"))?
        .clone();

    // Map column names to indices
    let mut title_idx = None;
    let mut url_idx = None;
    let mut username_idx = None;
    let mut password_idx = None;
    let mut notes_idx = None;
    let mut totp_idx = None;
    let mut folder_idx = None;
    let mut tags_idx = None;
    let mut favorite_idx = None;

    for (i, h) in headers.iter().enumerate() {
        let name = h.trim().to_lowercase();
        if title_idx.is_none()
            && (name == "name" || name == "title" || name == "entry name" || name == "account")
        {
            title_idx = Some(i);
        } else if url_idx.is_none()
            && (name == "url"
                || name == "uri"
                || name == "website"
                || name == "login_uri"
                || name == "login_url")
        {
            url_idx = Some(i);
        } else if username_idx.is_none()
            && (name == "username"
                || name == "login_username"
                || name == "user"
                || name == "login"
                || name == "email")
        {
            username_idx = Some(i);
        } else if password_idx.is_none()
            && (name == "password" || name == "login_password" || name == "pass")
        {
            password_idx = Some(i);
        } else if notes_idx.is_none()
            && (name == "notes"
                || name == "note"
                || name == "comment"
                || name == "comments"
                || name == "extra")
        {
            notes_idx = Some(i);
        } else if totp_idx.is_none()
            && (name.contains("totp")
                || name.contains("otp")
                || name == "2fa"
                || name == "2fa code"
                || name == "authenticator"
                || name == "secret")
        {
            // `contains`, not equality: Bitwarden's own CSV names the column
            // `login_totp`, and 1Password's `OTPAuth` — exact matching used
            // to drop every 2FA code those exports carried.
            totp_idx = Some(i);
        } else if folder_idx.is_none() && (name == "folder" || name == "collection") {
            folder_idx = Some(i);
        } else if tags_idx.is_none() && (name == "tags" || name == "tag") {
            tags_idx = Some(i);
        } else if favorite_idx.is_none()
            && (name == "favorite" || name == "favourite" || name == "fav")
        {
            favorite_idx = Some(i);
        }
    }
    if title_idx.is_none()
        || (url_idx.is_none() && username_idx.is_none() && password_idx.is_none())
    {
        return Err(
            "Unsupported CSV format. Expected a Google Chrome export with name, url, username, or password columns."
                .to_string(),
        );
    }

    let mut out = Vec::new();
    for result in rdr.records() {
        let record = result.map_err(|e| format!("Invalid CSV row: {e}"))?;

        let raw_title = title_idx
            .and_then(|i| record.get(i))
            .unwrap_or("")
            .trim()
            .to_string();
        let url = url_idx
            .and_then(|i| record.get(i))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let username = username_idx
            .and_then(|i| record.get(i))
            .unwrap_or("")
            .trim()
            .to_string();
        let password = password_idx
            .and_then(|i| record.get(i))
            .unwrap_or("")
            .to_string();
        let notes = notes_idx
            .and_then(|i| record.get(i))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let totp_secret = totp_idx
            .and_then(|i| record.get(i))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let folder_name = folder_idx
            .and_then(|i| record.get(i))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let tags = tags_idx
            .and_then(|i| record.get(i))
            .map(|s| {
                s.split([',', ';'])
                    .map(|t| t.trim().to_string())
                    .filter(|t| !t.is_empty())
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        let favorite = favorite_idx
            .and_then(|i| record.get(i))
            .map(|s| {
                let v = s.trim().to_lowercase();
                v == "1" || v == "true" || v == "yes"
            })
            .unwrap_or(false);

        let title = if raw_title.is_empty() {
            if let Some(u) = &url {
                u.clone()
            } else if !username.is_empty() {
                username.clone()
            } else {
                "Imported Entry".to_string()
            }
        } else {
            raw_title
        };

        let uris = if let Some(u) = &url {
            vec![RecordUri {
                uri: u.clone(),
                match_mode: UriMatchMode::Domain,
                pattern: String::new(),
            }]
        } else {
            Vec::new()
        };

        out.push(ImportedRecord {
            title,
            username,
            password,
            url,
            notes,
            totp_secret,
            tags,
            folder_name,
            favorite,
            record_type: RecordType::Login,
            card: None,
            identity: None,
            uris,
            ..Default::default()
        });
    }

    if out.is_empty() {
        return Err("The CSV contains no importable password records.".to_string());
    }

    Ok(out)
}

// ── 1Password (.1pux & JSON) ────────────────────────────────────────────────
