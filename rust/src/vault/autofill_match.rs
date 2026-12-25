//! Pure autofill request rules: which record types a form may be offered,
//! and when a page's scheme refuses a record. The scoring lives in
//! `api::match_ranks`; this module holds the gates around it, so the Flutter
//! bridge, a future native (JNI) path and the tests share one copy.
//! Cases: `docs/vectors/autofill-match.json` (run by `tests::autofill_vectors`).

use super::records::RecordType;

/// The kind of form the service parsed, as sent by the platform side.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FormKind {
    Login,
    Card,
    Identity,
    /// The form could not be classified: logins, cards and identities.
    Any,
}

impl FormKind {
    /// Reads the platform's string. Anything unknown is a login form, the
    /// narrowest kind that still serves the common case: an unknown value
    /// must never widen what is offered.
    pub fn parse(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "card" => FormKind::Card,
            "identity" => FormKind::Identity,
            "any" => FormKind::Any,
            _ => FormKind::Login,
        }
    }

    /// Whether a record of `record_type` may be offered on this form. Only
    /// logins, cards and identities are ever offered; Environment, SSH key,
    /// authenticator, note, Wi-Fi, API and database records never are.
    pub fn accepts(self, record_type: RecordType) -> bool {
        match record_type {
            RecordType::Login => matches!(self, FormKind::Login | FormKind::Any),
            RecordType::Card => matches!(self, FormKind::Card | FormKind::Any),
            RecordType::Identity => matches!(self, FormKind::Identity | FormKind::Any),
            _ => false,
        }
    }
}

/// Whether a record saved under `record_url` may be offered on a page served
/// over `request_scheme`. One combination is refused: an `https` record on
/// an `http` page, which could be anyone on the network path. An unknown or
/// empty scheme (native apps, old Android) allows everything.
pub fn scheme_allows(request_scheme: &str, record_url: Option<&str>) -> bool {
    if !request_scheme.trim().eq_ignore_ascii_case("http") {
        return true;
    }
    let url = record_url.unwrap_or_default().trim();
    !url.get(..8)
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case("https://"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unknown_kinds_never_widen() {
        assert_eq!(FormKind::parse("password"), FormKind::Login);
        assert_eq!(FormKind::parse(""), FormKind::Login);
        assert_eq!(FormKind::parse(" Identity "), FormKind::Identity);
        assert!(!FormKind::parse("bogus").accepts(RecordType::Card));
    }

    #[test]
    fn only_fillable_types_are_offered() {
        for kind in [
            FormKind::Login,
            FormKind::Card,
            FormKind::Identity,
            FormKind::Any,
        ] {
            for t in [
                RecordType::Environment,
                RecordType::SshKey,
                RecordType::Authenticator,
                RecordType::Passkey,
                RecordType::SecureNote,
            ] {
                assert!(!kind.accepts(t), "{kind:?} offered {t:?}");
            }
        }
    }

    #[test]
    fn https_records_stay_off_http_pages() {
        assert!(!scheme_allows("http", Some("https://bank.example")));
        assert!(!scheme_allows("HTTP", Some(" HTTPS://bank.example/login")));
        assert!(scheme_allows("https", Some("https://bank.example")));
        assert!(scheme_allows("http", Some("http://router.example")));
        assert!(scheme_allows("http", Some("bank.example")));
        assert!(scheme_allows("http", None));
        assert!(scheme_allows("", Some("https://bank.example")));
    }
}
