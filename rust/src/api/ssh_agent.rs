//! SSH agent bridge surface (macOS).
//!
//! The socket server in `macos/Runner` frames agent messages and asks for
//! approval; this module parses them, lists the vault's SSH keys (public
//! halves only) and signs. Private keys are decrypted and used here and never
//! cross the bridge.

use crate::database;
use crate::errors::NexxError;
use crate::vault::header::VaultHeader;
use crate::vault::records::{RecordPlaintext, RecordType};
use crate::vault::ssh_agent::{self as agent, AgentError, AgentRequest, BindError, SignPurpose};
use crate::vault::state;

use super::internal::load_all_decrypted;
use super::records::load_plaintext_by_uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SshAgentRequestKind {
    Identities,
    Sign,
    SessionBind,
    /// Add / remove / lock keys or an unknown extension: answer with failure.
    Unsupported,
    /// Could not be parsed: answer with failure.
    Malformed,
}

/// What came of checking a `session-bind@openssh.com`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SshBindStatus {
    /// Not a session bind.
    None,
    /// The server's host key signed the session id.
    Verified,
    /// A host key type this agent cannot verify (e.g. RSA): decline the
    /// binding, but nothing says the connection is hostile.
    UnsupportedHostKey,
    /// Malformed, or the signature does not verify: distrust the connection.
    Invalid,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SshSignPurposeKind {
    Login,
    SshSig,
    Unknown,
}

/// One parsed agent request, with what the approval prompt needs to say.
#[derive(Debug, Clone)]
pub struct SshAgentRequest {
    pub kind: SshAgentRequestKind,
    /// Sign: the public key ssh asked to sign with.
    pub key_blob: Vec<u8>,
    /// Sign: the bytes to sign.
    pub data: Vec<u8>,
    pub flags: u32,
    pub purpose: SshSignPurposeKind,
    /// Login: the remote user name.
    pub login_user: String,
    /// SshSig: `git` for Git signing, `file` for files, …
    pub sshsig_namespace: String,
    /// Login: the session id inside the signed data. SessionBind: the bound
    /// session id. Match the two to know which host a login is for.
    pub session_id: Vec<u8>,
    /// SessionBind: `SHA256:…` of the server's host key when `bind_status`
    /// is `Verified`; empty otherwise.
    pub host_key_fingerprint: String,
    pub is_forwarding: bool,
    pub bind_status: SshBindStatus,
}

/// An SSH key record as the agent sees it. No secret material.
#[derive(Debug, Clone)]
pub struct SshAgentKey {
    pub record_uuid: String,
    pub title: String,
    /// `ssh-ed25519`, `ecdsa-sha2-nistp256`, …; empty when unreadable.
    pub algorithm: String,
    /// `SHA256:…`; empty when unreadable.
    pub fingerprint: String,
    /// `authorized_keys` line; empty when unreadable.
    pub public_key: String,
    pub key_blob: Vec<u8>,
    /// False when the key cannot be offered; `problem` says why.
    pub usable: bool,
    pub problem: String,
}

fn empty_request(kind: SshAgentRequestKind) -> SshAgentRequest {
    SshAgentRequest {
        kind,
        key_blob: Vec::new(),
        data: Vec::new(),
        flags: 0,
        purpose: SshSignPurposeKind::Unknown,
        login_user: String::new(),
        sshsig_namespace: String::new(),
        session_id: Vec::new(),
        host_key_fingerprint: String::new(),
        is_forwarding: false,
        bind_status: SshBindStatus::None,
    }
}

/// Parse one agent message (without its 4-byte length prefix).
pub fn ssh_agent_parse_request(message: Vec<u8>) -> SshAgentRequest {
    match agent::parse_request(&message) {
        Err(_) => empty_request(SshAgentRequestKind::Malformed),
        Ok(AgentRequest::RequestIdentities) => empty_request(SshAgentRequestKind::Identities),
        Ok(AgentRequest::Unsupported { .. }) => empty_request(SshAgentRequestKind::Unsupported),
        Ok(AgentRequest::SessionBind {
            host_key_blob,
            session_id,
            signature,
            is_forwarding,
        }) => {
            let (bind_status, host_key_fingerprint) =
                match agent::verify_session_bind(&host_key_blob, &session_id, &signature) {
                    Ok(fp) => (SshBindStatus::Verified, fp),
                    Err(BindError::UnsupportedHostKey) => {
                        (SshBindStatus::UnsupportedHostKey, String::new())
                    }
                    Err(BindError::Invalid) => (SshBindStatus::Invalid, String::new()),
                };
            SshAgentRequest {
                session_id,
                is_forwarding,
                bind_status,
                host_key_fingerprint,
                ..empty_request(SshAgentRequestKind::SessionBind)
            }
        }
        Ok(AgentRequest::Sign {
            key_blob,
            data,
            flags,
        }) => {
            let mut req = SshAgentRequest {
                key_blob,
                flags,
                ..empty_request(SshAgentRequestKind::Sign)
            };
            match agent::sign_purpose(&data) {
                SignPurpose::Login { user, session_id } => {
                    req.purpose = SshSignPurposeKind::Login;
                    req.login_user = user;
                    req.session_id = session_id;
                }
                SignPurpose::SshSig { namespace } => {
                    req.purpose = SshSignPurposeKind::SshSig;
                    req.sshsig_namespace = namespace;
                }
                SignPurpose::Unknown => {}
            }
            req.data = data;
            req
        }
    }
}

