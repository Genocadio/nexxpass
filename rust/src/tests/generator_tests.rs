//! Password generator tests (AGENTS2 §18).

#[cfg(test)]
mod tests {
    use crate::generator::{
        eff_wordlist, generate_passphrase, generate_password, passphrase_entropy_bits,
        PassphraseOptions, PasswordOptions, EFF_LARGE_WORD_COUNT, MAX_PASSPHRASE_WORDS,
        MIN_PASSPHRASE_WORDS,
    };

    fn phrase_opts(
        word_count: usize,
        separator: &str,
        include_number: bool,
        capitalize: bool,
    ) -> PassphraseOptions {
        PassphraseOptions {
            word_count,
            separator: separator.to_string(),
            include_number,
            capitalize,
        }
    }

    fn opts(
        length: usize,
        upper: bool,
        lower: bool,
        digits: bool,
        symbols: bool,
    ) -> PasswordOptions {
        PasswordOptions {
            length,
            use_uppercase: upper,
            use_lowercase: lower,
            use_digits: digits,
            use_symbols: symbols,
            exclude_ambiguous: false,
        }
    }

    #[test]
    fn test_generator_produces_correct_length() {
        for length in [8, 12, 16, 20, 32, 64, 128] {
            let pw = generate_password(&opts(length, true, true, true, true)).expect("generate");
            assert_eq!(pw.len(), length, "Length mismatch for target={}", length);
        }
    }

    #[test]
    fn test_generator_honours_uppercase_only() {
        let pw = generate_password(&opts(20, true, false, false, false)).expect("generate");
        assert!(
            pw.chars().all(|c| c.is_ascii_uppercase()),
            "Should only contain uppercase"
        );
    }

    #[test]
    fn test_generator_honours_lowercase_only() {
        let pw = generate_password(&opts(20, false, true, false, false)).expect("generate");
        assert!(
            pw.chars().all(|c| c.is_ascii_lowercase()),
            "Should only contain lowercase"
        );
    }

    #[test]
    fn test_generator_honours_digits_only() {
        let pw = generate_password(&opts(20, false, false, true, false)).expect("generate");
        assert!(
            pw.chars().all(|c| c.is_ascii_digit()),
            "Should only contain digits"
        );
    }

    #[test]
    fn test_generator_guarantees_one_of_each_enabled_class() {
        // With all classes enabled, each must appear at least once.
        let pw = generate_password(&opts(20, true, true, true, true)).expect("generate");
        assert!(
            pw.chars().any(|c| c.is_ascii_uppercase()),
            "Missing uppercase"
        );
        assert!(
            pw.chars().any(|c| c.is_ascii_lowercase()),
            "Missing lowercase"
        );
        assert!(pw.chars().any(|c| c.is_ascii_digit()), "Missing digit");
        assert!(
            pw.chars().any(|c| c.is_ascii_punctuation()),
            "Missing symbol"
        );
    }

    #[test]
    fn test_generator_excludes_ambiguous_chars() {
        let mut opts = opts(50, true, true, true, true);
        opts.exclude_ambiguous = true;
        let pw = generate_password(&opts).expect("generate");
        let ambiguous = "0O1lI|";
        assert!(
            !pw.chars().any(|c| ambiguous.contains(c)),
            "Password contains ambiguous character: {}",
            pw.as_str()
        );
    }

    #[test]
    fn test_generator_no_class_enabled_returns_error() {
        let result = generate_password(&opts(20, false, false, false, false));
        assert!(result.is_err(), "Should fail with no classes enabled");
    }

    #[test]
    fn test_generator_min_length_clamped() {
        // Length below 8 should be clamped to 8.
        let pw = generate_password(&opts(1, true, true, false, false)).expect("generate");
        assert_eq!(pw.len(), 8, "Should clamp to minimum 8");
    }

    #[test]
    fn test_generator_uniqueness() {
        // Two generated passwords of same options should (with overwhelming probability) differ.
        let pw1 = generate_password(&opts(20, true, true, true, true)).expect("gen1");
        let pw2 = generate_password(&opts(20, true, true, true, true)).expect("gen2");
        // Probability of collision with 20-char password from 90-char alphabet ≈ 0.
        assert_ne!(
            *pw1, *pw2,
            "Two generated passwords must differ (birthday bound negligible)"
        );
    }

