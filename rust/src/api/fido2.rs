//! Passkeys (WebAuthn/FIDO2).

use super::convert::validate_record_payload;
use super::internal::{header_is_v2, now_unix, update_manifest_after_write};
use super::organization::{load_folders_decrypted, rewrite_record_v2};
use super::record_cache::update_passkey_cache_for_record;
use super::records::{load_passkey_projections, load_record_by_uuid};
use super::sync_local::record_local_write;
use crate::database::{self, RawRecord};
use crate::errors::NexxError;
use crate::vault::header::VaultHeader;
use crate::vault::manifest::ManifestEntry;
use crate::vault::records as stored;
use crate::vault::records::{encrypt_record, RecordPlaintext};
use crate::vault::state::{self};

/// Inserts a new plaintext record (v2 envelope row, or v1 record + manifest
/// entry). Used by the passkey APIs, which must not re-enter `state` via the
/// leaf `add_record` — the session mutex is not reentrant.
fn insert_plaintext_record(
    conn: &mut rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    header: &VaultHeader,
    pt: &RecordPlaintext,
) -> Result<Option<i64>, NexxError> {
    if header_is_v2(header) {
        let tx = database::write_tx(conn)?;
        let rid = database::insert_envelope(&tx, &[])?;
        rewrite_record_v2(&tx, dek, header_bytes, rid, pt)?;
        tx.commit()?;
        return Ok(Some(rid));
    }

    let (nonce, ciphertext, ct_hash) = encrypt_record(dek, header_bytes, pt, 1)?;
    let raw = RawRecord {
        uuid: pt.uuid.clone(),
        nonce: nonce.to_vec(),
        ciphertext,
        record_version: 1,
        updated_at: pt.updated_at,
    };
    database::upsert_record(conn, &raw)?;

    let uuid = pt.uuid.clone();
    update_manifest_after_write(conn, dek, header_bytes, |manifest| {
        manifest.entries.retain(|e| e.uuid != uuid);
        manifest.entries.push(ManifestEntry {
            uuid,
            record_version: 1,
            ciphertext_hash: ct_hash.to_hex().to_string(),
        });
    })?;
    Ok(None)
}

/// Rewrites an existing plaintext record in place (v2 keeps the row id; v1
/// bumps the record version and manifest entry). Used by the passkey APIs,
/// which must not re-enter `state` via the leaf `update_record`.
fn rewrite_plaintext_record(
    conn: &mut rusqlite::Connection,
    dek: &[u8; 32],
    header_bytes: &[u8],
    header: &VaultHeader,
    existing_rid: Option<i64>,
    pt: &RecordPlaintext,
) -> Result<(), NexxError> {
    if header_is_v2(header) {
        let rid = existing_rid.ok_or(NexxError::RecordNotFound)?;
        let tx = database::write_tx(conn)?;
        rewrite_record_v2(&tx, dek, header_bytes, rid, pt)?;
        tx.commit()?;
        return Ok(());
    }

    let raw_records = database::load_all_records(conn)?;
    let existing_raw = raw_records
        .iter()
        .find(|r| r.uuid == pt.uuid)
        .ok_or(NexxError::RecordNotFound)?;
    let new_version = existing_raw.record_version as u32 + 1;

    let (nonce, ciphertext, ct_hash) = encrypt_record(dek, header_bytes, pt, new_version)?;
    let raw = RawRecord {
        uuid: pt.uuid.clone(),
        nonce: nonce.to_vec(),
        ciphertext,
        record_version: new_version as i64,
        updated_at: pt.updated_at,
    };
    database::upsert_record(conn, &raw)?;

    let uuid = pt.uuid.clone();
    update_manifest_after_write(conn, dek, header_bytes, |manifest| {
        manifest.entries.retain(|e| e.uuid != uuid);
        manifest.entries.push(ManifestEntry {
            uuid,
            record_version: new_version,
            ciphertext_hash: ct_hash.to_hex().to_string(),
        });
    })
}

