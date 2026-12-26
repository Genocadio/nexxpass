//! Autofill matching.

use super::convert::primary_uri;
use super::internal::load_all_decrypted;
use super::match_ranks::{
    domain_match_score, extract_package_label, looks_like_package, notes_match_score,
    package_match_score_fields, parse_app_caller, parse_app_uri, title_match_score,
    uri_entry_score, AppUri,
};
use super::record_cache::warm_session_caches;
use super::records::{load_plaintext_by_uuid, record_type_name};
use crate::database::{self};
use crate::errors::NexxError;
use crate::vault::autofill_match::{scheme_allows, FormKind};
use crate::vault::header::VaultHeader;
use crate::vault::records as stored;
use crate::vault::state::{self};

/// Scheme prefix marking a stored URI as an Android app identity rather than a
/// website. Mirrors the `androidapp://` convention 1Password and Bitwarden use.
pub(crate) const ANDROID_APP_SCHEME: &str = "androidapp://";

/// A record summary suitable for autofill (no password — fetched separately).
#[derive(Debug, Clone)]
pub struct AutofillRecord {
    pub uuid: String,
    pub title: String,
    pub username: String,
    pub url: Option<String>,
    /// How well this record matches the query (0 = weak, 100 = exact).
    /// The autofill service uses it to rank datasets so the best match is
    /// offered first instead of vault order.
    pub match_score: i32,
    /// `"login"` or `"card"`. The service only offers a card on a form it has
    /// classified as a card form, and never a login on one.
    pub record_type: String,
    /// Card brand, when this is a card. Lets the service label a chip without
    /// decrypting the number.
    pub card_brand: Option<String>,
    /// Whether the user starred this entry. It never outranks a better site
    /// match (a favourite for another host must not beat an exact match), but
    /// it breaks ties — so with several logins for one app, the favourite is
    /// offered first.
    pub favorite: bool,
}

/// Return records matching a domain and/or Android package name, best match
/// first.
///
/// Requires an unlocked session. Returns only non-sensitive summary fields;
/// the password is fetched separately via [`fill_record_password`] after the
/// user explicitly selects a dataset.
///
/// Matching strategy:
/// - **Domain** (browsers): case-insensitive, strips scheme/path/port. Exact
///   host ranks highest, then subdomains of the same host name, then the same
///   registrable domain (eTLD+1, Public Suffix List). Bare labels are never
///   compared, so `foo.github.io` does not match `bar.github.io` and
///   `brand.co.uk` does not match `brand.de`.
/// - **Title** (records without a usable URL): a hostname-shaped title is
///   matched like a URL; a bare word ("GitHub") matches the query's primary
///   label at a lower rank.
/// - **Notes**: only a low-rank fallback, and only when the record's own URL
///   does not disagree with the query.
/// - **URIs**: the primary path. Every entry on the record is matched
///   independently, each under its own match mode, and the best one wins.
/// - **Package** (native apps, no queried domain): an `androidapp://` URI for the package
///   URI ranks highest, then the package string in title/URL, then — only when
///   the record's URL agrees — the app label extracted from the package
///   ("com.spotify.music" → "spotify").
///
/// When `domain` is non-empty the request identifies itself as a website, and
/// `package` is ignored entirely: the app that *delivered* a page (browser,
/// WebView host) says nothing about which site's credential may be filled —
/// browsers change, sites stay. Package identity therefore exists only for
/// native-app requests, which carry no domain.
///
/// Both parameters are optional; pass empty string to skip that match type.
pub fn fill_records_for_domain(
    domain: String,
    package: String,
    form_kind: String,
) -> Result<Vec<AutofillRecord>, NexxError> {
    match_records(domain, package, form_kind, "")
}

