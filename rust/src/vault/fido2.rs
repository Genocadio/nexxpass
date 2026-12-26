//! Pure WebAuthn/FIDO2 authenticator engine for passkeys.
//!
//! Spec: WebAuthn Level 2 (https://www.w3.org/TR/webauthn-2/). This module
//! produces and consumes bytes only — no storage, no I/O, no session. The
//! caller (api layer) owns persistence and user verification; this engine
//! owns key generation, CBOR/COSE encoding, authenticator data, client data
//! and ECDSA (ES256) signing.
//!
//! Attestation format is `"none"`: NexxPass is a software platform
//! authenticator, so the attestation statement is empty and Relying Parties
//! that require a hardware attestation format will not accept these
//! credentials — the standard trade-off for third-party passkey managers
//! (Bitwarden ships the same).
//!
//! The two CBOR structures this engine emits (COSE_Key for EC2/P-256 and the
//! `"none"` attestation object) have fixed shape, so they are encoded by hand
//! for deterministic output rather than through a general CBOR serializer.
//!
//! Private keys never leave this layer as anything but the 32-byte scalar
//! the caller stores sealed inside the vault DEK envelope; signatures are
//! ASN.1 DER, as the WebAuthn ES256 profile requires.

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use p256::ecdsa::{signature::Signer, Signature, SigningKey};
use p256::SecretKey;
use rand::RngCore;
use serde_json::{json, Value as Json};
use sha2::{Digest, Sha256};

use crate::errors::NexxError;

/// User-present flag in authenticator data.
pub const FLAG_UP: u8 = 0x01;
/// User-verified flag in authenticator data.
pub const FLAG_UV: u8 = 0x04;
/// Backup-eligible flag in authenticator data (WebAuthn Level 2/3 multi-device passkeys).
pub const FLAG_BE: u8 = 0x08;
/// Backup-state flag in authenticator data (WebAuthn Level 2/3 synced/exportable passkeys).
pub const FLAG_BS: u8 = 0x10;
/// Attested-credential-data flag in authenticator data.
pub const FLAG_AT: u8 = 0x40;

/// Credential id length in bytes (128-bit, the WebAuthn minimum).
const CREDENTIAL_ID_LEN: usize = 32;
/// NexxPass's AAGUID, `f73cfca6-65db-4109-b343-2fd549433015`: the 16 bytes
/// in attested credential data that tell a site which authenticator made a
/// passkey, so its account page can show "NexxPass" beside it rather than an
/// unknown key. It identifies the product, never a user or device: every
/// NexxPass install reports the same value, and attestation stays `none`.
/// Fixed for good once shipped; sites key their labels on it.
pub const AAGUID: [u8; 16] = [
    0xf7, 0x3c, 0xfc, 0xa6, 0x65, 0xdb, 0x41, 0x09, 0xb3, 0x43, 0x2f, 0xd5, 0x49, 0x43, 0x30, 0x15,
];

/// [`AAGUID`] in its usual written form.
pub const AAGUID_STR: &str = "f73cfca6-65db-4109-b343-2fd549433015";

// ── base64url ────────────────────────────────────────────────────────────────

