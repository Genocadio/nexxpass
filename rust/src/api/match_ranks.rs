//! Match ranks for suggestions.

use base64::Engine;

use super::autofill::{extract_domain_label, normalise_domain, ANDROID_APP_SCHEME};
use super::convert::primary_uri;
use crate::vault::records as stored;
use crate::vault::records::RecordPlaintext;

/// Saved host equals the queried host exactly.
const SCORE_EXACT_HOST: i32 = 100;

/// Query and saved host are parent/child (`auth.github.com` ↔ `github.com`).
const SCORE_HOST_FAMILY: i32 = 85;

/// A hostname-shaped title matches a URL query.
const SCORE_TITLE_HOST: i32 = 60;

/// A bare-word title matches the query's primary label (legacy records).
const SCORE_TITLE_LABEL: i32 = 40;

/// The queried host appears somewhere in free-text notes (weakest signal).
const SCORE_NOTES: i32 = 20;

/// Raw package string in the notes.
const SCORE_PACKAGE_NOTE: i32 = 90;

/// Package string equals or appears in the title or URL.
const SCORE_PACKAGE_TEXT: i32 = 85;

/// App label derived from the package agrees with the record URL's label
/// ("com.spotify.music" → "spotify" against "spotify.com").
const SCORE_PACKAGE_LABEL_URL: i32 = 60;

/// URL-less record whose title contains the app label as a whole word.
const SCORE_PACKAGE_LABEL_TITLE: i32 = 50;

/// A whole-URI string match — the strongest form of agreement there is.
const SCORE_URI_EXACT: i32 = 100;

/// A `StartsWith` URI entry covered the request.
const SCORE_URI_PREFIX: i32 = 95;

/// A `Regex` URI entry matched the request.
const SCORE_URI_REGEX: i32 = 90;

/// A `Host` URI entry's host equals the queried host.
const SCORE_URI_HOST: i32 = 88;

/// The Android facet scheme Google Password Manager and Chrome use:
/// `android://<base64 SHA-256 of the signing certificate>@<package>`.
const ANDROID_FACET_SCHEME: &str = "android://";

/// An app, as a fill request names it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct AppCaller {
    /// Lower-cased package name; empty for a website request.
    pub package: String,
    /// SHA-256 digests of the app's signing certificates (current signers and
    /// their rotation history), when the caller could read them. `None` for a
    /// bare package name: such a caller cannot prove which app it is.
    pub certs: Option<Vec<Vec<u8>>>,
}

/// Read a request's app: a bare `com.example.app`, or
/// `android://<digest>[,<digest>…]@com.example.app`.
pub(crate) fn parse_app_caller(raw: &str) -> AppCaller {
    let raw = raw.trim();
    if let Some((certs, package)) = split_facet(raw) {
        return AppCaller {
            package,
            certs: Some(certs.split(',').filter_map(decode_cert_digest).collect()),
        };
    }
    AppCaller {
        package: raw.to_lowercase(),
        certs: None,
    }
}

/// A stored app identity.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum AppUri {
    /// `androidapp://pkg`: any app with that package name.
    Unpinned(String),
    /// `android://<digest>@pkg`: only the app signed with that certificate.
    /// An unreadable digest is kept as empty, and never matches.
    Pinned { package: String, cert: Vec<u8> },
}

/// Parse a stored URI as an app identity; `None` for anything else.
pub(crate) fn parse_app_uri(uri: &str) -> Option<AppUri> {
    let uri = uri.trim();
    let lower = uri.to_ascii_lowercase();
    if lower.starts_with(ANDROID_APP_SCHEME) {
        let package = package_part(&uri[ANDROID_APP_SCHEME.len()..]);
        return (!package.is_empty()).then_some(AppUri::Unpinned(package));
    }
    if lower.starts_with(ANDROID_FACET_SCHEME) {
        if let Some((cert, package)) = split_facet(uri) {
            let cert = if cert.contains(',') {
                Vec::new()
            } else {
                decode_cert_digest(cert).unwrap_or_default()
            };
            return (!package.is_empty()).then_some(AppUri::Pinned { package, cert });
        }
        let package = package_part(&uri[ANDROID_FACET_SCHEME.len()..]);
        return (!package.is_empty()).then_some(AppUri::Unpinned(package));
    }
    None
}

/// `android://<certs>@<package>` → (certs, package); `None` without an `@`.
fn split_facet(uri: &str) -> Option<(&str, String)> {
    if !uri.to_ascii_lowercase().starts_with(ANDROID_FACET_SCHEME) {
        return None;
    }
    let rest = &uri[ANDROID_FACET_SCHEME.len()..];
    let (certs, package) = rest.split_once('@')?;
    Some((certs, package_part(package)))
}