/// [`fill_records_for_domain`] for a page served over `scheme`: on an `http`
/// page a record is left out when its URL, or any of its addresses that
/// match the page, is `https` ([`scheme_allows`]).
fn match_records(
    domain: String,
    package: String,
    form_kind: String,
    scheme: &str,
) -> Result<Vec<AutofillRecord>, NexxError> {
    let normalised_domain = if domain.is_empty() {
        String::new()
    } else {
        normalise_domain(&domain)
    };
    // `package` is a bare package name, or the Android facet form
    // `android://<cert digest>[,<digest>…]@<package>` when the caller read the
    // app's signing certificates (see [`parse_app_caller`]).
    let caller = parse_app_caller(&package);
    let pkg_lower = caller.package.clone();
    let pkg_label = extract_package_label(&pkg_lower);

    // Which record types this form may be offered: a card form never shows
    // logins, an identity form never shows either, and neither of those ever
    // shows on a login form (`FormKind::accepts`).
    let form_kind = FormKind::parse(&form_kind);

    state::with_session(|session| {
        let cached = session
            .autofill_cache
            .lock()
            .ok()
            .and_then(|guard| guard.clone());

        let projections = match cached {
            Some(proj) => proj,
            None => {
                let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
                let header_bytes = database::load_header(&conn)?;
                let header = VaultHeader::from_bytes(&header_bytes)?;
                let stored = load_all_decrypted(&conn, &header, &header_bytes, &session.dek)?;
                warm_session_caches(session, &stored);
                session
                    .autofill_cache
                    .lock()
                    .ok()
                    .and_then(|guard| guard.clone())
                    .unwrap_or_default()
            }
        };

        let mut matches: Vec<AutofillRecord> = Vec::new();
        for pt in &projections {
            if !form_kind.accepts(pt.record_type) {
                continue;
            }
            let is_card = pt.record_type == stored::RecordType::Card;
            let is_identity = pt.record_type == stored::RecordType::Identity;

            let mut score = 0i32;

            // ── Per-URI matching (the primary path) ───────────────────────────
            let uris = &pt.uris;
            // Once a record names this app's certificate, its bare package
            // entries no longer speak for the app: only a caller signed with
            // that certificate is the app.
            let pinned_here = !pkg_lower.is_empty()
                && uris.iter().any(|entry| {
                    matches!(
                        parse_app_uri(entry.value()),
                        Some(AppUri::Pinned { ref package, .. }) if *package == pkg_lower
                    )
                });
            for entry in uris {
                score = score.max(uri_entry_score(
                    entry,
                    &normalised_domain,
                    &caller,
                    pinned_here,
                ));
            }
            let has_uri_deny = uris
                .iter()
                .any(|entry| entry.match_mode == stored::UriMatchMode::Never);
            let url_score = if has_uri_deny {
                0
            } else {
                pt.url
                    .as_deref()
                    .map(|url| domain_match_score(url, &normalised_domain))
                    .unwrap_or(0)
            };
            score = score.max(url_score);

            let any_uri_matches = score > 0;
            let declared_identity = !uris.is_empty();
            let identity_to_enforce = if normalised_domain.is_empty() {
                declared_identity
            } else {
                !uris.is_empty()
            };
            let request_has_identity = !normalised_domain.is_empty() || !pkg_lower.is_empty();
            let url_disagrees = !normalised_domain.is_empty() && pt.url.is_some() && url_score == 0;
            let uri_disagrees =
                (identity_to_enforce && !any_uri_matches && request_has_identity) || url_disagrees;

            if !any_uri_matches && !declared_identity && (is_card || is_identity) {
                score = if is_card {
                    SCORE_CARD_UNSCOPED
                } else {
                    SCORE_IDENTITY_UNSCOPED
                };
            }

            // ── Domain matching (browser autofill) ───────────────────────────
            if !is_card && !is_identity && !normalised_domain.is_empty() && !uri_disagrees {
                if !looks_like_package(&pt.title) {
                    score = score.max(title_match_score(&pt.title, &normalised_domain));
                }
                // Notes are a fallback only for records with no URL/URI of
                // their own. A record that names a site must not be offered on
                // another site because a note mentions its domain.
                if pt.url.is_none() && pt.uris.is_empty() {
                    if let Some(ref notes) = pt.notes {
                        score = score.max(notes_match_score(notes, &normalised_domain));
                    }
                }
            }

            // ── Package matching (native app autofill) ───────────────────────
            if !is_card
                && !is_identity
                && !uri_disagrees
                && !pkg_lower.is_empty()
                && normalised_domain.is_empty()
            {
                score = score.max(package_match_score_fields(
                    &pt.title,
                    pt.url.as_deref(),
                    &pt.uris,
                    pt.notes.as_deref(),
                    &pkg_lower,
                    &pkg_label,
                ));
            }

            let scheme_ok = scheme_allows(scheme, pt.url.as_deref())
                && uris.iter().all(|entry| {
                    domain_match_score(entry.value(), &normalised_domain) == 0
                        || scheme_allows(scheme, Some(entry.value()))
                });
            if score > 0 && scheme_ok {
                matches.push(AutofillRecord {
                    uuid: pt.uuid.clone(),
                    title: pt.title.clone(),
                    username: pt.username.clone(),
                    url: if let Some(url) = &pt.url {
                        Some(url.clone())
                    } else {
                        primary_uri(uris)
                    },
                    match_score: score,
                    record_type: record_type_name(pt.record_type).to_string(),
                    card_brand: pt.card_brand.clone(),
                    favorite: pt.favorite,
                });
            }
        }

        matches.sort_by(|a, b| {
            b.match_score
                .cmp(&a.match_score)
                .then_with(|| b.favorite.cmp(&a.favorite))
                .then_with(|| a.title.cmp(&b.title))
        });
        Ok(matches)
    })
}

