//! Authenticator (TOTP) known-answer and parsing tests.
//!
//! The code vectors are the published test vectors from RFC 4226 Appendix D
//! (HOTP) and RFC 6238 Appendix B (TOTP, all three algorithms); the base32
//! vectors are RFC 4648 §10. The rest is the `otpauth://` accept/reject
//! matrix for `parse_stored`.

#[cfg(test)]
mod tests {
    use crate::vault::totp::{
        decode_base32, generate, parse_stored, TotpAlgorithm, TotpParams, DEFAULT_DIGITS,
        DEFAULT_PERIOD, MIN_SECRET_BYTES,
    };

    fn params(secret: &[u8], period: u32, digits: u8, algorithm: TotpAlgorithm) -> TotpParams {
        TotpParams {
            secret: secret.to_vec(),
            period,
            digits,
            algorithm,
        }
    }

    // ── RFC 4226 Appendix D (HOTP) ───────────────────────────────────────────

    /// The RFC 4226 key is the ASCII string itself, and a TOTP step of one
    /// second makes `counter = timestamp`, which is exactly the HOTP counter
    /// the table lists.
    #[test]
    fn rfc4226_appendix_d_vectors() {
        let key = b"12345678901234567890";
        let expected = [
            "755224", "287082", "359152", "969429", "338314", //
            "254676", "287922", "162583", "399871", "520489",
        ];
        for (counter, want) in expected.iter().enumerate() {
            let p = params(key, 1, 6, TotpAlgorithm::Sha1);
            let got = generate(&p, counter as i64);
            assert_eq!(&got.code, want, "counter {}", counter);
        }
    }

    // ── RFC 6238 Appendix B (TOTP, SHA-1 / SHA-256 / SHA-512) ────────────────

    fn assert_totp(secret: &[u8], algorithm: TotpAlgorithm, timestamp: i64, want: &str) {
        let p = params(secret, 30, 8, algorithm);
        let got = generate(&p, timestamp);
        assert_eq!(&got.code, want, "t={} {}", timestamp, algorithm.as_str());
    }

    #[test]
    fn rfc6238_sha1_vectors() {
        let key = b"12345678901234567890";
        for (t, want) in [
            (59, "94287082"),
            (1_111_111_109, "07081804"),
            (1_111_111_111, "14050471"),
            (1_234_567_890, "89005924"),
            (2_000_000_000, "69279037"),
            (20_000_000_000, "65353130"),
        ] {
            assert_totp(key, TotpAlgorithm::Sha1, t, want);
        }
    }

    #[test]
    fn rfc6238_sha256_vectors() {
        let key = b"12345678901234567890123456789012";
        for (t, want) in [
            (59, "46119246"),
            (1_111_111_109, "68084774"),
            (1_111_111_111, "67062674"),
            (1_234_567_890, "91819424"),
            (2_000_000_000, "90698825"),
            (20_000_000_000, "77737706"),
        ] {
            assert_totp(key, TotpAlgorithm::Sha256, t, want);
        }
    }

    #[test]
    fn rfc6238_sha512_vectors() {
        let key = b"1234567890123456789012345678901234567890123456789012345678901234";
        for (t, want) in [
            (59, "90693936"),
            (1_111_111_109, "25091201"),
            (1_111_111_111, "99943326"),
            (1_234_567_890, "93441116"),
            (2_000_000_000, "38618901"),
            (20_000_000_000, "47863826"),
        ] {
            assert_totp(key, TotpAlgorithm::Sha512, t, want);
        }
    }

    // ── Countdown ────────────────────────────────────────────────────────────

    #[test]
    fn remaining_counts_down_to_the_step_boundary() {
        let p = params(b"12345678901234567890", 30, 6, TotpAlgorithm::Sha1);
        assert_eq!(generate(&p, 0).remaining, 30);
        assert_eq!(generate(&p, 29).remaining, 1);
        assert_eq!(generate(&p, 30).remaining, 30);
        assert_eq!(generate(&p, 59).remaining, 1);
        // A clock before the epoch clamps instead of wrapping.
        assert_eq!(generate(&p, -5).remaining, 30);
    }

    // ── base32 (RFC 4648 §10) ────────────────────────────────────────────────