/// base64url (RFC 4648 §5) without padding — the encoding WebAuthn uses for
/// every byte string that crosses the JSON boundary.
pub fn b64u_encode(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

/// Decodes base64url, tolerating padded input (some Android clients send
/// `=`-padded base64url despite the spec).
pub fn b64u_decode(s: &str) -> Result<Vec<u8>, NexxError> {
    let trimmed = s.trim_end_matches('=');
    URL_SAFE_NO_PAD
        .decode(trimmed)
        .map_err(|_| NexxError::InvalidRecord("invalid base64url encoding".into()))
}

/// Canonical WebAuthn RP IDs use DNS host spelling: surrounding whitespace
/// and DNS case differences do not identify a different relying party.
pub fn canonical_rp_id(rp_id: &str) -> String {
    rp_id.trim().trim_end_matches('.').to_ascii_lowercase()
}

// ── Importing key material from other managers ──────────────────────────────

/// Imports P-256 private-key material from another manager's export and
/// returns the raw 32-byte scalar — the exact shape [generate_credential]
/// mints and [perform_assertion] signs with.
///
/// Exports encode the key in one of three shapes, in base64url *or*
/// standard base64: a raw 32-byte scalar, a SEC1 `04 20 ‖ scalar` blob, or
/// a PKCS8 DER `ECPrivateKey` (what WebAuthn `exportKey("pkcs8")` produces
/// and Bitwarden's plaintext exports carry as `keyValue`).
pub fn import_p256_scalar(encoded: &str) -> Result<Vec<u8>, NexxError> {
    let bytes = decode_export_key(encoded)?;
    if bytes.len() == 32 {
        return validate_scalar(&bytes);
    }
    if bytes.len() == 34 && bytes[0] == 0x04 && bytes[1] == 0x20 {
        return validate_scalar(&bytes[2..34]);
    }
    if bytes.first() == Some(&0x30) {
        // PKCS8 wraps an ECPrivateKey whose scalar sits in an OCTET STRING
        // of length 32 — the first `04 20` in the structure, before the
        // optional public key. Random `04 20` inside key coordinates can
        // only occur later, and a wrong candidate fails scalar validation.
        for i in 0..bytes.len().saturating_sub(33) {
            if bytes[i] == 0x04 && bytes[i + 1] == 0x20 {
                if let Ok(scalar) = validate_scalar(&bytes[i + 2..i + 34]) {
                    return Ok(scalar);
                }
            }
        }
    }
    Err(NexxError::CryptoError(
        "unsupported P-256 private key encoding".into(),
    ))
}

/// Derives the COSE public half from an imported scalar, so a record built
/// from an export carries the same `public_key_cose` a local registration
/// would.
pub fn cose_from_scalar(scalar: &[u8]) -> Result<Vec<u8>, NexxError> {
    let secret = SecretKey::from_slice(scalar)
        .map_err(|e| NexxError::CryptoError(format!("p256 load: {e}")))?;
    let signing_key = SigningKey::from(secret);
    let verifying_key = signing_key.verifying_key();
    let encoded = verifying_key.to_encoded_point(false);
    let bytes = encoded.as_bytes(); // 0x04 ‖ x(32) ‖ y(32)
    if bytes.len() != 65 {
        return Err(NexxError::CryptoError("unexpected p256 point size".into()));
    }
    cose_ec2_public_key(&bytes[1..33], &bytes[33..65])
}

/// Wraps a raw 32-byte P-256 scalar in an unencrypted PKCS#8 `ECPrivateKey`
/// DER structure — the encoding the FIDO Credential Exchange Format
/// mandates for passkey `key` fields (`b64url(PKCS#8 DER)`), so credentials
/// exported from NexxPass import into Bitwarden, 1Password, Google
/// Password Manager and the rest unchanged. The inverse of
/// [`import_p256_scalar`].
pub fn pkcs8_from_scalar(scalar: &[u8]) -> Result<Vec<u8>, NexxError> {
    let secret = SecretKey::from_slice(scalar)
        .map_err(|e| NexxError::CryptoError(format!("p256 load: {e}")))?;
    let signing_key = SigningKey::from(secret);
    let encoded = signing_key.verifying_key().to_encoded_point(false);

    let mut ec_key = vec![0x02, 0x01, 0x00]; // version INTEGER 0
    ec_key.extend(der_tlv(0x04, scalar)); // OCTET STRING privateKey
    let mut bit_string = vec![0x00]; // zero unused bits
    bit_string.extend_from_slice(encoded.as_bytes()); // 0x04 ‖ x ‖ y
    let mut key_bit_string = der_tlv(0x03, &bit_string);
    let mut public_key_ctx = vec![0xa0];
    public_key_ctx.extend(der_len(key_bit_string.len()));
    public_key_ctx.append(&mut key_bit_string);
    ec_key.append(&mut public_key_ctx);
    let inner = der_tlv(0x30, &ec_key);

    let algorithm_id = der_tlv(
        0x30,
        &[
            0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, // id-ecPublicKey
            0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, // prime256v1
        ],
    );
    let mut content = vec![0x02, 0x01, 0x00];
    content.extend(algorithm_id);
    content.extend(der_tlv(0x04, &inner));
    Ok(der_tlv(0x30, &content))
}

/// DER length encoding. A P-256 PKCS#8 structure is ~138 bytes, so both the
/// short and the single-byte long form occur.
fn der_len(n: usize) -> Vec<u8> {
    if n < 128 {
        vec![n as u8]
    } else {
        vec![0x81, n as u8]
    }
}

fn der_tlv(tag: u8, contents: &[u8]) -> Vec<u8> {
    let mut v = vec![tag];
    v.extend(der_len(contents.len()));
    v.extend_from_slice(contents);
    v
}

fn validate_scalar(candidate: &[u8]) -> Result<Vec<u8>, NexxError> {
    SecretKey::from_slice(candidate)
        .map(|_| candidate.to_vec())
        .map_err(|e| NexxError::CryptoError(format!("p256 key import: {e}")))
}

/// Decodes key material in base64url *or* standard base64 — exports
/// disagree on the alphabet and the padding.
fn decode_export_key(encoded: &str) -> Result<Vec<u8>, NexxError> {
    let trimmed = encoded.trim();
    if let Ok(bytes) = b64u_decode(trimmed) {
        return Ok(bytes);
    }
    use base64::engine::general_purpose::STANDARD_NO_PAD;
    STANDARD_NO_PAD
        .decode(trimmed.trim_end_matches('='))
        .map_err(|_| NexxError::CryptoError("private key is not valid base64".into()))
}

// ── Minimal CBOR encoding (deterministic, for the two fixed structures) ─────

fn cbor_uint(out: &mut Vec<u8>, n: u64) {
    if n < 24 {
        out.push(n as u8);
    } else if n < u8::MAX as u64 + 1 {
        out.push(0x18);
        out.push(n as u8);
    } else if n < u16::MAX as u64 + 1 {
        out.push(0x19);
        out.extend_from_slice(&(n as u16).to_be_bytes());
    } else {
        out.push(0x1a);
        out.extend_from_slice(&(n as u32).to_be_bytes());
    }
}

/// Encodes a CBOR negative integer. CBOR stores `-1 - n` in the value bits,
/// so the argument is the absolute value below zero: `cbor_neg(out, 6)`
/// emits `-7`.
fn cbor_neg(out: &mut Vec<u8>, n: u64) {
    if n < 24 {
        out.push(0x20 | n as u8);
    } else if n < u8::MAX as u64 + 1 {
        out.push(0x38);
        out.push(n as u8);
    } else if n < u16::MAX as u64 + 1 {
        out.push(0x39);
        out.extend_from_slice(&(n as u16).to_be_bytes());
    } else {
        out.push(0x3a);
        out.extend_from_slice(&(n as u32).to_be_bytes());
    }
}

fn cbor_bytes(out: &mut Vec<u8>, bytes: &[u8]) {
    let n = bytes.len();
    if n < 24 {
        out.push(0x40 | n as u8);
    } else if n < 256 {
        out.push(0x58);
        out.push(n as u8);
    } else {
        out.push(0x59);
        out.extend_from_slice(&(n as u16).to_be_bytes());
    }
    out.extend_from_slice(bytes);
}

fn cbor_text(out: &mut Vec<u8>, s: &str) {
    let n = s.len();
    if n < 24 {
        out.push(0x60 | n as u8);
    } else if n < 256 {
        out.push(0x78);
        out.push(n as u8);
    } else {
        out.push(0x79);
        out.extend_from_slice(&(n as u16).to_be_bytes());
    }
    out.extend_from_slice(s.as_bytes());
}

fn cbor_map_header(out: &mut Vec<u8>, pairs: u64) {
    if pairs < 24 {
        out.push(0xa0 | pairs as u8);
    } else {
        out.push(0xb8);
        out.push(pairs as u8);
    }
}

// ── Request-option parsing ───────────────────────────────────────────────────

/// Parsed `PublicKeyCredentialCreationOptions` (WebAuthn §5.5.3).
#[derive(Debug, Clone)]
pub struct ParsedCreationOptions {
    pub rp_id: String,
    pub rp_name: Option<String>,
    pub user_id: Vec<u8>,
    pub user_name: Option<String>,
    pub user_display_name: Option<String>,
    pub challenge: Vec<u8>,
    pub exclude_credential_ids: Vec<Vec<u8>>,
    /// `"required"`, `"preferred"` or `"discouraged"`.
    pub user_verification: String,
    /// `"required"`, `"preferred"` or `"discouraged"`.
    pub resident_key: String,
    /// Explicit proof of user verification (biometric or vault master-auth).
    pub user_verified: bool,
    /// The `prf` extension, when the site asked for it.
    pub prf: Option<PrfRequest>,
}

/// Parsed `PublicKeyCredentialRequestOptions` (WebAuthn §5.5.4).
#[derive(Debug, Clone)]
pub struct ParsedAssertionOptions {
    pub rp_id: String,
    pub challenge: Vec<u8>,
    pub allow_credential_ids: Vec<Vec<u8>>,
    /// `"required"`, `"preferred"` or `"discouraged"`.
    pub user_verification: String,
    /// Explicit proof of user verification (biometric or vault master-auth).
    pub user_verified: bool,
    /// The `prf` extension, when the site asked for it.
    pub prf: Option<PrfRequest>,
}

/// The platform hands us the bare options object; some wrappers nest it
/// under `"publicKey"`. Accept both, preserving top-level fields like `userVerified`.
fn unwrap_options(v: Json) -> Json {
    match v.get("publicKey") {
        Some(inner) if inner.is_object() => {
            let mut unwrapped = inner.clone();
            if let Some(uv) = v.get("userVerified") {
                if unwrapped.get("userVerified").is_none() {
                    if let Some(m) = unwrapped.as_object_mut() {
                        m.insert("userVerified".to_string(), uv.clone());
                    }
                }
            }
            unwrapped
        }
        _ => v,
    }
}

fn parse_uv(v: &Json) -> String {
    v.get("userVerification")
        .and_then(Json::as_str)
        .unwrap_or("preferred")
        .to_string()
}

fn parse_verified_state(v: &Json) -> bool {
    v.get("userVerified")
        .and_then(Json::as_bool)
        .unwrap_or(false)
}

/// COSE algorithm id of ES256, the only key type NexxPass creates.
pub const COSE_ALG_ES256: i64 = -7;

/// Whether the site accepts the one key type NexxPass creates. An empty or
/// missing `pubKeyCredParams` means the WebAuthn default (ES256 and RS256);
/// otherwise a `public-key` entry with `alg` -7 must be listed. Without
/// one, a credential created here would be rejected by the site and live on
/// in the vault, useless: the request is refused so the browser or system
/// offers another authenticator.
fn offers_es256(options: &Json) -> bool {
    match options.get("pubKeyCredParams").and_then(Json::as_array) {
        None => true,
        Some(params) if params.is_empty() => true,
        Some(params) => params.iter().any(|p| {
            p.get("type").and_then(Json::as_str).unwrap_or("public-key") == "public-key"
                && p.get("alg").and_then(Json::as_i64) == Some(COSE_ALG_ES256)
        }),
    }
}

/// Parses a `PublicKeyCredentialCreationOptions` JSON document.
pub fn parse_creation_options(request_json: &str) -> Result<ParsedCreationOptions, NexxError> {
    let v: Json = serde_json::from_str(request_json)
        .map_err(|_| NexxError::InvalidRecord("creation options are not valid JSON".into()))?;
    let v = unwrap_options(v);

    let rp = v
        .get("rp")
        .and_then(Json::as_object)
        .ok_or_else(|| NexxError::InvalidRecord("missing rp".into()))?;
    let rp_id = canonical_rp_id(
        rp.get("id")
            .and_then(Json::as_str)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| NexxError::InvalidRecord("missing rp.id".into()))?,
    );
    let rp_name = rp.get("name").and_then(Json::as_str).map(String::from);

    let user = v
        .get("user")
        .and_then(Json::as_object)
        .ok_or_else(|| NexxError::InvalidRecord("missing user".into()))?;
    let user_id = user
        .get("id")
        .and_then(Json::as_str)
        .map(b64u_decode)
        .transpose()?
        .ok_or_else(|| NexxError::InvalidRecord("missing user.id".into()))?;
    let user_name = user.get("name").and_then(Json::as_str).map(String::from);
    let user_display_name = user
        .get("displayName")
        .and_then(Json::as_str)
        .map(String::from);

    let challenge = v
        .get("challenge")
        .and_then(Json::as_str)
        .map(b64u_decode)
        .transpose()?
        .ok_or_else(|| NexxError::InvalidRecord("missing challenge".into()))?;

    if !offers_es256(&v) {
        return Err(NexxError::InvalidRecord(
            "the site does not accept ES256 passkeys".into(),
        ));
    }

    let exclude_credential_ids = v
        .get("excludeCredentials")
        .and_then(Json::as_array)
        .map(|list| {
            list.iter()
                .filter_map(|c| c.get("id").and_then(Json::as_str))
                .filter_map(|id| b64u_decode(id).ok())
                .collect()
        })
        .unwrap_or_default();

    let (user_verification, resident_key) = match v.get("authenticatorSelection") {
        Some(sel) => {
            let uv = parse_uv(sel);
            let rk = sel
                .get("residentKey")
                .and_then(Json::as_str)
                .map(String::from)
                .or_else(|| {
                    sel.get("requireResidentKey")
                        .and_then(Json::as_bool)
                        .map(|b| if b { "required" } else { "discouraged" }.to_string())
                })
                .unwrap_or_else(|| "preferred".to_string());
            (uv, rk)
        }
        None => (parse_uv(&v), "preferred".to_string()),
    };
    let user_verified = parse_verified_state(&v);
    let prf = parse_prf(&v)?;

    Ok(ParsedCreationOptions {
        rp_id,
        rp_name,
        user_id,
        user_name,
        user_display_name,
        challenge,
        exclude_credential_ids,
        user_verification,
        resident_key,
        user_verified,
        prf,
    })
}