/// One autofill request, as the platform service sends it: matches for
/// `domain` / `package` on a form of `form_kind`, minus records an `http`
/// page may not see (see [`match_records`]). This is the entry point for the
/// service; [`fill_records_for_domain`] is the same match without the page's
/// scheme, for callers that have none (passkey preflight).
pub fn fill_records_for_request(
    domain: String,
    package: String,
    form_kind: String,
    scheme: String,
) -> Result<Vec<AutofillRecord>, NexxError> {
    match_records(domain, package, form_kind, &scheme)
}

/// The secret parts of a card, decrypted together in one call so the service
/// does not round-trip to Rust once per field.
///
/// `expiry` is pre-joined as `MMYY` because that is what a combined expiry field
/// wants; `expiry_month` / `expiry_year` carry the parts for forms that ask for
/// them separately.
#[derive(Debug, Clone)]
pub struct CardSecrets {
    pub cardholder_name: Vec<u8>,
    pub number: Vec<u8>,
    pub code: Vec<u8>,
    pub expiry_month: String,
    pub expiry_year: String,
}

/// Decrypt the card details of one record.
///
/// Requires an unlocked session and a record whose type is `Card`; anything
/// else is [`NexxError::RecordNotFound`] rather than an empty card, so a bug in
/// the caller cannot silently fill a login form with blank card fields.
///
/// The caller MUST zero every returned buffer after use.
pub fn fill_record_card(uuid: String) -> Result<CardSecrets, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        if pt.trashed_at.is_some() {
            return Err(NexxError::RecordNotFound);
        }

        let card = match pt.card {
            Some(ref c) if pt.record_type == stored::RecordType::Card => c,
            _ => return Err(NexxError::RecordNotFound),
        };

        let month = card
            .exp_month
            .filter(|m| (1..=12).contains(m))
            .map(|m| format!("{:02}", m))
            .unwrap_or_default();
        // Two-digit year: card expiry fields never take four digits, and a
        // `textFilter`-style numeric input rejects them.
        let year = card
            .exp_year
            .filter(|y| (1000..=9999).contains(y))
            .map(|y| format!("{:02}", y % 100))
            .unwrap_or_default();

        Ok(CardSecrets {
            cardholder_name: card.cardholder_name.as_bytes().to_vec(),
            number: card.number.as_bytes().to_vec(),
            code: card.code.as_bytes().to_vec(),
            expiry_month: month,
            expiry_year: year,
        })
    })
}

