# Vendored assets

## `eff_large_wordlist.txt`

**EFF Large Wordlist for Passphrases**
© Electronic Frontier Foundation — licensed under
[Creative Commons Attribution 3.0 United States](https://creativecommons.org/licenses/by/3.0/us/)
(SPDX: `CC-BY-3.0-US`).

- Source: <https://www.eff.org/files/2016/07/18/eff_large_wordlist.txt>
- Retrieved from: <https://www.eff.org/document/passphrase-wordlists>
- Size: 7,776 entries, one `<dice digits>\t<word>` pair per line
- Used by: `crate::generator::generate_passphrase`

### Why this file is vendored

The list is committed to the repository rather than pulled from a crate or
downloaded at build time so that:

1. the exact bytes that per-word entropy depends on are under version control
   and reviewable in a diff;
2. generation never depends on network access at build or run time; and
3. a substituted or truncated list cannot silently weaken generated passphrases.

`crate::generator::eff_wordlist` parses this file and **hard-fails** unless it
contains exactly 7,776 words, because `log₂(7776) ≈ 12.93` bits per word is only
correct for that count. The count is also asserted by
`tests::generator_tests::tests::test_passphrase_wordlist_integrity`, so any
modification to this file that changes the entry count fails the test suite.

### Modifying this file

Do not edit, reorder, filter, or trim the wordlist. Any change alters the
entropy and reproducibility guarantees of generated passphrases. To update the
asset, replace it wholesale from the EFF source above and update the retrieval
date in this file.