/// Parses a `PublicKeyCredentialRequestOptions` JSON document.
pub fn parse_assertion_options(request_json: &str) -> Result<ParsedAssertionOptions, NexxError> {
    let v: Json = serde_json::from_str(request_json)
        .map_err(|_| NexxError::InvalidRecord("assertion options are not valid JSON".into()))?;
    let v = unwrap_options(v);

    let rp_id = canonical_rp_id(
        v.get("rpId")
            .and_then(Json::as_str)
            .filter(|s| !s.is_empty())
            .ok_or_else(|| NexxError::InvalidRecord("missing rpId".into()))?,
    );
    let challenge = v
        .get("challenge")
        .and_then(Json::as_str)
        .map(b64u_decode)
        .transpose()?
        .ok_or_else(|| NexxError::InvalidRecord("missing challenge".into()))?;
    let allow_credential_ids = v
        .get("allowCredentials")
        .and_then(Json::as_array)
        .map(|list| {
            list.iter()
                .filter_map(|c| c.get("id").and_then(Json::as_str))
                .filter_map(|id| b64u_decode(id).ok())
                .collect()
        })
        .unwrap_or_default();
    let user_verification = parse_uv(&v);
    let user_verified = parse_verified_state(&v);
    let prf = parse_prf(&v)?;

    Ok(ParsedAssertionOptions {
        rp_id,
        challenge,
        allow_credential_ids,
        user_verification,
        user_verified,
        prf,
    })
}