/// Parsed `PublicKeyCredentialCreationOptions`, projected for the bridge.
#[derive(Debug, Clone, Default)]
pub struct PasskeyCreationOptions {
    pub rp_id: String,
    pub rp_name: Option<String>,
    /// base64url user handle.
    pub user_id: String,
    pub user_name: Option<String>,
    pub user_display_name: Option<String>,
    /// base64url challenge.
    pub challenge: String,
    /// base64url credential ids the RP does not want duplicated.
    pub exclude_credential_ids: Vec<String>,
    pub user_verification: String,
    pub resident_key: String,
}

/// Parsed `PublicKeyCredentialRequestOptions`, projected for the bridge.
#[derive(Debug, Clone, Default)]
pub struct PasskeyAssertionOptions {
    pub rp_id: String,
    pub challenge: String,
    /// base64url credential ids the RP will accept; empty means any.
    pub allow_credential_ids: Vec<String>,
    pub user_verification: String,
}

/// A stored passkey, projected for the picker without its private key.
#[derive(Debug, Clone)]
pub struct PasskeyDescriptor {
    pub record_uuid: String,
    pub credential_id: String,
    pub rp_id: String,
    pub rp_name: Option<String>,
    pub user_name: Option<String>,
    pub user_display_name: Option<String>,
    pub title: String,
}

/// Result of a successful registration.
#[derive(Debug, Clone)]
pub struct PasskeyRegistrationResult {
    pub record_uuid: String,
    /// `PublicKeyCredential` JSON to hand back to the platform.
    pub response_json: String,
}

/// Result of a successful authentication (assertion).
#[derive(Debug, Clone)]
pub struct PasskeyAssertionResult {
    pub record_uuid: String,
    /// `PublicKeyCredential` JSON to hand back to the platform.
    pub response_json: String,
    pub sign_count: i64,
}

/// Parses a `PublicKeyCredentialCreationOptions` request into a bridge
/// projection. Pure — works while the vault is locked.
pub fn parse_passkey_creation_options(
    request_json: String,
) -> Result<PasskeyCreationOptions, NexxError> {
    let opts = crate::vault::fido2::parse_creation_options(&request_json)?;
    Ok(PasskeyCreationOptions {
        rp_id: opts.rp_id,
        rp_name: opts.rp_name,
        user_id: crate::vault::fido2::b64u_encode(&opts.user_id),
        user_name: opts.user_name,
        user_display_name: opts.user_display_name,
        challenge: crate::vault::fido2::b64u_encode(&opts.challenge),
        exclude_credential_ids: opts
            .exclude_credential_ids
            .iter()
            .map(|id| crate::vault::fido2::b64u_encode(id))
            .collect(),
        user_verification: opts.user_verification,
        resident_key: opts.resident_key,
    })
}

/// Parses a `PublicKeyCredentialRequestOptions` request into a bridge
/// projection. Pure — works while the vault is locked.
pub fn parse_passkey_assertion_options(
    request_json: String,
) -> Result<PasskeyAssertionOptions, NexxError> {
    let opts = crate::vault::fido2::parse_assertion_options(&request_json)?;
    Ok(PasskeyAssertionOptions {
        rp_id: opts.rp_id,
        challenge: crate::vault::fido2::b64u_encode(&opts.challenge),
        allow_credential_ids: opts
            .allow_credential_ids
            .iter()
            .map(|id| crate::vault::fido2::b64u_encode(id))
            .collect(),
        user_verification: opts.user_verification,
    })
}

/// Lists the stored passkeys scoped to `rp_id` (discoverable-credential
/// discovery for the begin-get flow). Private keys are never included.
pub fn discover_passkeys(rp_id: String) -> Result<Vec<PasskeyDescriptor>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let passkeys = load_passkey_projections(&conn, &header, &header_bytes, session)?;
        let mut out = Vec::new();
        for passkey in passkeys {
            if passkey.is_trashed {
                continue;
            }
            if crate::vault::fido2::canonical_rp_id(&passkey.rp_id)
                == crate::vault::fido2::canonical_rp_id(&rp_id)
            {
                out.push(PasskeyDescriptor {
                    record_uuid: passkey.record_uuid,
                    credential_id: passkey.credential_id,
                    rp_id: passkey.rp_id,
                    rp_name: passkey.rp_name,
                    user_name: passkey.user_name,
                    user_display_name: passkey.user_display_name,
                    title: passkey.title,
                });
            }
        }
        Ok(out)
    })
}

