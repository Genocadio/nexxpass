//! SSH agent core: the OpenSSH agent protocol (draft-miller-ssh-agent) and
//! signing with SSH keys stored in the vault.
//!
//! Everything here is pure: the caller (the macOS socket server, through the
//! Flutter bridge) hands in one agent message without its 4-byte length
//! prefix and gets back the reply body. Private keys are parsed, used and
//! dropped inside this module (`ssh_key::PrivateKey` zeroizes on drop); only
//! public key blobs and signatures leave it.
//!
//! Supported: Ed25519 and ECDSA (P-256, P-384, P-521) keys, plain or
//! passphrase-encrypted OpenSSH format. RSA is rejected (see `Cargo.toml`).
//! The agent is read-only: requests to add, remove or lock keys are refused.

use signature::{Signer, Verifier};
use ssh_key::{Algorithm, EcdsaCurve, HashAlg, PrivateKey, PublicKey, Signature};

/// Message numbers from draft-miller-ssh-agent §6.1.
pub const SSH_AGENT_FAILURE: u8 = 5;
pub const SSH_AGENT_SUCCESS: u8 = 6;
pub const SSH_AGENTC_REQUEST_IDENTITIES: u8 = 11;
pub const SSH_AGENT_IDENTITIES_ANSWER: u8 = 12;
pub const SSH_AGENTC_SIGN_REQUEST: u8 = 13;
pub const SSH_AGENT_SIGN_RESPONSE: u8 = 14;
pub const SSH_AGENTC_EXTENSION: u8 = 27;

/// `SSH_MSG_USERAUTH_REQUEST`, the first byte after the session id in the
/// data `ssh` asks the agent to sign for a login.
const SSH_MSG_USERAUTH_REQUEST: u8 = 50;

/// OpenSSH caps agent messages at 256 KiB; larger frames are refused before
/// they reach this module.
pub const MAX_MESSAGE_LEN: usize = 256 * 1024;

const SESSION_BIND: &str = "session-bind@openssh.com";
const SSHSIG_MAGIC: &[u8] = b"SSHSIG";

/// One parsed agent request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AgentRequest {
    RequestIdentities,
    Sign {
        key_blob: Vec<u8>,
        data: Vec<u8>,
        flags: u32,
    },
    /// `session-bind@openssh.com`: ssh tells the agent which server this
    /// connection is talking to, signed by that server's host key.
    SessionBind {
        host_key_blob: Vec<u8>,
        session_id: Vec<u8>,
        signature: Vec<u8>,
        is_forwarding: bool,
    },
    /// Anything else (add/remove/lock keys, other extensions): refused.
    Unsupported {
        code: u8,
    },
}

/// What a sign request is for, read from the data to be signed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SignPurpose {
    /// An SSH public-key login (`ssh`, `git` over SSH, `scp`, …).
    Login {
        user: String,
        session_id: Vec<u8>,
    },
    /// An `SSHSIG` signature (`ssh-keygen -Y sign`): `namespace` is `git`
    /// for Git commit and tag signing, `file` for files.
    SshSig {
        namespace: String,
    },
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AgentError {
    Malformed(&'static str),
    UnsupportedKey(String),
    BadPassphrase,
    KeyParse(String),
    Sign,
}

impl std::fmt::Display for AgentError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Malformed(what) => write!(f, "malformed agent message: {what}"),
            Self::UnsupportedKey(alg) => write!(f, "unsupported SSH key type: {alg}"),
            Self::BadPassphrase => write!(f, "the SSH key passphrase is missing or wrong"),
            Self::KeyParse(e) => write!(f, "could not read the SSH private key: {e}"),
            Self::Sign => write!(f, "signing failed"),
        }
    }
}

// ── Wire reading / writing (RFC 4251 §5) ────────────────────────────────────

struct Reader<'a> {
    buf: &'a [u8],
}

impl<'a> Reader<'a> {
    fn new(buf: &'a [u8]) -> Self {
        Self { buf }
    }

    fn byte(&mut self) -> Result<u8, AgentError> {
        let (&b, rest) = self
            .buf
            .split_first()
            .ok_or(AgentError::Malformed("truncated byte"))?;
        self.buf = rest;
        Ok(b)
    }

    fn u32(&mut self) -> Result<u32, AgentError> {
        if self.buf.len() < 4 {
            return Err(AgentError::Malformed("truncated uint32"));
        }
        let (head, rest) = self.buf.split_at(4);
        self.buf = rest;
        Ok(u32::from_be_bytes([head[0], head[1], head[2], head[3]]))
    }