/// A package name out of a URI's authority: no path, query or port.
fn package_part(rest: &str) -> String {
    rest.split(['/', '?', '#', ':'])
        .next()
        .unwrap_or_default()
        .trim()
        .to_lowercase()
}

/// A SHA-256 certificate digest in base64 (either alphabet, padded or not)
/// or colon-separated hex. Anything that is not 32 bytes is refused.
fn decode_cert_digest(raw: &str) -> Option<Vec<u8>> {
    let raw = raw.trim();
    if raw.is_empty() {
        return None;
    }
    let bytes = if raw.contains(':') {
        raw.split(':')
            .map(|h| u8::from_str_radix(h, 16).ok())
            .collect::<Option<Vec<u8>>>()?
    } else {
        let normalised: String = raw
            .trim_end_matches('=')
            .chars()
            .map(|c| match c {
                '-' => '+',
                '_' => '/',
                c => c,
            })
            .collect();
        base64::engine::general_purpose::STANDARD_NO_PAD
            .decode(normalised)
            .ok()?
    };
    (bytes.len() == 32).then_some(bytes)
}

/// Drop a leading `http(s)://` and any trailing slashes, changing nothing else.
fn strip_scheme(value: &str) -> String {
    let s = value.trim();
    let s = s
        .strip_prefix("https://")
        .or_else(|| s.strip_prefix("http://"))
        .unwrap_or(s);
    s.trim_end_matches('/').to_string()
}

/// Score one URI entry against the request, honouring its match mode.
///
/// Returns 0 for "no match". A [`stored::UriMatchMode::Never`] entry is a hard
/// deny: it scores 0 no matter what, and — because the caller treats *any*
/// declared-URI mismatch as a disagreement — a record whose only entries are
/// denials is never offered on that site.
pub(crate) fn uri_entry_score(
    entry: &stored::RecordUri,
    domain: &str,
    caller: &AppCaller,
    pinned_here: bool,
) -> i32 {
    use stored::UriMatchMode;

    // A denial is unconditional: it outranks every other entry on the record.
    if entry.match_mode == UriMatchMode::Never {
        return 0;
    }

    let uri = entry.value().trim();
    if uri.is_empty() {
        return 0;
    }

    // An app identity only ever matches an app request (no domain), and a
    // website only ever matches a website request. Mixing them is the leak
    // that would otherwise let an app's credential follow the user onto the web.
    if let Some(app) = parse_app_uri(uri) {
        if !domain.is_empty() || caller.package.is_empty() {
            return 0;
        }
        let matches = match app {
            // A bare package entry stands aside once the record pins this
            // package to a certificate.
            AppUri::Unpinned(pkg) => pkg == caller.package && !pinned_here,
            // A pinned entry needs the caller's proof: a request that could
            // not read the app's certificates does not get it.
            AppUri::Pinned { package, cert } => {
                package == caller.package
                    && !cert.is_empty()
                    && caller
                        .certs
                        .as_ref()
                        .is_some_and(|certs| certs.contains(&cert))
            }
        };
        return if matches { SCORE_EXACT_HOST } else { 0 };
    }

    if domain.is_empty() {
        return 0;
    }

    match entry.match_mode {
        UriMatchMode::Never => 0,
        UriMatchMode::Exact => {
            // The strictest comparison: the stored URI must be the request,
            // once a scheme prefix and a trailing slash are discounted. No
            // port stripping and no registrable-domain or subdomain widening,
            // so `cdn.example.com` and `a.shop.example.com` are *different*
            // sites from `shop.example.com`.
            //
            // Note the caller has already normalised the request host, so
            // `exact` cannot tell `www.shop.example.com` from
            // `shop.example.com`: the autofill service forwards a host, not
            // the full URL. Distinguishing those needs a full-URL request.
            let saved = strip_scheme(uri);
            let query = strip_scheme(domain);
            if !saved.is_empty() && saved == query {
                SCORE_URI_EXACT
            } else {
                0
            }
        }
        UriMatchMode::Host => {
            let saved = normalise_domain(uri);
            let query = normalise_domain(domain);
            if !saved.is_empty() && saved == query {
                SCORE_URI_HOST
            } else {
                0
            }
        }
        UriMatchMode::StartsWith => {
            // Normalise both sides: a stored `https://Example.com/login` or an
            // uppercase host must match the lowercased request host.
            let saved = normalise_domain(uri);
            let query = normalise_domain(domain);
            if !saved.is_empty() && query.starts_with(&saved) {
                SCORE_URI_PREFIX
            } else {
                0
            }
        }
        UriMatchMode::Regex => {
            match regex::Regex::new(&format!("(?i)^{}$", entry.pattern)) {
                Ok(re) => {
                    if re.is_match(domain) {
                        SCORE_URI_REGEX
                    } else {
                        0
                    }
                }
                // An unparseable pattern must never widen what is offered.
                Err(_) => 0,
            }
        }
        UriMatchMode::Domain => domain_match_score(uri, domain),
    }
}