/// One identity field's decrypted value, keyed by the role name the Android
/// service uses (`"full_name"`, `"postal_code"`, …).
///
/// A map rather than a fixed struct: the Android side asks for the roles the
/// form it is looking at actually has, and adding a field to [`IdentityData`]
/// must not require a change here.
pub type IdentitySecrets = std::collections::HashMap<String, Vec<u8>>;

/// Role name → value, for every identity field that is set on this record.
///
/// Requires an unlocked session and a record whose type is `Identity`;
/// anything else is [`NexxError::RecordNotFound`], for the same reason as
/// [`fill_record_card`]: a caller bug must not silently fill a login form with
/// blanks.
///
/// `full_address` is synthesised when the record has address parts but no
/// pre-joined value, so a form with one multi-line box is filled from the
/// individual fields without the user having to maintain a second copy.
///
/// The caller MUST zero every returned buffer after use.
pub fn fill_record_identity(uuid: String) -> Result<IdentitySecrets, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;
        if pt.trashed_at.is_some() {
            return Err(NexxError::RecordNotFound);
        }

        let id = match pt.identity {
            Some(ref i) if pt.record_type == stored::RecordType::Identity => i,
            _ => return Err(NexxError::RecordNotFound),
        };

        // `given family` when the parts are known, else the stored whole name.
        // A record the user typed as one "Full name" field still fills a
        // first-name/last-name pair correctly.
        let composed = || {
            let given = id.given_name.trim();
            let family = id.family_name.trim();
            let joined = [given, family]
                .iter()
                .filter(|p| !p.is_empty())
                .copied()
                .collect::<Vec<_>>()
                .join(" ");
            if joined.is_empty() {
                id.full_name.clone()
            } else {
                joined
            }
        };

        let mut out: IdentitySecrets = std::collections::HashMap::new();
        let mut put = |key: &str, value: String| {
            if !value.trim().is_empty() {
                out.insert(key.to_string(), value.into_bytes());
            }
        };
        put("email", id.email.clone());
        put("prefix", id.prefix.clone());
        put("full_name", composed());
        put("given_name", id.given_name.clone());
        put("middle_name", id.middle_name.clone());
        put("family_name", id.family_name.clone());
        put("street_address", id.street_address.clone());
        put("extended_address", id.extended_address.clone());
        put(
            "full_address",
            if id.full_address.trim().is_empty() {
                join_address(id)
            } else {
                id.full_address.clone()
            },
        );
        put("locality", id.locality.clone());
        put("region", id.region.clone());
        put("country", id.country.clone());
        put("postal_code", id.postal_code.clone());
        put("phone", id.phone.clone());
        put("company", id.company.clone());
        put("ssn", id.ssn.clone());
        put("passport_number", id.passport_number.clone());
        put("license_number", id.license_number.clone());
        Ok(out)
    })
}

/// Join the stored address parts into one line for a multi-line address box.
/// Commas only between parts that are actually set, so an unset line 2 does
/// not leave a dangling separator.
fn join_address(id: &stored::IdentityData) -> String {
    [
        id.street_address.as_str(),
        id.extended_address.as_str(),
        id.locality.as_str(),
        id.region.as_str(),
        id.postal_code.as_str(),
        id.country.as_str(),
    ]
    .iter()
    .map(|p| p.trim())
    .filter(|p| !p.is_empty())
    .collect::<Vec<_>>()
    .join(", ")
}

