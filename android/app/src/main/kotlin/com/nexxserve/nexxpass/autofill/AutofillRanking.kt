package com.nexxserve.nexxpass.autofill

/**
 * Ordering of login records inside one fill response: which credential the
 * screen is *already using* goes first.
 *
 * The dropdown and the keyboard chips both follow the order records are
 * passed here, and the response keeps only the first
 * [AutofillDatasetLimits.MAX_DROPDOWN_DATASETS] — so promotion happens before
 * the cap and the promoted record can never be the one that gets cut.
 *
 * Two signals, strongest first:
 *
 *  1. **The screen says so.** [siteEvidence] is what the structure currently
 *     holds that names an account: the identifier field's own value (a
 *     prefilled email, or the username a previous step filled) and the plain
 *     text displayed beside the form — how a second-step page shows the email
 *     it collected on the first, above the password box. Matching is exact
 *     (trimmed, case-insensitive): a page that *displays* a saved username is
 *     about that account, and nothing weaker than exact equality would be
 *     safe to act on.
 *
 *     What a structure holds depends on the client: compat-mode browsers and
 *     native apps expose field values and page text, while a native-mode
 *     Chromium browser (Chrome/Brave today) exposes neither in a fill request
 *     — only form controls, without values. On those clients this signal
 *     never fires, and signal 2 — fed by saves and search picks — is what
 *     carries the account from the first completed login onward.
 *  2. **The last pick.** [recentUuid] is the record last used for this same
 *     domain (see [AutofillRecencyStore]) — the recent-first ordering 1Password
 *     and Apple Passwords do, and what lets a two-login account be picked once
 *     from the second visit on.
 *
 * Otherwise the Rust matcher's order stands: exact host, then subdomain, then
 * registrable domain, then title/notes heuristics.
 *
 * Free of `android.*` so it unit-tests on the JVM.
 */
internal object AutofillRanking {

    data class Result(
        /** The records to offer, in order. */
        val records: List<Map<String, Any?>>,
        /**
         * The record the screen's own content proved to be the one in use,
         * for [AutofillRecencyStore] to remember. Null when nothing matched —
         * a recency promotion is already known history and is not re-noted.
         */
        val matchedUuid: String? = null,
    )

    fun rank(
        records: List<Map<String, Any?>>,
        siteEvidence: List<String>,
        recentUuid: String?,
    ): Result {
        if (records.isEmpty()) return Result(records)

        if (siteEvidence.isNotEmpty()) {
            val evidence = siteEvidence.map { it.trim() }.filter { it.isNotEmpty() }
            val hit = records.firstOrNull { record ->
                val username = (record["username"] as? String)?.trim().orEmpty()
                username.isNotEmpty() && evidence.any { it.equals(username, ignoreCase = true) }
            }
            if (hit != null) {
                return Result(
                    records = promote(records, hit),
                    matchedUuid = hit["uuid"] as? String,
                )
            }
        }

        if (recentUuid != null) {
            val hit = records.firstOrNull { (it["uuid"] as? String) == recentUuid }
            if (hit != null) return Result(records = promote(records, hit))
        }

        return Result(records)
    }

    /** Move [record] to the front; every other record keeps matcher order. */
    private fun promote(
        records: List<Map<String, Any?>>,
        record: Map<String, Any?>,
    ): List<Map<String, Any?>> {
        if (records.firstOrNull() === record) return records
        return listOf(record) + records.filter { it !== record }
    }
}