    #[test]
    fn rfc4648_base32_vectors() {
        for (encoded, want) in [
            ("MY======", "f"),
            ("MZXQ====", "fo"),
            ("MZXW6===", "foo"),
            ("MZXW6YQ=", "foob"),
            ("MZXW6YTB", "fooba"),
            ("MZXW6YTBOI======", "foobar"),
        ] {
            assert_eq!(decode_base32(encoded).expect(encoded), want.as_bytes());
        }
    }

    #[test]
    fn base32_is_case_insensitive_and_tolerates_separators() {
        let upper = decode_base32("MZXW6YTB").expect("upper");
        for variant in [
            "mzxw6ytb",
            "MZXW 6YTB",
            "mzxw-6ytb",
            "MZXW_6YTB",
            "mzxw\n6ytb",
        ] {
            assert_eq!(decode_base32(variant).expect(variant), upper, "{}", variant);
        }
    }

    #[test]
    fn base32_rejects_bad_alphabet_and_lengths() {
        // Not in the RFC 4648 alphabet (0, 1, 8, 9 are not base32 characters).
        assert!(decode_base32("0123456789").is_err());
        // Lengths where len % 8 ∈ {1, 3, 6} cannot encode whole bytes.
        assert!(decode_base32("A").is_err());
        assert!(decode_base32("ABC").is_err());
        assert!(decode_base32("ABCDEF").is_err());
        // Padding before real data is nonsense.
        assert!(decode_base32("=MZXW6YTB").is_err());
        assert!(decode_base32("").is_err());
    }

    // ── parse_stored: bare keys ──────────────────────────────────────────────

    #[test]
    fn bare_base32_key_uses_defaults() {
        let setup = parse_stored("JBSWY3DPEHPK3PXP").expect("valid");
        assert_eq!(setup.params.period, DEFAULT_PERIOD);
        assert_eq!(setup.params.digits, DEFAULT_DIGITS);
        assert_eq!(setup.params.algorithm, TotpAlgorithm::Sha1);
        assert_eq!(setup.params.secret.len(), 10);
        assert!(setup.issuer.is_empty());
        assert!(setup.account.is_empty());
    }

    #[test]
    fn bare_key_is_trimmed_and_lengths_enforced() {
        assert!(parse_stored("   JBSWY3DPEHPK3PXP  ").is_ok());
        // 8 base32 characters decode to 5 bytes, under the 10-byte floor.
        let short = "ABCDEFGH";
        assert_eq!(decode_base32(short).expect("decodes").len(), 5);
        let err = parse_stored(short).expect_err("too short");
        assert!(err.contains("too short"), "{}", err);
        assert!(parse_stored("").is_err());
        assert!(parse_stored("   ").is_err());
    }

    // ── parse_stored: otpauth:// URIs ────────────────────────────────────────

    const FULL_URI: &str = "otpauth://totp/Example.com:alice@example.com\
        ?secret=JBSWY3DPEHPK3PXP&issuer=Example.com&period=60&digits=8&algorithm=SHA256";

    #[test]
    fn otpauth_full_setup_round_trips() {
        let setup = parse_stored(FULL_URI).expect("valid");
        assert_eq!(setup.params.secret.len(), 10);
        assert_eq!(setup.params.period, 60);
        assert_eq!(setup.params.digits, 8);
        assert_eq!(setup.params.algorithm, TotpAlgorithm::Sha256);
        assert_eq!(setup.issuer, "Example.com");
        assert_eq!(setup.account, "alice@example.com");
    }

    #[test]
    fn otpauth_scheme_and_type_are_case_insensitive() {
        let upper = FULL_URI
            .replace("otpauth", "OTPAUTH")
            .replace("totp/", "TOTP/");
        assert!(parse_stored(&upper).is_ok());
    }

    #[test]
    fn otpauth_issuer_comes_from_the_label_when_the_query_omits_it() {
        let setup =
            parse_stored("otpauth://totp/ACME%3Ajohn?secret=JBSWY3DPEHPK3PXP").expect("valid");
        assert_eq!(setup.issuer, "ACME");
        assert_eq!(setup.account, "john");
    }