// ── PRF (WebAuthn §10.1.4 over CTAP2 hmac-secret) ───────────────────────────
//
// A site asks for `extensions.prf` to derive keys from a passkey (to encrypt
// its own data end to end). NexxPass is both the client and the authenticator
// here, so it does both halves itself:
//   salt   = SHA-256("WebAuthn PRF" ‖ 0x00 ‖ input)        (client)
//   output = HMAC-SHA256(credential secret, salt)           (hmac-secret)
// Each passkey holds two random 32-byte secrets, one for ceremonies with user
// verification and one without, as CTAP2 and the Credential Exchange Format
// (`hmacCredentials`) do. Results are only given after user verification, so
// only the with-UV secret is used; the other is kept for export fidelity.

/// Length of each PRF credential secret.
pub const PRF_SECRET_LEN: usize = 32;

/// One `prf.eval` value: `first`, and an optional `second`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PrfEval {
    pub first: Vec<u8>,
    pub second: Option<Vec<u8>>,
}

/// The `prf` extension input. Present (even empty) means the site asked;
/// at create that alone answers `enabled`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PrfRequest {
    pub eval: Option<PrfEval>,
    /// `evalByCredential`: raw credential id → inputs for that credential.
    pub eval_by_credential: Vec<(Vec<u8>, PrfEval)>,
}

impl PrfRequest {
    /// The inputs for `credential_id`: its own entry first, else `eval`.
    pub fn inputs_for(&self, credential_id: &[u8]) -> Option<&PrfEval> {
        self.eval_by_credential
            .iter()
            .find(|(id, _)| id.as_slice() == credential_id)
            .map(|(_, e)| e)
            .or(self.eval.as_ref())
    }
}

fn parse_prf_eval(v: &Json) -> Result<Option<PrfEval>, NexxError> {
    let Some(obj) = v.as_object() else {
        return Ok(None);
    };
    let first = obj
        .get("first")
        .and_then(Json::as_str)
        .ok_or_else(|| NexxError::InvalidRecord("prf eval needs first".into()))?;
    let second = obj
        .get("second")
        .and_then(Json::as_str)
        .map(b64u_decode)
        .transpose()?;
    Ok(Some(PrfEval {
        first: b64u_decode(first)?,
        second,
    }))
}

fn parse_prf(options: &Json) -> Result<Option<PrfRequest>, NexxError> {
    let Some(prf) = options.get("extensions").and_then(|e| e.get("prf")) else {
        return Ok(None);
    };
    if !prf.is_object() {
        return Ok(None);
    }
    let eval = match prf.get("eval") {
        Some(e) => parse_prf_eval(e)?,
        None => None,
    };
    let mut eval_by_credential = Vec::new();
    if let Some(map) = prf.get("evalByCredential").and_then(Json::as_object) {
        for (id, e) in map {
            // WebAuthn: a key that isn't valid base64url is a SyntaxError.
            let raw = b64u_decode(id)?;
            if let Some(e) = parse_prf_eval(e)? {
                eval_by_credential.push((raw, e));
            }
        }
    }
    Ok(Some(PrfRequest {
        eval,
        eval_by_credential,
    }))
}

/// A fresh random PRF credential secret.
pub fn generate_prf_secret() -> Vec<u8> {
    let mut secret = vec![0u8; PRF_SECRET_LEN];
    rand::rngs::OsRng.fill_bytes(&mut secret);
    secret
}

/// The client half: the salt WebAuthn hands hmac-secret for one input.
pub fn prf_salt(input: &[u8]) -> [u8; 32] {
    let mut h = Sha256::new();
    h.update(b"WebAuthn PRF");
    h.update([0u8]);
    h.update(input);
    h.finalize().into()
}