/// Fetch the decrypted password for a single record.
///
/// Requires an unlocked session and a record whose type is `Login`; anything
/// else is [`NexxError::RecordNotFound`] rather than an empty password,
/// matching the guards on `fill_record_card` / `fill_record_identity` — a
/// card, identity or authenticator record is never a password source.
/// The caller (Kotlin autofill service) MUST zero the returned bytes after use.
///
/// This is only called from the Kotlin autofill service after the user
/// explicitly selects a dataset — never proactively.
pub fn fill_record_password(uuid: String) -> Result<Vec<u8>, NexxError> {
    state::with_session(|session| {
        let conn = database::open_db(session.db_path.to_str().unwrap_or_default())?;
        let header_bytes = database::load_header(&conn)?;
        let header = VaultHeader::from_bytes(&header_bytes)?;
        let pt = load_plaintext_by_uuid(&conn, &header, &header_bytes, session, &uuid)?;

        if pt.record_type != stored::RecordType::Login || pt.trashed_at.is_some() {
            return Err(NexxError::RecordNotFound);
        }

        let Some(login) = pt.login.as_ref() else {
            return Err(NexxError::RecordNotFound);
        };
        Ok(login.password.as_bytes().to_vec())
    })
}

/// A card that declares no URI still has to be offered: a saved card is almost
/// always reused at a merchant the user has never saved before, which is the
/// whole point of storing one. It ranks below a URI-matched card.
const SCORE_CARD_UNSCOPED: i32 = 30;

/// Same reasoning as [`SCORE_CARD_UNSCOPED`] for personal details: a saved
/// address is reused on every merchant, so scoping it to one URI would make it
/// useless. Scored a little higher than an unscoped card because a form that
/// asks for a name and postcode is far more often a plain shipping form than a
/// payment form is a payment form.
const SCORE_IDENTITY_UNSCOPED: i32 = 35;

/// Strip scheme, userinfo, port, path and query from a URL or domain string,
/// returning a lowercased host suitable for matching.
pub(crate) fn normalise_domain(input: &str) -> String {
    let s = input.trim().to_lowercase();
    let s = s
        .strip_prefix("https://")
        .or_else(|| s.strip_prefix("http://"))
        .unwrap_or(&s)
        .to_string();
    // Drop any userinfo (user:pass@host).
    let s = match s.rsplit_once('@') {
        Some((_, host)) => host.to_string(),
        None => s,
    };
    // Take up to the first '/', '?' or '#'.
    let s = s.split(['/', '?', '#']).next().unwrap_or(&s).to_string();
    // Strip the port, keeping IPv6 literals ([::1]:8080) intact.
    let s = if let Some(rest) = s.strip_prefix('[') {
        match rest.split_once(']') {
            Some((addr, _)) => format!("[{}]", addr),
            None => s,
        }
    } else {
        s.split(':').next().unwrap_or(&s).to_string()
    };
    s.strip_prefix("www.")
        .unwrap_or(&s)
        .trim_end_matches('.')
        .to_string()
}

/// Extract the primary domain label or application identifier.
/// E.g. "auth.reddit.com" -> "reddit", "com.reddit.frontpage" -> "reddit", "netflix.com" -> "netflix".
pub(crate) fn extract_domain_label(s: &str) -> String {
    let parts: Vec<&str> = s.split('.').collect();
    if parts.is_empty() {
        return String::new();
    }
    // If it is a package name: com.example.app -> "example"
    if parts.len() >= 3
        && (parts[0] == "com"
            || parts[0] == "org"
            || parts[0] == "net"
            || parts[0] == "io"
            || parts[0] == "app")
    {
        return parts[1].to_string();
    }
    // If it's a domain with at least 2 parts (e.g. login.reddit.com or reddit.com)
    if parts.len() >= 2 {
        let last = parts[parts.len() - 1];
        let second_last = parts[parts.len() - 2];
        if (last.len() == 2 || last == "com" || last == "net" || last == "org")
            && (second_last == "co" || second_last == "com" || second_last == "org")
            && parts.len() >= 3
        {
            return parts[parts.len() - 3].to_string();
        }
        return second_last.to_string();
    }
    parts[0].to_string()
}

// ── Passkeys (WebAuthn/FIDO2) ───────────────────────────────────────────────
//
// The engine (vault/fido2.rs) owns all crypto; this layer owns persistence,
// exclude/allow matching against the stored vault, and the FRB surface. The
// Kotlin CredentialProviderService is responsible for origin validation and
// user verification before it ever reaches here.