    #[test]
    fn test_generator_character_distribution_not_obviously_biased() {
        // Chi-square test over a large sample. We use a loose threshold.
        // The goal is to catch gross bias (e.g. modulo reduction), not statistical anomalies.
        use std::collections::HashMap;

        let opts = PasswordOptions {
            length: 1,
            use_uppercase: false,
            use_lowercase: false,
            use_digits: true,
            use_symbols: false,
            exclude_ambiguous: false,
        };

        // Sample 10,000 single-digit passwords.
        let n = 10_000usize;
        let mut counts: HashMap<char, usize> = HashMap::new();
        for _ in 0..n {
            let pw = generate_password(&opts).expect("generate");
            let c = pw.chars().next().expect("non-empty");
            *counts.entry(c).or_insert(0) += 1;
        }

        let charset_size = 10; // digits 0-9
        let expected = n as f64 / charset_size as f64;

        // Each bucket should be within 30% of expected for 10,000 samples.
        // A biased generator using modulo would deviate more strongly.
        let tolerance = expected * 0.30;
        for (ch, count) in &counts {
            let deviation = (*count as f64 - expected).abs();
            assert!(
                deviation < tolerance,
                "Digit '{}' count {} deviates too far from expected {} (tolerance {})",
                ch,
                count,
                expected,
                tolerance
            );
        }
    }

    // ── Passphrase generation (EFF Large wordlist) ───────────────────────────

    #[test]
    fn test_passphrase_wordlist_integrity() {
        // Per-word entropy is only log2(7776) if the vendored asset is intact,
        // so a truncated or reformatted file must fail loudly rather than
        // silently weaken every generated passphrase.
        assert_eq!(EFF_LARGE_WORD_COUNT, 7776);

        let words = eff_wordlist().expect("wordlist loads");
        assert_eq!(
            words.len(),
            EFF_LARGE_WORD_COUNT,
            "vendored EFF wordlist must contain exactly 7776 words"
        ); // The genuine list is lowercase ASCII letters plus hyphens
           // ("drop-down", "yo-yo") — nothing else.
        for word in words {
            assert!(!word.is_empty(), "empty wordlist entry");
            assert!(
                word.chars().all(|c| c.is_ascii_lowercase() || c == '-'),
                "unexpected wordlist entry (parser drift?): {word:?}"
            );
            assert!(
                word.len() <= 9,
                "suspiciously long wordlist entry: {word:?}"
            );
        }

        // Spot-check the known first and last entries of the genuine list.
        assert_eq!(words[0], "abacus");
        assert_eq!(words[words.len() - 1], "zoom");
    }

    #[test]
    fn test_passphrase_wordlist_hyphens_preclude_hyphen_separator() {
        // Guards the rationale for the default space separator: because words
        // themselves contain hyphens, a "-" separator cannot be split back into
        // the original words. If this ever fails, the EFF list was replaced
        // with one that no longer contains hyphens and the default could be
        // reconsidered.
        let words = eff_wordlist().expect("wordlist");
        assert!(
            words.iter().any(|w| w.contains('-')),
            "EFF Large wordlist is expected to contain hyphenated words"
        );
    }

    #[test]
    fn test_passphrase_honours_word_count_and_separator() {
        // Measure word count with a space separator: it cannot occur inside a
        // wordlist entry, so the split is unambiguous.
        for count in [4usize, 6, 10, 24] {
            let phrase =
                generate_passphrase(&phrase_opts(count, " ", false, false)).expect("generate");
            assert_eq!(
                phrase.split(' ').count(),
                count,
                "expected {count} words in {phrase:?}"
            );
        }

        // A custom separator is honoured verbatim.
        let piped = generate_passphrase(&phrase_opts(5, "|", false, false)).expect("generate");
        assert_eq!(piped.split('|').count(), 5, "custom separator ignored");
        assert!(
            !piped.contains(' '),
            "space should not appear when using '|'"
        );
    }