/// Rank how well a saved URL/domain `record_str` matches the queried host.
///
/// Exact host > parent/child host > same registrable domain. Labels alone are
/// never compared: `github.io` and `github.com` are different registrable
/// domains, as are `foo.github.io` and `bar.github.io`.
pub(crate) fn domain_match_score(record_str: &str, query_str: &str) -> i32 {
    let r = normalise_domain(record_str);
    let q = normalise_domain(query_str);
    if r.is_empty() || q.is_empty() {
        return 0;
    }
    if r == q {
        return SCORE_EXACT_HOST;
    }
    // Asymmetric: a credential saved on a parent site covers its subdomains
    // (`example.com` → `auth.example.com`), but a credential saved on one
    // subdomain never covers the root or a sibling (`admin.example.com` must
    // not be offered on `example.com` or `mail.example.com`).
    if r.contains('.') && q.ends_with(&format!(".{}", r)) {
        return SCORE_HOST_FAMILY;
    }
    // Same registrable domain still matches only in the parent direction
    // above; siblings and the reverse direction score 0.
    0
}

/// Rank a record title against the queried host.
///
/// A hostname-shaped title ("github.com", "auth.github.com") is compared like
/// a URL, capped below real URL matches. A bare word ("GitHub") matches the
/// query's primary label — the legacy behaviour for records whose URL was never
/// filled in — at a deliberately low rank.
pub(crate) fn title_match_score(title: &str, query_str: &str) -> i32 {
    let t = normalise_domain(title);
    let q = normalise_domain(query_str);
    if t.is_empty() || q.is_empty() {
        return 0;
    }
    if t.contains('.') {
        let score = domain_match_score(&t, &q);
        return if score > 0 {
            score.min(SCORE_TITLE_HOST)
        } else {
            0
        };
    }
    let q_label = extract_domain_label(&q);
    if t.len() >= 3 && !q_label.is_empty() && t == q_label {
        SCORE_TITLE_LABEL
    } else {
        0
    }
}

/// Rank a free-text notes field against the queried host (weakest signal).
pub(crate) fn notes_match_score(notes: &str, query_str: &str) -> i32 {
    let notes_lower = notes.to_lowercase();
    let query = query_str.trim().to_lowercase();
    if query.is_empty() || !query.contains('.') {
        return 0;
    }
    if notes_lower.contains(&query) {
        SCORE_NOTES
    } else {
        0
    }
}

/// True when a string is shaped like an Android package name
/// (`com.example.app`) rather than a domain or a display title.
///
/// Uses the same first-segment test as [extract_domain_label]'s package
/// branch, so a string is never interpreted both ways: package-shaped titles
/// are app identities and must be excluded from domain matching.
pub(crate) fn looks_like_package(s: &str) -> bool {
    let parts: Vec<&str> = s.split('.').collect();
    parts.len() >= 3
        && (parts[0] == "com"
            || parts[0] == "org"
            || parts[0] == "net"
            || parts[0] == "io"
            || parts[0] == "app"
            || parts[0] == "de")
}

/// Extract the brand label from an Android package name.
///
/// Convention: `com.<brand>.<app>[.<sub>]` or `<brand>.<app>` → the
/// second segment when the first is a TLD-like prefix, otherwise the
/// first.
///
/// Examples:
/// - `com.spotify.music` → `"spotify"`
/// - `com.google.android.gm` → `"google"` (a real brand; whether to trust
///   it at match time is the caller's job — `package_matches` rejects it
///   via `is_generic_package_label` only if the label is on the generic
///   list)
/// - `com.slack` → `"slack"`
/// - `org.mozilla.firefox` → `"mozilla"`
/// - `com.something.slack` → `"something"` (the *second* segment always),
///   so `fill_records_for_domain("", "com.something.slack")` matches a
///   title labelled "Something", not "Slack" — a record titled "Slack"
///   must instead sit at a URL whose domain label agrees with "slack" (or
///   have no URL and be matched by `fill_password`/`fill_records_for_domain`
///   via the title fallback when the label is not generic). This asymmetry
///   is intentional: package labels are weak signals and should not
///   override a disagreeing URL domain.
pub(crate) fn extract_package_label(package: &str) -> String {
    let parts: Vec<&str> = package.split('.').collect();
    if parts.len() < 2 {
        return String::new();
    }
    // Skip common TLDs used as first segment in package names.
    // The second segment is almost always the brand/company name:
    //   com.spotify.music → "spotify"
    //   com.slack         → "slack"
    //   org.mozilla.firefox → "mozilla"
    //   com.github.android → "github"
    let prefix = parts[0];
    let is_tld_prefix = prefix == "com"
        || prefix == "org"
        || prefix == "net"
        || prefix == "io"
        || prefix == "app"
        || prefix == "de";
    if is_tld_prefix {
        parts[1].to_string()
    } else {
        parts[0].to_string()
    }
}