    fn string(&mut self) -> Result<&'a [u8], AgentError> {
        let len = self.u32()? as usize;
        if self.buf.len() < len {
            return Err(AgentError::Malformed("truncated string"));
        }
        let (head, rest) = self.buf.split_at(len);
        self.buf = rest;
        Ok(head)
    }

    fn bool(&mut self) -> Result<bool, AgentError> {
        Ok(self.byte()? != 0)
    }

    fn is_empty(&self) -> bool {
        self.buf.is_empty()
    }
}

fn put_u32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_be_bytes());
}

fn put_string(out: &mut Vec<u8>, s: &[u8]) {
    put_u32(out, s.len() as u32);
    out.extend_from_slice(s);
}

// ── Requests ────────────────────────────────────────────────────────────────

/// Parses one agent message (without its length prefix).
pub fn parse_request(msg: &[u8]) -> Result<AgentRequest, AgentError> {
    if msg.len() > MAX_MESSAGE_LEN {
        return Err(AgentError::Malformed("message too large"));
    }
    let mut r = Reader::new(msg);
    let code = r.byte()?;
    match code {
        SSH_AGENTC_REQUEST_IDENTITIES => Ok(AgentRequest::RequestIdentities),
        SSH_AGENTC_SIGN_REQUEST => {
            let key_blob = r.string()?.to_vec();
            let data = r.string()?.to_vec();
            let flags = r.u32()?;
            if !r.is_empty() {
                return Err(AgentError::Malformed("trailing bytes in sign request"));
            }
            Ok(AgentRequest::Sign {
                key_blob,
                data,
                flags,
            })
        }
        SSH_AGENTC_EXTENSION => {
            let name = r.string()?;
            if name != SESSION_BIND.as_bytes() {
                return Ok(AgentRequest::Unsupported { code });
            }
            let host_key_blob = r.string()?.to_vec();
            let session_id = r.string()?.to_vec();
            let signature = r.string()?.to_vec();
            let is_forwarding = r.bool()?;
            Ok(AgentRequest::SessionBind {
                host_key_blob,
                session_id,
                signature,
                is_forwarding,
            })
        }
        other => Ok(AgentRequest::Unsupported { code: other }),
    }
}

/// Reads what a sign request's `data` is for. Never fails: data it does not
/// recognise is [`SignPurpose::Unknown`].
pub fn sign_purpose(data: &[u8]) -> SignPurpose {
    if let Some(rest) = data.strip_prefix(SSHSIG_MAGIC) {
        let mut r = Reader::new(rest);
        if let Ok(ns) = r.string() {
            return SignPurpose::SshSig {
                namespace: String::from_utf8_lossy(ns).into_owned(),
            };
        }
        return SignPurpose::Unknown;
    }
    let mut r = Reader::new(data);
    let parsed = (|| -> Result<SignPurpose, AgentError> {
        let session_id = r.string()?.to_vec();
        if r.byte()? != SSH_MSG_USERAUTH_REQUEST {
            return Err(AgentError::Malformed("not a userauth request"));
        }
        let user = String::from_utf8_lossy(r.string()?).into_owned();
        let _service = r.string()?;
        let method = r.string()?;
        if method != b"publickey" && method != b"publickey-hostbound-v00@openssh.com" {
            return Err(AgentError::Malformed("not a publickey userauth"));
        }
        Ok(SignPurpose::Login { user, session_id })
    })();
    parsed.unwrap_or(SignPurpose::Unknown)
}

/// Why a `session-bind@openssh.com` was not verified.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BindError {
    /// The host key is of a type this agent cannot verify (RSA, DSA, …).
    /// Nothing is known to be wrong: the binding is declined, not distrusted.
    UnsupportedHostKey,
    /// A host key the agent can verify, but the binding is malformed or its
    /// signature does not verify: the connection must not be trusted.
    Invalid,
}

/// Host key algorithms whose signatures this agent verifies.
fn verifiable_host_key(name: &[u8]) -> bool {
    matches!(
        name,
        b"ssh-ed25519" | b"ecdsa-sha2-nistp256" | b"ecdsa-sha2-nistp384" | b"ecdsa-sha2-nistp521"
    )
}

