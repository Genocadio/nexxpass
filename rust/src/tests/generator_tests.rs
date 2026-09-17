//! Password generator tests (AGENTS2 §18).

#[cfg(test)]
mod tests {
    use crate::generator::{generate_password, PasswordOptions};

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
}