/// One PRF output: HMAC-SHA256(secret, prf_salt(input)).
pub fn prf_output(secret: &[u8], input: &[u8]) -> Result<[u8; 32], NexxError> {
    use hmac::{Hmac, Mac};
    let mut mac = <Hmac<Sha256> as Mac>::new_from_slice(secret)
        .map_err(|e| NexxError::CryptoError(format!("prf hmac: {e}")))?;
    mac.update(&prf_salt(input));
    Ok(mac.finalize().into_bytes().into())
}

/// `{first, second?}` as base64url, the JSON form of `prf.results`.
pub fn prf_results_json(secret: &[u8], eval: &PrfEval) -> Result<Json, NexxError> {
    let mut out = serde_json::Map::new();
    out.insert(
        "first".into(),
        json!(b64u_encode(&prf_output(secret, &eval.first)?)),
    );
    if let Some(second) = &eval.second {
        out.insert(
            "second".into(),
            json!(b64u_encode(&prf_output(secret, second)?)),
        );
    }
    Ok(Json::Object(out))
}

/// `clientExtensionResults` for a create. `secret` is the new passkey's
/// with-UV PRF secret; results are only computed when the user was verified.
pub fn creation_extension_results(
    request: Option<&PrfRequest>,
    secret: &[u8],
    credential_id: &[u8],
    user_verified: bool,
) -> Result<Json, NexxError> {
    let Some(req) = request else {
        return Ok(json!({}));
    };
    let mut prf = serde_json::Map::new();
    prf.insert("enabled".into(), json!(true));
    if user_verified {
        if let Some(eval) = req.inputs_for(credential_id) {
            prf.insert("results".into(), prf_results_json(secret, eval)?);
        }
    }
    Ok(json!({ "prf": prf }))
}

/// `clientExtensionResults` for an assertion. Empty unless the site asked,
/// the passkey has a PRF secret, and the user was verified: a site must not
/// get key material from a mere tap.
pub fn assertion_extension_results(
    request: Option<&PrfRequest>,
    secret: Option<&[u8]>,
    credential_id: &[u8],
    user_verified: bool,
) -> Result<Json, NexxError> {
    let (Some(req), Some(secret), true) = (request, secret, user_verified) else {
        return Ok(json!({}));
    };
    match req.inputs_for(credential_id) {
        Some(eval) => Ok(json!({ "prf": { "results": prf_results_json(secret, eval)? } })),
        None => Ok(json!({})),
    }
}

// ── Key generation & COSE ────────────────────────────────────────────────────

/// Fixed X.509 SubjectPublicKeyInfo header for P-256 (secp256r1 / prime256v1).
/// SEQUENCE (89) { SEQUENCE (19) { OID id-ecPublicKey, OID prime256v1 }, BIT STRING (66) { 0 unused, 0x04 ‖ x ‖ y } }
pub const P256_SPKI_PREFIX: [u8; 26] = [
    0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a,
    0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
];

pub fn spki_from_uncompressed_point(uncompressed: &[u8]) -> Vec<u8> {
    let mut spki = Vec::with_capacity(26 + uncompressed.len());
    spki.extend_from_slice(&P256_SPKI_PREFIX);
    spki.extend_from_slice(uncompressed);
    spki
}

/// A freshly generated passkey credential: the raw material the caller
/// stores, plus the public-key encoding the response and vault need.
#[derive(Debug, Clone)]
pub struct GeneratedCredential {
    pub credential_id: Vec<u8>,
    /// 32-byte P-256 scalar. The caller seals this inside the record.
    pub private_key: Vec<u8>,
    /// CBOR COSE_Key (EC2 / P-256 / ES256) of the public half.
    pub public_key_cose: Vec<u8>,
    /// DER-encoded SubjectPublicKeyInfo (SPKI).
    pub public_key_spki: Vec<u8>,
}

/// Generates a fresh ES256 credential with a random 128-bit credential id.
pub fn generate_credential() -> Result<GeneratedCredential, NexxError> {
    let mut scalar = [0u8; 32];
    rand::rngs::OsRng.fill_bytes(&mut scalar);
    let secret = SecretKey::from_slice(&scalar)
        .map_err(|e| NexxError::CryptoError(format!("p256 keygen: {e}")))?;

    let signing_key = SigningKey::from(secret);
    let verifying_key = signing_key.verifying_key();
    let encoded = verifying_key.to_encoded_point(false);
    let bytes = encoded.as_bytes(); // 0x04 ‖ x(32) ‖ y(32)
    if bytes.len() != 65 {
        return Err(NexxError::CryptoError("unexpected p256 point size".into()));
    }
    let public_key_cose = cose_ec2_public_key(&bytes[1..33], &bytes[33..65])?;
    let public_key_spki = spki_from_uncompressed_point(bytes);

    let mut credential_id = [0u8; CREDENTIAL_ID_LEN];
    rand::rngs::OsRng.fill_bytes(&mut credential_id);

    Ok(GeneratedCredential {
        credential_id: credential_id.to_vec(),
        private_key: scalar.to_vec(),
        public_key_cose,
        public_key_spki,
    })
}

/// COSE_Key (RFC 8152 §7.1, EC2 / P-256) CBOR map:
/// `{1: 2, 3: -7, -1: 1, -2: x, -3: y}` — kty=EC2, alg=ES256, crv=P-256.
fn cose_ec2_public_key(x: &[u8], y: &[u8]) -> Result<Vec<u8>, NexxError> {
    if x.len() != 32 || y.len() != 32 {
        return Err(NexxError::CryptoError(
            "P-256 coordinates must be 32 bytes".into(),
        ));
    }
    let mut out = Vec::with_capacity(77);
    cbor_map_header(&mut out, 5);
    cbor_uint(&mut out, 1); // kty
    cbor_uint(&mut out, 2); //   EC2
    cbor_uint(&mut out, 3); // alg
    cbor_neg(&mut out, 6); //   ES256 (-7)
    cbor_neg(&mut out, 0); // crv
    cbor_uint(&mut out, 1); //   P-256
    cbor_neg(&mut out, 1); // x
    cbor_bytes(&mut out, x);
    cbor_neg(&mut out, 2); // y
    cbor_bytes(&mut out, y);
    Ok(out)
}