/// Runs a registration ceremony and persists the new credential.
///
/// `record_uuid` attaches the passkey to an existing record (typically a
/// `Login`); `None` creates a new standalone `Passkey` record. The caller
/// (Kotlin) must have already validated origin and performed user
/// verification; `folder_uuid` must name a real folder (the app-level rule
/// that nothing lives outside a folder).
///
/// The change is recorded for upload ([`record_local_write`]).
pub fn register_passkey(
    origin: String,
    creation_options_json: String,
    record_uuid: Option<String>,
    folder_uuid: Option<String>,
) -> Result<PasskeyRegistrationResult, NexxError> {
    let result =
        register_passkey_unrecorded(origin, creation_options_json, record_uuid, folder_uuid)?;
    record_local_write(&result.record_uuid);
    Ok(result)
}

/// [`register_passkey`] without recording the change for sync.
fn register_passkey_unrecorded(
    origin: String,
    creation_options_json: String,
    record_uuid: Option<String>,
    folder_uuid: Option<String>,
) -> Result<PasskeyRegistrationResult, NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let existing_passkeys = load_passkey_projections(&conn, &header, &header_bytes, session)?;

        let opts = crate::vault::fido2::parse_creation_options(&creation_options_json)?;

        // excludeCredentials: refuse to mint a second credential the RP has
        // already registered with us. The parser hands us decoded raw bytes;
        // the stored credential id is base64url, so decode it before compare.
        for passkey in &existing_passkeys {
            if passkey.is_trashed {
                continue;
            }
            let pk_raw =
                crate::vault::fido2::b64u_decode(&passkey.credential_id).unwrap_or_default();
            if opts.exclude_credential_ids.iter().any(|ex| ex == &pk_raw) {
                return Err(NexxError::InvalidRecord(
                    "a credential for this relying party already exists".into(),
                ));
            }
        }

        // If attaching to an existing record, make sure it does not already
        // hold a passkey (the UI confirms overwrite by passing a record that
        // the user chose to replace; a plain create must not silently clobber).
        if let Some(uuid) = record_uuid.as_deref() {
            let target = load_record_by_uuid(&conn, &header, &header_bytes, session, uuid)?;
            if target.plaintext.trashed_at.is_some() {
                return Err(NexxError::RecordNotFound);
            }
            if target.plaintext.passkey.is_some() {
                return Err(NexxError::InvalidRecord(
                    "this record already holds a passkey".into(),
                ));
            }
            if !matches!(
                target.plaintext.record_type,
                stored::RecordType::Login | stored::RecordType::Passkey
            ) {
                return Err(NexxError::InvalidRecord(
                    "passkeys can only be attached to login or passkey records".into(),
                ));
            }
        }

        // Folder existence (matches the add_record guard).
        if let Some(folder_uuid) = folder_uuid.as_deref() {
            let folders = load_folders_decrypted(&conn, &header_bytes, &session.dek)?;
            if !folders.iter().any(|(_, f)| f.uuid == folder_uuid) {
                return Err(NexxError::FolderNotFound);
            }
        }

        let out = crate::vault::fido2::perform_registration(&opts, &origin)?;
        let credential_id_b64u = crate::vault::fido2::b64u_encode(&out.credential_id);
        // Every new passkey can answer PRF later, whether or not this site
        // asked now: the secrets cost nothing and can't be added safely
        // after the fact (two devices would mint different ones).
        let prf_with_uv = zeroize::Zeroizing::new(crate::vault::fido2::generate_prf_secret());
        let prf_without_uv = zeroize::Zeroizing::new(crate::vault::fido2::generate_prf_secret());
        let uv_done = opts.user_verified && opts.user_verification != "discouraged";
        let extension_results = crate::vault::fido2::creation_extension_results(
            opts.prf.as_ref(),
            &prf_with_uv,
            &out.credential_id,
            uv_done,
        )?;
        let now = now_unix();
        let discoverable = matches!(opts.resident_key.as_str(), "required" | "preferred");

        let passkey = stored::PasskeyData {
            credential_id: credential_id_b64u.clone(),
            rp_id: opts.rp_id.clone(),
            rp_name: opts.rp_name.clone(),
            user_id: Some(crate::vault::fido2::b64u_encode(&opts.user_id)),
            user_name: opts.user_name.clone(),
            user_display_name: opts.user_display_name.clone(),
            private_key: crate::vault::fido2::b64u_encode(&out.private_key),
            public_key_cose: crate::vault::fido2::b64u_encode(&out.public_key_cose),
            sign_count: 0,
            discoverable,
            transports: vec!["internal".to_string()],
            prf_cred_with_uv: Some(crate::vault::fido2::b64u_encode(&prf_with_uv)),
            prf_cred_without_uv: Some(crate::vault::fido2::b64u_encode(&prf_without_uv)),
        };

        let response_json = crate::vault::fido2::registration_response_json_with_extensions(
            &out.credential_id,
            &out.client_data_json,
            &out.attestation_object,
            &out.authenticator_data,
            Some(&out.public_key_spki),
            extension_results,
        )?;

        let uuid = match record_uuid {
            Some(uuid) => {
                // Attach to the existing record, preserving everything else.
                let target = load_record_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
                let mut pt = target.plaintext.clone();
                pt.passkey = Some(passkey);
                pt.updated_at = now;
                let rid = target.rid;
                rewrite_plaintext_record(
                    &mut conn,
                    &session.dek,
                    &header_bytes,
                    &header,
                    rid,
                    &pt,
                )?;
                update_passkey_cache_for_record(session, &uuid, Some(&pt));
                uuid
            }
            None => {
                // New standalone passkey record.
                let new_uuid = uuid::Uuid::new_v4().to_string();
                let pt = RecordPlaintext {
                    schema_version: stored::RECORD_SCHEMA_VERSION,
                    uuid: new_uuid.clone(),
                    title: opts
                        .rp_name
                        .clone()
                        .or_else(|| opts.user_display_name.clone())
                        .unwrap_or_else(|| opts.rp_id.clone()),
                    notes: None,
                    url: Some(format!("https://{}", opts.rp_id)),
                    tags: Vec::new(),
                    favorite: false,
                    archived: false,
                    created_at: now,
                    updated_at: now,
                    record_type: stored::RecordType::Passkey,
                    login: None,
                    uris: vec![stored::RecordUri {
                        uri: format!("https://{}", opts.rp_id),
                        match_mode: stored::UriMatchMode::Domain,
                        pattern: String::new(),
                    }],
                    secure_note: None,
                    card: None,
                    identity: None,
                    ssh_key: None,
                    wifi: None,
                    database: None,
                    api_credential: None,
                    environment: None,
                    passkey: Some(passkey),
                    custom_fields: Vec::new(),
                    security_questions: Vec::new(),
                    password_history: Vec::new(),
                    linked_records: Vec::new(),
                    folder_uuid: folder_uuid.clone(),
                    attachments: Vec::new(),
                    trashed_at: None,
                };
                validate_record_payload(&pt)?;
                let rid =
                    insert_plaintext_record(&mut conn, &session.dek, &header_bytes, &header, &pt)?;
                if let Some(rid) = rid {
                    if let Ok(mut index) = session.record_index.lock() {
                        index.insert(new_uuid.clone(), rid);
                    }
                }
                update_passkey_cache_for_record(session, &new_uuid, Some(&pt));
                new_uuid
            }
        };

        session.invalidate_projection_cache();
        Ok(PasskeyRegistrationResult {
            record_uuid: uuid,
            response_json,
        })
    })
}