fn describe_key(pt: &RecordPlaintext) -> Option<SshAgentKey> {
    if pt.record_type != RecordType::SshKey || pt.trashed_at.is_some() {
        return None;
    }
    let ssh = pt.ssh_key.as_ref()?;
    let mut out = SshAgentKey {
        record_uuid: pt.uuid.clone(),
        title: pt.title.clone(),
        algorithm: String::new(),
        fingerprint: String::new(),
        public_key: String::new(),
        key_blob: Vec::new(),
        usable: false,
        problem: String::new(),
    };
    match agent::load_private_key(&ssh.private_key, ssh.passphrase.as_deref()) {
        Ok(key) => {
            let comment = ssh.comment.clone().unwrap_or_else(|| pt.title.clone());
            out.algorithm = key.algorithm().to_string();
            out.fingerprint = agent::fingerprint(&key);
            out.public_key = agent::public_key_line(&key, &comment).unwrap_or_default();
            match agent::public_key_blob(&key) {
                Ok(blob) => {
                    out.key_blob = blob;
                    out.usable = true;
                }
                Err(e) => out.problem = e.to_string(),
            }
        }
        Err(e) => out.problem = e.to_string(),
    }
    Some(out)
}

/// The vault's SSH key records, usable or not. Requires an unlocked vault.
pub fn ssh_agent_list_keys() -> Result<Vec<SshAgentKey>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
        let mut keys: Vec<SshAgentKey> = stored
            .iter()
            .filter_map(|r| describe_key(&r.plaintext))
            .collect();
        keys.sort_by_key(|k| k.title.to_lowercase());
        Ok(keys)
    })
}

/// `SSH_AGENT_IDENTITIES_ANSWER` for the keys the user chose to offer.
pub fn ssh_agent_identities_answer(keys: Vec<SshAgentKey>) -> Vec<u8> {
    let pairs: Vec<(Vec<u8>, String)> = keys
        .into_iter()
        .filter(|k| k.usable && !k.key_blob.is_empty())
        .map(|k| (k.key_blob, k.title))
        .collect();
    agent::identities_answer(&pairs)
}

/// `SSH_AGENT_FAILURE`.
pub fn ssh_agent_failure() -> Vec<u8> {
    agent::failure()
}

/// `SSH_AGENT_SUCCESS`.
pub fn ssh_agent_success() -> Vec<u8> {
    agent::success()
}

fn agent_error(e: AgentError) -> NexxError {
    NexxError::CryptoError(e.to_string())
}

/// Sign `data` with the SSH key in record `record_uuid` and return the full
/// `SSH_AGENT_SIGN_RESPONSE`. Fails closed unless the record is a live SSH
/// key whose public key is exactly `key_blob`. Call only after the user
/// approved the request.
pub fn ssh_agent_sign(
    record_uuid: String,
    key_blob: Vec<u8>,
    data: Vec<u8>,
) -> Result<Vec<u8>, NexxError> {
    if data.len() > agent::MAX_MESSAGE_LEN {
        return Err(NexxError::InvalidRecord("Data to sign is too large".into()));
    }
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &record_uuid)?;
        if pt.record_type != RecordType::SshKey || pt.trashed_at.is_some() {
            return Err(NexxError::RecordNotFound);
        }
        let ssh = pt.ssh_key.as_ref().ok_or(NexxError::RecordNotFound)?;
        let key = agent::load_private_key(&ssh.private_key, ssh.passphrase.as_deref())
            .map_err(agent_error)?;
        if agent::public_key_blob(&key).map_err(agent_error)? != key_blob {
            return Err(NexxError::CryptoError(
                "The requested key does not match this record".into(),
            ));
        }
        let signature = agent::sign(&key, &data).map_err(agent_error)?;
        Ok(agent::sign_response(&signature))
    })
}