    #[test]
    fn test_passphrase_word_count_clamped() {
        let short = generate_passphrase(&phrase_opts(1, " ", false, false)).expect("generate");
        assert_eq!(
            short.split(' ').count(),
            MIN_PASSPHRASE_WORDS,
            "too-few words must clamp up"
        );

        let long = generate_passphrase(&phrase_opts(500, " ", false, false)).expect("generate");
        assert_eq!(
            long.split(' ').count(),
            MAX_PASSPHRASE_WORDS,
            "too-many words must clamp down"
        );
    }

    #[test]
    fn test_passphrase_words_are_drawn_from_wordlist() {
        let words = eff_wordlist().expect("wordlist");
        let phrase = generate_passphrase(&phrase_opts(12, " ", false, false)).expect("generate");
        for word in phrase.split(' ') {
            assert!(
                words.iter().any(|w| w == word),
                "{word:?} is not in the EFF wordlist"
            );
        }
    }

    #[test]
    fn test_passphrase_capitalize_option() {
        let phrase = generate_passphrase(&phrase_opts(8, " ", false, true)).expect("generate");
        for word in phrase.split(' ') {
            let mut chars = word.chars();
            let first = chars.next().expect("non-empty word");
            assert!(
                first.is_ascii_uppercase(),
                "{word:?} should start uppercase"
            );
            assert!(
                chars.all(|c| c.is_ascii_lowercase()),
                "{word:?} should be otherwise lowercase"
            );
        }
    }

    #[test]
    fn test_passphrase_include_number_option() {
        let phrase = generate_passphrase(&phrase_opts(5, " ", true, false)).expect("generate");
        let last = phrase.rsplit(' ').next().expect("non-empty");
        assert!(last.len() >= 5, "last word should carry a suffix: {last:?}");

        let (word, digits) = last.split_at(last.len() - 4);
        assert!(!word.is_empty(), "suffix must follow a word: {last:?}");
        assert!(
            digits.chars().all(|c| c.is_ascii_digit()),
            "suffix must be 4 digits, got {digits:?}"
        );
    }

    #[test]
    fn test_passphrase_uniqueness() {
        let opts = phrase_opts(6, " ", false, false);
        let first = generate_passphrase(&opts).expect("gen 1");
        let second = generate_passphrase(&opts).expect("gen 2");
        // 6 words from 7776 gives ~77.5 bits; collision probability is negligible.
        assert_ne!(*first, *second, "two passphrases must differ");
    }

    #[test]
    fn test_passphrase_entropy_bits() {
        // log2(7776) ≈ 12.9256 bits per word, so 6 words ≈ 77.55 bits.
        let six = passphrase_entropy_bits(6, false);
        assert!((six - 77.55).abs() < 0.1, "6 words = {six} bits");

        // A uniform 4-digit suffix adds log2(10000) ≈ 13.2877 bits.
        let with_number = passphrase_entropy_bits(6, true);
        assert!(
            (with_number - six - 13.2877).abs() < 0.01,
            "suffix should add ~13.29 bits, got {}",
            with_number - six
        );

        assert_eq!(passphrase_entropy_bits(0, false), 0.0);
    }

    #[test]
    fn test_passphrase_word_distribution_not_obviously_biased() {
        // Draw 20,000 phrases and inspect the first word of each. Expected
        // distinct words ≈ 7181; a mis-indexed or biased draw would leave large
        // parts of the 7,776-entry list unreachable.
        use std::collections::HashSet;

        let opts = phrase_opts(4, " ", false, false);
        let mut seen: HashSet<String> = HashSet::new();
        for _ in 0..20_000 {
            let phrase = generate_passphrase(&opts).expect("generate");
            let first = phrase.split(' ').next().expect("non-empty");
            seen.insert(first.to_string());
        }

        assert!(
            seen.len() > 7_000,
            "only {} distinct words seen out of {}",
            seen.len(),
            EFF_LARGE_WORD_COUNT
        );
    }
}