// ── Authenticator data & client data ─────────────────────────────────────────

/// SHA-256 of the relying party id — the rpIdHash authData leads with.
pub fn rp_id_hash(rp_id: &str) -> [u8; 32] {
    Sha256::digest(rp_id.as_bytes()).into()
}

/// Builds authenticator data (WebAuthn §6.1):
/// `rpIdHash(32) ‖ flags(1) ‖ signCount(4, BE) ‖ [attestedCredentialData]`.
///
/// `attested` is `Some((credential_id, cose_public_key))` when the AT flag
/// must be set (registration), `None` for assertions.
pub fn build_auth_data(
    rp_hash: &[u8; 32],
    flags: u8,
    sign_count: u32,
    attested: Option<(&[u8], &[u8])>,
) -> Vec<u8> {
    let mut d = Vec::with_capacity(37 + 16 + 2 + CREDENTIAL_ID_LEN + 128);
    d.extend_from_slice(rp_hash);
    d.push(flags);
    d.extend_from_slice(&sign_count.to_be_bytes());
    if let Some((credential_id, cose)) = attested {
        d.extend_from_slice(&AAGUID);
        d.extend_from_slice(&(credential_id.len() as u16).to_be_bytes());
        d.extend_from_slice(credential_id);
        d.extend_from_slice(cose);
    }
    d
}

/// Normalizes a WebAuthn origin string so that HTTP(S) origins have no
/// trailing slash and no default port (`:443` for `https`, `:80` for `http`),
/// while `android:apk-key-hash:...` origins are preserved unchanged.
pub fn normalize_origin(origin: &str) -> String {
    let trimmed = origin.trim();
    if trimmed.starts_with("android:apk-key-hash:") {
        return trimmed.to_string();
    }
    let without_slash = trimmed.trim_end_matches('/');
    if let Some(rest) = without_slash.strip_prefix("https://") {
        let host = rest.strip_suffix(":443").unwrap_or(rest);
        return format!("https://{}", host.to_ascii_lowercase());
    }
    if let Some(rest) = without_slash.strip_prefix("http://") {
        let host = rest.strip_suffix(":80").unwrap_or(rest);
        return format!("http://{}", host.to_ascii_lowercase());
    }
    without_slash.to_string()
}

/// Builds clientDataJSON (WebAuthn §5.8.8). Key order is not significant;
/// serde_json's map ordering (alphabetical) is fine.
pub fn build_client_data_json(
    typ: &str,
    challenge_b64u: &str,
    origin: &str,
) -> Result<Vec<u8>, NexxError> {
    let normalized_origin = normalize_origin(origin);
    let v = json!({
        "type": typ,
        "challenge": challenge_b64u,
        "origin": normalized_origin,
        "crossOrigin": false,
    });
    serde_json::to_vec(&v).map_err(Into::into)
}

/// SHA-256 over clientDataJSON — the digest ECDSA signs alongside authData.
pub fn client_data_hash(client_data_json: &[u8]) -> [u8; 32] {
    Sha256::digest(client_data_json).into()
}

// ── Attestation & assertion ──────────────────────────────────────────────────

/// Output of a registration (create) ceremony.
#[derive(Debug, Clone)]
pub struct RegistrationOutput {
    pub credential_id: Vec<u8>,
    /// 32-byte P-256 scalar to store sealed in the record.
    pub private_key: Vec<u8>,
    pub public_key_cose: Vec<u8>,
    pub client_data_json: Vec<u8>,
    /// CBOR attestation object, format `"none"`.
    pub attestation_object: Vec<u8>,
    /// Raw authenticator data bytes (WebAuthn Level 3).
    pub authenticator_data: Vec<u8>,
    /// DER-encoded SubjectPublicKeyInfo (SPKI).
    pub public_key_spki: Vec<u8>,
}

/// Output of an authentication (assertion) ceremony.
#[derive(Debug, Clone)]
pub struct AssertionOutput {
    pub client_data_json: Vec<u8>,
    pub authenticator_data: Vec<u8>,
    /// ASN.1 DER ECDSA signature over `authData ‖ SHA-256(clientDataJSON)`.
    pub signature: Vec<u8>,
    pub sign_count: u32,
}

/// Attestation object (WebAuthn §6.5.4): `{fmt: "none", attStmt: {}, authData}`.
fn build_attestation_object(auth_data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(32 + auth_data.len());
    cbor_map_header(&mut out, 3);
    cbor_text(&mut out, "fmt");
    cbor_text(&mut out, "none");
    cbor_text(&mut out, "attStmt");
    cbor_map_header(&mut out, 0); // empty statement for fmt "none"
    cbor_text(&mut out, "authData");
    cbor_bytes(&mut out, auth_data);
    out
}