/// Package-name segments that identify a vendor namespace or platform rather
/// than a service. A label drawn from one of these carries no useful signal
/// for matching credentials and is rejected before the title fallback runs.
const GENERIC_PACKAGE_LABELS: &[&str] = &[
    "android", "app", "apps", "client", "company", "corp", "inc", "llc", "ltd", "mobile",
    "services", "software", "the",
];

/// True when `label` is a generic vendor/platform segment (see
/// [`GENERIC_PACKAGE_LABELS`]) rather than a service identity.
fn is_generic_package_label(label: &str) -> bool {
    GENERIC_PACKAGE_LABELS.contains(&label)
}

/// True when `haystack` contains `needle` as a whole word, i.e. delimited by
/// characters that are not alphanumeric. Used instead of a substring test so
/// that "spotify" matches "Spotify" and "Spotify Premium" but not
/// "spotifymusic" or "notspotify".
fn contains_word(haystack: &str, needle: &str) -> bool {
    if needle.is_empty() {
        return false;
    }
    haystack
        .split(|c: char| !c.is_alphanumeric())
        .any(|word| word == needle)
}

/// Rank how well a vault record matches a native Android app by package name.
///
/// Matching priority:
/// 1. **Exact package match in notes** — records saved via autofill store
///    `"Captured from <package>"` in notes (see autofill_bridge.dart).
/// 2. **Raw package string in notes** — e.g. a user note naming the package.
/// 3. **Package string in title or URL** — user manually entered the package.
/// 4. **App label match** — the extracted label (e.g. "spotify" from
///    "com.spotify.music") agrees with the record's URL label, or — only for
///    a URL-less record — appears as a whole word in the title. The label must
///    be ≥4 characters and not a generic vendor/platform segment.
pub(crate) fn package_match_score_fields(
    title: &str,
    url: Option<&str>,
    uris: &[crate::vault::records::RecordUri],
    notes: Option<&str>,
    pkg_lower: &str,
    pkg_label: &str,
) -> i32 {
    let mut score = 0i32;

    // 1. Check notes for the package string (low-rank fallback).
    if let Some(notes) = notes {
        let notes_lower = notes.to_lowercase();
        if notes_lower.contains(pkg_lower) {
            score = score.max(SCORE_PACKAGE_NOTE);
        }
    }

    // 2. Package string in title or the record's primary URI.
    let title_lower = title.to_lowercase();
    if title_lower == pkg_lower || title_lower.contains(pkg_lower) {
        score = score.max(SCORE_PACKAGE_TEXT);
    }
    let primary = if uris.is_empty() {
        url.unwrap_or_default().to_string()
    } else {
        primary_uri(uris).unwrap_or_default()
    };
    if primary.to_lowercase().contains(pkg_lower) {
        score = score.max(SCORE_PACKAGE_TEXT);
    }

    // 3. App label match — only when the label is substantial (≥4 chars) and
    //    not a generic vendor/platform segment, to avoid false positives like
    //    "android" (from com.android.chrome) matching unrelated records.
    if pkg_label.len() >= 4 && !is_generic_package_label(pkg_label) {
        if primary.is_empty() {
            if !title_lower.contains('.') && contains_word(&title_lower, pkg_label) {
                score = score.max(SCORE_PACKAGE_LABEL_TITLE);
            }
        } else {
            let url_label = extract_domain_label(&normalise_domain(&primary));
            if !url_label.is_empty() && url_label == pkg_label {
                score = score.max(SCORE_PACKAGE_LABEL_URL);
            }
        }
    }

    score
}

#[allow(dead_code)]
fn package_match_score(pt: &RecordPlaintext, pkg_lower: &str, pkg_label: &str) -> i32 {
    let primary_opt = if pt.uris.is_empty() {
        if let Some(url) = &pt.url {
            Some(url.clone())
        } else {
            pt.login.as_ref().and_then(|l| primary_uri(&l.uris))
        }
    } else {
        primary_uri(&pt.uris)
    };
    package_match_score_fields(
        &pt.title,
        primary_opt.as_deref(),
        &pt.uris,
        pt.notes.as_deref(),
        pkg_lower,
        pkg_label,
    )
}