/// Checks a `session-bind@openssh.com` request: the host key must have
/// signed the session id. Returns the host key's SHA-256 fingerprint.
pub fn verify_session_bind(
    host_key_blob: &[u8],
    session_id: &[u8],
    signature: &[u8],
) -> Result<String, BindError> {
    // The key blob starts with its algorithm name. RSA server host keys are
    // common (older servers, corporate bastions) and must not be mistaken
    // for a forged binding.
    let algorithm = Reader::new(host_key_blob)
        .string()
        .map_err(|_| BindError::Invalid)?;
    if !verifiable_host_key(algorithm) {
        return Err(BindError::UnsupportedHostKey);
    }
    let host_key = PublicKey::from_bytes(host_key_blob).map_err(|_| BindError::Invalid)?;
    let sig = Signature::try_from(signature).map_err(|_| BindError::Invalid)?;
    Verifier::verify(&host_key, session_id, &sig).map_err(|_| BindError::Invalid)?;
    Ok(host_key.fingerprint(HashAlg::Sha256).to_string())
}

// ── Replies ─────────────────────────────────────────────────────────────────

pub fn failure() -> Vec<u8> {
    vec![SSH_AGENT_FAILURE]
}

pub fn success() -> Vec<u8> {
    vec![SSH_AGENT_SUCCESS]
}

/// `SSH_AGENT_IDENTITIES_ANSWER` for `(public key blob, comment)` pairs.
pub fn identities_answer(keys: &[(Vec<u8>, String)]) -> Vec<u8> {
    let mut out = vec![SSH_AGENT_IDENTITIES_ANSWER];
    put_u32(&mut out, keys.len() as u32);
    for (blob, comment) in keys {
        put_string(&mut out, blob);
        put_string(&mut out, comment.as_bytes());
    }
    out
}

/// `SSH_AGENT_SIGN_RESPONSE` around an SSH signature blob.
pub fn sign_response(signature_blob: &[u8]) -> Vec<u8> {
    let mut out = vec![SSH_AGENT_SIGN_RESPONSE];
    put_string(&mut out, signature_blob);
    out
}

// ── Keys ────────────────────────────────────────────────────────────────────

/// Parses an OpenSSH private key, decrypting it with `passphrase` when it is
/// encrypted, and rejects key types the agent does not sign with.
pub fn load_private_key(pem: &str, passphrase: Option<&str>) -> Result<PrivateKey, AgentError> {
    let key =
        PrivateKey::from_openssh(pem.trim()).map_err(|e| AgentError::KeyParse(e.to_string()))?;
    let key = if key.is_encrypted() {
        let pass = passphrase
            .filter(|p| !p.is_empty())
            .ok_or(AgentError::BadPassphrase)?;
        key.decrypt(pass).map_err(|_| AgentError::BadPassphrase)?
    } else {
        key
    };
    match key.algorithm() {
        Algorithm::Ed25519
        | Algorithm::Ecdsa {
            curve: EcdsaCurve::NistP256 | EcdsaCurve::NistP384 | EcdsaCurve::NistP521,
        } => Ok(key),
        other => Err(AgentError::UnsupportedKey(other.to_string())),
    }
}

/// The key's public half in wire format (what `ssh` sends as the key blob).
pub fn public_key_blob(key: &PrivateKey) -> Result<Vec<u8>, AgentError> {
    key.public_key()
        .to_bytes()
        .map_err(|e| AgentError::KeyParse(e.to_string()))
}

/// `SHA256:…` fingerprint, as `ssh-keygen -l` prints it.
pub fn fingerprint(key: &PrivateKey) -> String {
    key.public_key().fingerprint(HashAlg::Sha256).to_string()
}

/// `ssh-ed25519 AAAA… comment` line for `authorized_keys`.
pub fn public_key_line(key: &PrivateKey, comment: &str) -> Result<String, AgentError> {
    let mut public = key.public_key().clone();
    public.set_comment(comment);
    public
        .to_openssh()
        .map_err(|e| AgentError::KeyParse(e.to_string()))
}

/// Signs `data` and returns the SSH signature blob. `flags` only select RSA
/// hash variants, which this agent does not offer, so they are ignored.
pub fn sign(key: &PrivateKey, data: &[u8]) -> Result<Vec<u8>, AgentError> {
    let sig: Signature = key.try_sign(data).map_err(|_| AgentError::Sign)?;
    Vec::<u8>::try_from(sig).map_err(|_| AgentError::Sign)
}