/// Validates that the client origin matches the Relying Party ID per WebAuthn §5.2.2.
pub fn validate_origin_matches_rpid(origin: &str, rp_id: &str) -> Result<(), NexxError> {
    if let Some(hash) = origin.strip_prefix("android:apk-key-hash:") {
        // Handled and authenticated by Android Credential Manager & Digital Asset Links.
        // SHA-256 fingerprint in base64url or hex has length between 40 and 64 characters.
        if hash.len() < 40
            || hash.len() > 64
            || !hash
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == '=')
        {
            return Err(NexxError::InvalidRecord(format!(
                "Invalid android:apk-key-hash fingerprint in origin: '{origin}'"
            )));
        }
        return Ok(());
    }

    let trimmed = origin.trim();
    let (raw_authority, is_http) = if let Some(stripped) = trimmed.strip_prefix("https://") {
        (stripped, false)
    } else if let Some(stripped) = trimmed.strip_prefix("http://") {
        (stripped, true)
    } else {
        return Err(NexxError::InvalidRecord(format!(
            "Invalid origin scheme in passkey ceremony: {origin}"
        )));
    };

    if raw_authority.contains('?') || raw_authority.contains('#') {
        return Err(NexxError::InvalidRecord(format!(
            "WebAuthn origin must not contain a query or fragment: '{origin}'"
        )));
    }

    // A serialized origin must not contain multiple trailing slashes or any path
    let authority = if let Some(stripped) = raw_authority.strip_suffix('/') {
        if stripped.contains('/') {
            return Err(NexxError::InvalidRecord(format!(
                "WebAuthn origin must not contain a path or multiple slashes: '{origin}'"
            )));
        }
        stripped
    } else {
        if raw_authority.contains('/') {
            return Err(NexxError::InvalidRecord(format!(
                "WebAuthn origin must not contain a path: '{origin}'"
            )));
        }
        raw_authority
    };

    if authority.contains('@') {
        return Err(NexxError::InvalidRecord(
            "Passkey origin must not contain userinfo".into(),
        ));
    }

    // Handle IPv6 authority: e.g. [::1]:8080 or [::1]
    let host = if authority.starts_with('[') {
        if let Some(close_bracket) = authority.find(']') {
            let ipv6 = &authority[1..close_bracket];
            if ipv6.parse::<std::net::Ipv6Addr>().is_err() {
                return Err(NexxError::InvalidRecord(format!(
                    "Invalid IPv6 literal in origin: '{ipv6}'"
                )));
            }
            let rest = &authority[close_bracket + 1..];
            if !rest.is_empty() {
                if !rest.starts_with(':') {
                    return Err(NexxError::InvalidRecord("Malformed IPv6 authority".into()));
                }
                let port_str = &rest[1..];
                if port_str.is_empty() || port_str.parse::<u16>().is_err() {
                    return Err(NexxError::InvalidRecord("Malformed IPv6 port".into()));
                }
            }
            ipv6
        } else {
            return Err(NexxError::InvalidRecord(
                "Unclosed IPv6 bracket in origin".into(),
            ));
        }
    } else {
        // Strip optional port and validate port digits
        let mut parts = authority.split(':');
        let h = parts.next().unwrap_or(authority);
        if let Some(port) = parts.next() {
            if parts.next().is_some() || port.is_empty() || port.parse::<u16>().is_err() {
                return Err(NexxError::InvalidRecord("Malformed port in origin".into()));
            }
        }
        h
    };

    let host = host.trim_end_matches('.').to_ascii_lowercase();
    let rp_id = rp_id.trim_end_matches('.').to_ascii_lowercase();

    // Plain HTTP is only permitted on loopback/localhost per WebAuthn §5.2.2
    if is_http && host != "localhost" && host != "127.0.0.1" && host != "::1" {
        return Err(NexxError::InvalidRecord(format!(
            "Insecure HTTP origin '{origin}' is not permitted for WebAuthn"
        )));
    }

    if host.is_empty() || rp_id.is_empty() {
        return Err(NexxError::InvalidRecord("Empty host or rp_id".into()));
    }

    let is_loopback = (host == "localhost" || host == "127.0.0.1" || host == "::1")
        && (rp_id == "localhost" || rp_id == "127.0.0.1" || rp_id == "::1");

    if host == rp_id || host.ends_with(&format!(".{rp_id}")) || is_loopback {
        Ok(())
    } else {
        Err(NexxError::InvalidRecord(format!(
            "Passkey origin '{origin}' does not match rp_id '{rp_id}'"
        )))
    }
}

/// Runs a full registration ceremony: generate the credential, build
/// clientDataJSON from the caller-computed origin, and produce the `"none"`
/// attestation object with UP|UV|BE|BS|AT flags and signCount 0.
pub fn perform_registration(
    opts: &ParsedCreationOptions,
    origin: &str,
) -> Result<RegistrationOutput, NexxError> {
    validate_origin_matches_rpid(origin, &opts.rp_id)?;
    if opts.user_verification == "required" && !opts.user_verified {
        return Err(NexxError::InvalidRecord(
            "User verification was required but not completed".into(),
        ));
    }
    let credential = generate_credential()?;
    let client_data_json =
        build_client_data_json("webauthn.create", &b64u_encode(&opts.challenge), origin)?;
    let uv_flag = if opts.user_verified && opts.user_verification != "discouraged" {
        FLAG_UV
    } else {
        0
    };
    let flags = FLAG_UP | uv_flag | FLAG_BE | FLAG_BS | FLAG_AT;
    let rp_hash = rp_id_hash(&opts.rp_id);
    let auth_data = build_auth_data(
        &rp_hash,
        flags,
        0,
        Some((&credential.credential_id, &credential.public_key_cose)),
    );
    let attestation_object = build_attestation_object(&auth_data);
    Ok(RegistrationOutput {
        credential_id: credential.credential_id,
        private_key: credential.private_key,
        public_key_cose: credential.public_key_cose,
        client_data_json,
        attestation_object,
        authenticator_data: auth_data,
        public_key_spki: credential.public_key_spki,
    })
}