    #[test]
    fn otpauth_label_without_colon_is_the_account() {
        let setup = parse_stored("otpauth://totp/bob?secret=JBSWY3DPEHPK3PXP").expect("valid");
        assert!(setup.issuer.is_empty());
        assert_eq!(setup.account, "bob");
    }

    #[test]
    fn otpauth_unknown_parameters_are_ignored() {
        let uri = "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&image=https%3A%2F%2Fx&foo=1";
        assert!(parse_stored(uri).is_ok());
    }

    #[test]
    fn otpauth_algorithm_spellings_normalise() {
        for spelling in ["SHA-1", "sha1", "SHA_1", "sha 1"] {
            let uri = format!(
                "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&algorithm={}",
                spelling.replace(' ', "%20")
            );
            let setup = parse_stored(&uri).expect(spelling);
            assert_eq!(setup.params.algorithm, TotpAlgorithm::Sha1, "{}", spelling);
        }
    }

    #[test]
    fn otpauth_rejections_are_specific() {
        // Wrong type.
        let err =
            parse_stored("otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP&counter=1").expect_err("hotp");
        assert!(err.contains("HOTP"), "{}", err);
        assert!(parse_stored("otpauth://weird/x?secret=JBSWY3DPEHPK3PXP").is_err());
        // Missing secret.
        let err = parse_stored("otpauth://totp/x?period=30").expect_err("no secret");
        assert!(err.contains("secret"), "{}", err);
        // Bad parameters.
        assert!(parse_stored("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&period=0").is_err());
        assert!(parse_stored("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&period=abc").is_err());
        assert!(parse_stored("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&digits=5").is_err());
        assert!(parse_stored("otpauth://totp/x?secret=JBSWY3DPEHPK3PXP&algorithm=MD5").is_err());
        // A secret that is not base32.
        assert!(parse_stored("otpauth://totp/x?secret=not%21base32").is_err());
    }

    #[test]
    fn errors_never_echo_the_secret() {
        // The message is shown verbatim in the UI; the input may be the key.
        let bad = "ZZZZZZZZZZZ"; // alphabet-valid, but 11 chars cannot encode whole bytes
        let err = parse_stored(bad).expect_err("tail dropped");
        assert!(!err.contains(bad));
        let err = parse_stored("JBSWY3DP!!!").expect_err("bad alphabet");
        assert!(!err.contains("JBSWY3DP"));
    }

    // ── End-to-end ───────────────────────────────────────────────────────────

    /// Parser + generator together: a full `otpauth://` URI whose parts are
    /// the RFC 6238 SHA-1 vector's parts must produce the published code.
    #[test]
    fn end_to_end_otpauth_uri_reproduces_the_rfc6238_vector() {
        let uri = "otpauth://totp/RFC:foo@bar?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&period=30&digits=8&algorithm=SHA1";
        let setup = parse_stored(uri).expect("valid");
        assert_eq!(setup.params.secret.len(), 20);
        assert_eq!(setup.issuer, "RFC");
        assert_eq!(setup.account, "foo@bar");
        let out = generate(&setup.params, 59);
        assert_eq!(out.code, "94287082");
        assert_eq!(out.remaining, 1);
    }

    #[test]
    fn parsed_key_generates_a_six_digit_code() {
        let setup = parse_stored("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ").expect("valid");
        // The classic RFC 4226 key: base32("12345678901234567890"), 20 bytes.
        assert_eq!(setup.params.secret.len(), 20);
        assert!(setup.params.secret.len() >= MIN_SECRET_BYTES);
        let out = generate(&setup.params, 1_234_567_890);
        assert_eq!(out.code.len(), 6);
        assert!(out.code.chars().all(|c| c.is_ascii_digit()));
        assert!((1..=setup.params.period).contains(&out.remaining));
    }

    #[test]
    fn generated_code_is_stable_within_a_step_and_changes_after() {
        let setup = parse_stored("JBSWY3DPEHPK3PXP").expect("valid");
        // Step boundaries fall on multiples of 30: …999_999_990…1_000_000_019,
        // then the next step starts at 1_000_000_020.
        let a = generate(&setup.params, 1_000_000_000);
        let b = generate(&setup.params, 1_000_000_019);
        let c = generate(&setup.params, 1_000_000_020);
        assert_eq!(a.code, b.code);
        assert_ne!(a.code, c.code);
    }
}
