//! NexxPass's own JSON export.

use super::*;

pub(super) fn parse_nexxpass_json(payload: &[u8]) -> Result<Vec<ImportedRecord>, String> {
    let text = std::str::from_utf8(payload).map_err(|e| format!("Invalid UTF-8: {e}"))?;
    let root: serde_json::Value =
        serde_json::from_str(text).map_err(|e| format!("Invalid JSON: {e}"))?;

    let mut folder_names: HashMap<String, String> = HashMap::new();
    if let Some(folders) = root.get("folders").and_then(|v| v.as_array()) {
        for f in folders {
            if let (Some(uuid), Some(name)) = (
                f.get("uuid").and_then(|v| v.as_str()),
                f.get("name").and_then(|v| v.as_str()),
            ) {
                folder_names.insert(uuid.to_string(), name.to_string());
            }
        }
    }

    let records_val = root
        .get("records")
        .and_then(|v| v.as_array())
        .ok_or_else(|| "NexxPass export is missing 'records' array".to_string())?;

    let mut imported = Vec::with_capacity(records_val.len());
    for val in records_val {
        let pt: RecordPlaintext = serde_json::from_value(val.clone())
            .map_err(|e| format!("Invalid record in NexxPass export: {e}"))?;

        let folder_name = pt
            .folder_uuid
            .as_ref()
            .and_then(|id| folder_names.get(id).cloned());

        let username = pt
            .login
            .as_ref()
            .map(|l| l.username.clone())
            .or_else(|| {
                if pt.record_type == RecordType::Identity {
                    pt.identity.as_ref().map(|i| {
                        if !i.email.is_empty() {
                            i.email.clone()
                        } else {
                            i.full_name.clone()
                        }
                    })
                } else {
                    None
                }
            })
            .unwrap_or_default();

        let password = pt
            .login
            .as_ref()
            .map(|l| l.password.clone())
            .unwrap_or_default();

        let totp_secret = pt.login.as_ref().and_then(|l| l.totp.clone());

        imported.push(ImportedRecord {
            uuid: Some(pt.uuid.clone()),
            title: pt.title.clone(),
            username,
            password,
            url: pt.url.clone(),
            notes: pt.notes.clone(),
            totp_secret,
            tags: pt.tags.clone(),
            record_type: pt.record_type,
            card: pt.card.clone(),
            identity: pt.identity.clone(),
            uris: pt.uris.clone(),
            folder_name,
            favorite: pt.favorite,
            archived: pt.archived,
            created_at: Some(pt.created_at),
            updated_at: Some(pt.updated_at),
            login: pt.login.clone(),
            secure_note: pt.secure_note.clone(),
            ssh_key: pt.ssh_key.clone(),
            wifi: pt.wifi.clone(),
            database: pt.database.clone(),
            api_credential: pt.api_credential.clone(),
            environment: pt.environment.clone(),
            passkey: pt.passkey.clone(),
            custom_fields: pt.custom_fields.clone(),
            security_questions: pt.security_questions.clone(),
            password_history: pt.password_history.clone(),
            linked_records: pt.linked_records.clone(),
            trashed_at: pt.trashed_at,
        });
    }

    Ok(imported)
}

// ── Bitwarden JSON ──────────────────────────────────────────────────────────