/// Runs an assertion ceremony over `authData ‖ digest`,
/// incrementing the stored signature counter first (clone detection is the
/// Relying Party's job — it compares the returned count against its own).
///
/// If [client_data_hash] is provided (e.g. from Android Credential Manager's
/// `BeginGetPublicKeyCredentialOption.clientDataHash`), that 32-byte digest is
/// used directly for the signature rather than hashing the synthetic [client_data_json].
#[allow(clippy::too_many_arguments)]
pub fn perform_assertion(
    private_key: &[u8],
    rp_id: &str,
    challenge: &[u8],
    origin: &str,
    sign_count: u32,
    raw_client_data_hash: Option<&[u8]>,
    user_verification: Option<&str>,
    user_verified: Option<bool>,
) -> Result<AssertionOutput, NexxError> {
    validate_origin_matches_rpid(origin, rp_id)?;
    let uv_policy = user_verification.unwrap_or("preferred");
    let is_verified = user_verified.unwrap_or(false);
    if uv_policy == "required" && !is_verified {
        return Err(NexxError::InvalidRecord(
            "User verification was required but not completed".into(),
        ));
    }
    let client_data_json = build_client_data_json("webauthn.get", &b64u_encode(challenge), origin)?;
    let digest: [u8; 32] = match raw_client_data_hash {
        Some(h) if h.len() == 32 => {
            let mut arr = [0u8; 32];
            arr.copy_from_slice(h);
            arr
        }
        _ => client_data_hash(&client_data_json),
    };
    let uv_flag = if is_verified && uv_policy != "discouraged" {
        FLAG_UV
    } else {
        0
    };
    let flags = FLAG_UP | uv_flag | FLAG_BE | FLAG_BS;
    let new_count = sign_count.saturating_add(1);
    let rp_hash = rp_id_hash(rp_id);
    let authenticator_data = build_auth_data(&rp_hash, flags, new_count, None);

    let mut message = authenticator_data.clone();
    message.extend_from_slice(&digest);
    let signature = sign_es256(private_key, &message)?;

    Ok(AssertionOutput {
        client_data_json,
        authenticator_data,
        signature,
        sign_count: new_count,
    })
}

/// ES256: ECDSA over SHA-256 (the p256 `Signer` hashes internally), returned
/// ASN.1 DER as the WebAuthn profile mandates.
fn sign_es256(private_key: &[u8], message: &[u8]) -> Result<Vec<u8>, NexxError> {
    let secret = SecretKey::from_slice(private_key)
        .map_err(|e| NexxError::CryptoError(format!("p256 load: {e}")))?;
    let signing_key = SigningKey::from(secret);
    let signature: Signature = signing_key.sign(message);
    Ok(signature.to_der().as_bytes().to_vec())
}

// ── Response JSON ────────────────────────────────────────────────────────────

/// Builds the `PublicKeyCredential` JSON for a create response
/// (Credential Management `CreatePublicKeyCredentialResponse`).
///
/// Complies with W3C WebAuthn Level 3 `AuthenticatorAttestationResponseJSON`
/// by including `clientDataJSON`, `attestationObject`, `authenticatorData`,
/// `transports`, `publicKeyAlgorithm` (-7 for ES256) and optional `publicKey` (DER SPKI).
pub fn registration_response_json(
    credential_id: &[u8],
    client_data_json: &[u8],
    attestation_object: &[u8],
    authenticator_data: &[u8],
    public_key_spki: Option<&[u8]>,
) -> Result<String, NexxError> {
    registration_response_json_with_extensions(
        credential_id,
        client_data_json,
        attestation_object,
        authenticator_data,
        public_key_spki,
        json!({}),
    )
}

/// [registration_response_json] with `clientExtensionResults` (e.g. `prf`).
pub fn registration_response_json_with_extensions(
    credential_id: &[u8],
    client_data_json: &[u8],
    attestation_object: &[u8],
    authenticator_data: &[u8],
    public_key_spki: Option<&[u8]>,
    client_extension_results: Json,
) -> Result<String, NexxError> {
    let id = b64u_encode(credential_id);
    let mut response = serde_json::Map::new();
    response.insert(
        "clientDataJSON".into(),
        json!(b64u_encode(client_data_json)),
    );
    response.insert(
        "attestationObject".into(),
        json!(b64u_encode(attestation_object)),
    );
    response.insert(
        "authenticatorData".into(),
        json!(b64u_encode(authenticator_data)),
    );
    response.insert("transports".into(), json!(["internal"]));
    response.insert("publicKeyAlgorithm".into(), json!(-7));
    if let Some(spki) = public_key_spki {
        response.insert("publicKey".into(), json!(b64u_encode(spki)));
    }
    let v = json!({
        "id": id,
        "rawId": id,
        "type": "public-key",
        "authenticatorAttachment": "platform",
        "clientExtensionResults": client_extension_results,
        "response": response,
    });
    serde_json::to_string(&v).map_err(Into::into)
}

/// Builds the `PublicKeyCredential` JSON for a get/assertion response
/// (Credential Management `GetCredentialResponse` payload).
pub fn assertion_response_json(
    credential_id: &[u8],
    client_data_json: &[u8],
    authenticator_data: &[u8],
    signature: &[u8],
    user_handle: Option<&[u8]>,
) -> Result<String, NexxError> {
    assertion_response_json_with_extensions(
        credential_id,
        client_data_json,
        authenticator_data,
        signature,
        user_handle,
        json!({}),
    )
}

/// [assertion_response_json] with `clientExtensionResults` (e.g. `prf`).
pub fn assertion_response_json_with_extensions(
    credential_id: &[u8],
    client_data_json: &[u8],
    authenticator_data: &[u8],
    signature: &[u8],
    user_handle: Option<&[u8]>,
    client_extension_results: Json,
) -> Result<String, NexxError> {
    let id = b64u_encode(credential_id);
    let mut response = serde_json::Map::new();
    response.insert(
        "clientDataJSON".into(),
        json!(b64u_encode(client_data_json)),
    );
    response.insert(
        "authenticatorData".into(),
        json!(b64u_encode(authenticator_data)),
    );
    response.insert("signature".into(), json!(b64u_encode(signature)));
    if let Some(handle) = user_handle {
        response.insert("userHandle".into(), json!(b64u_encode(handle)));
    }
    let v = json!({
        "id": id,
        "rawId": id,
        "type": "public-key",
        "authenticatorAttachment": "platform",
        "clientExtensionResults": client_extension_results,
        "response": response,
    });
    serde_json::to_string(&v).map_err(Into::into)
}