/// Runs an assertion ceremony for `credential_id` and bumps the stored
/// signature counter. The caller must have validated origin and performed
/// Runs an assertion ceremony for `credential_id` and bumps the stored
/// signature counter. The caller must have validated origin and performed
/// user verification first.
///
/// When provided, `client_data_hash` (the raw 32-byte SHA-256 digest of
/// clientDataJSON from the browser/framework) is used directly for signing.
pub fn authenticate_passkey(
    origin: String,
    assertion_options_json: String,
    credential_id: String,
    client_data_hash: Option<Vec<u8>>,
) -> Result<PasskeyAssertionResult, NexxError> {
    state::with_session(|session| {
        let mut conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let passkeys = load_passkey_projections(&conn, &header, &header_bytes, session)?;

        let opts = crate::vault::fido2::parse_assertion_options(&assertion_options_json)?;

        // Locate the passkey by credential id, honouring allowCredentials
        // when the RP supplied one.
        let target_uuid = passkeys
            .iter()
            .find(|passkey| {
                !passkey.is_trashed
                    && passkey.credential_id == credential_id
                    && crate::vault::fido2::canonical_rp_id(&passkey.rp_id) == opts.rp_id
            })
            .map(|passkey| passkey.record_uuid.clone())
            .ok_or(NexxError::RecordNotFound)?;
        let target = load_record_by_uuid(&conn, &header, &header_bytes, session, &target_uuid)?;

        // The parser hands decoded raw bytes; the caller's credential id is
        // base64url, so decode it before comparing against allowCredentials.
        let credential_id_raw = crate::vault::fido2::b64u_decode(&credential_id)?;
        if !opts.allow_credential_ids.is_empty()
            && !opts
                .allow_credential_ids
                .iter()
                .any(|id| id == &credential_id_raw)
        {
            return Err(NexxError::RecordNotFound);
        }

        let pk = target
            .plaintext
            .passkey
            .clone()
            .ok_or(NexxError::RecordNotFound)?;
        let private_key = crate::vault::fido2::b64u_decode(&pk.private_key)?;
        // `opts.challenge` is already the raw decoded bytes from the parser.
        let challenge = opts.challenge;

        let out = crate::vault::fido2::perform_assertion(
            &private_key,
            &opts.rp_id,
            &challenge,
            &origin,
            pk.sign_count as u32,
            client_data_hash.as_deref(),
            Some(&opts.user_verification),
            Some(opts.user_verified),
        )?;

        let user_handle = pk
            .user_id
            .as_deref()
            .and_then(|id| crate::vault::fido2::b64u_decode(id).ok());
        let prf_secret = pk
            .prf_cred_with_uv
            .as_deref()
            .map(crate::vault::fido2::b64u_decode)
            .transpose()?
            .map(zeroize::Zeroizing::new);
        let uv_done = opts.user_verified && opts.user_verification != "discouraged";
        let extension_results = crate::vault::fido2::assertion_extension_results(
            opts.prf.as_ref(),
            prf_secret.as_deref().map(Vec::as_slice),
            &credential_id_raw,
            uv_done,
        )?;
        let response_json = crate::vault::fido2::assertion_response_json_with_extensions(
            &credential_id_raw,
            &out.client_data_json,
            &out.authenticator_data,
            &out.signature,
            user_handle.as_deref(),
            extension_results,
        )?;

        // Persist the incremented counter (clone detection is the RP's job).
        let mut pt = target.plaintext.clone();
        if let Some(pk_mut) = pt.passkey.as_mut() {
            pk_mut.sign_count = out.sign_count as i64;
        }
        pt.updated_at = now_unix();
        rewrite_plaintext_record(
            &mut conn,
            &session.dek,
            &header_bytes,
            &header,
            target.rid,
            &pt,
        )?;

        Ok(PasskeyAssertionResult {
            record_uuid: target.plaintext.uuid.clone(),
            response_json,
            sign_count: out.sign_count as i64,
        })
    })
}

// ── Match ranks ─────────────────────────────────────────────────────────────
// Higher is better; 0 means "no match". URL-based evidence always outranks
// title/notes heuristics so the best match can be offered first.
