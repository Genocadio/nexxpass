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

mod export;
mod export_credentials;
mod import;
mod import_credentials;
#[cfg(test)]
mod tests;

pub use export::build;
#[cfg(test)]
pub(crate) use export_credentials::{parse_passkey_for_test, passkey_cred_for_test};
pub use import::parse;

use export::*;
use export_credentials::*;
use import::*;
use import_credentials::*;
