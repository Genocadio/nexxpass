package com.nexxserve.nexxpass.autofill

/**
 * How many vault records one fill response may offer, and how many of them
 * the keyboard may show inline.
 *
 * Bitwarden keeps these as two separate limits and so does this file. They
 * answer different questions and are bounded by different things:
 *
 *  - the **dropdown** is capped at 3 records (MAX_DROPDOWN_DATASETS) to minimize
 *    eager plaintext exposure in Android's system_server; remaining records stay
 *    reachable through the authenticated "Search NexxPass" row;
 *  - the **inline chips** share a single strip above the keyboard that the
 *    IME itself is willing to fill, so the spec list is the hard ceiling and a
 *    long vault makes no difference.
 *
 * Driving both from one constant is what made neither limit right: a vault of
 * 30 logins either showed 30 rows and 30 chips, or hid everything past the
 * 8th record in both. Anything past a cap stays reachable through the
 * "Search NexxPass" row.
 *
 * Free of `android.*` so it unit-tests on the JVM, and takes a spec *count*
 * rather than the spec list so the reservation arithmetic can be tested
 * without constructing framework objects.
 */
internal object AutofillDatasetLimits {

    /**
     * Dropdown rows for vault records. Capped at 3 to avoid eager decryption of
     * large numbers of credentials into Android's system_server. Remaining
     * records stay reachable through the "Search NexxPass" row.
     */
    const val MAX_DROPDOWN_DATASETS = 3

    /**
     * Keyboard suggestion chips for vault records.
     *
     * Matches Bitwarden's `MAX_INLINE_SUGGESTION_COUNT`.
     *
     * Five is also the practical ceiling: Android supplies one
     * `InlinePresentationSpec` per icon the app published, and a keyboard
     * that publishes one icon publishes one or two.
     */
    const val MAX_INLINE_DATASETS = 5

    /**
     * How many of the available inline specs a vault record may take.
     *
     * The specs are consumed in order, so the tail of the list is where the
     * app's own affordances live and a record that took them would hide the
     * one row that reaches the rest of the vault. Reserving from the end:
     *
     *  - the last spec is the "Search NexxPass" row, always;
     *  - the one before it is the "Generate password" row, but only when no
     *    record matched this form — once a record fills the form there is
     *    nothing to generate, and [hasReservedExtra] says so.
     *
     * @param specCount how many specs the IME supplied; 0 when it supplied none.
     * @param hasReservedExtra whether the "Generate password" row is present.
     */
    fun inlineSpecCount(specCount: Int, hasReservedExtra: Boolean = false): Int {
        val reserved = 1 + if (hasReservedExtra) 1 else 0
        val available = (specCount - reserved).coerceAtLeast(0)
        return available.coerceAtMost(MAX_INLINE_DATASETS)
    }

    /**
     * Datasets a response should build for a vault, after both caps.
     *
     * A record with no spec left still gets a dropdown row: the cap on chips
     * must not silently drop the record from the list the user can open.
     */
    fun dropdownDatasetCount(recordCount: Int): Int =
        recordCount.coerceIn(0, MAX_DROPDOWN_DATASETS)
}
