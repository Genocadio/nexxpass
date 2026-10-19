package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.content.SharedPreferences

/**
 * The last record used per web domain: recent-first ordering, and the
 * cross-step memory a multi-step login needs.
 *
 * Android's public autofill API offers no dataset-commit callback — the
 * framework never tells a service which dataset it applied — so what feeds
 * this store is what *is* observable:
 *
 *  - a fill request whose identifier field or displayed form text already
 *    names a saved record ([AutofillRanking]'s structure inference, recorded
 *    here when it matches),
 *  - an explicit pick in the "Search NexxPass" UI, where the choice is known
 *    by construction, and
 *  - a save whose submitted username matched a stored record — the login just
 *    named that account the one in use on this site, whether the capture is
 *    written directly, queued and drained after an unlock
 *    ([AutofillAuthActivity]), or held for the user's update/discard answer.
 *
 * Scoped by domain alone, per the web-identity rule in
 * [AutofillMatchTarget]: a credential captured through any app must rank on
 * the same domain, and a request with no domain (a native app) never reads or
 * writes this store.
 *
 * Only a domain, a record UUID and a timestamp are kept — no usernames, no
 * passwords — so plain SharedPreferences is the right home, and entries past
 * [MAX_ENTRIES] are pruned oldest-first on every write.
 */
object AutofillRecencyStore {
    private const val PREFS_NAME = "nxp_autofill_recency"
    private const val MAX_ENTRIES = 64

    @Volatile
    private var prefs: SharedPreferences? = null

    private fun prefs(context: Context): SharedPreferences =
        prefs ?: synchronized(this) {
            prefs ?: context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .also { prefs = it }
        }

    /** The record last used for [domain], or null when none was ever seen. */
    fun lastUsedUuid(context: Context, domain: String): String? {
        if (domain.isEmpty()) return null
        val raw = prefs(context).getString("last:$domain", null) ?: return null
        return raw.substringBefore('|').takeIf { it.isNotEmpty() }
    }

    /** Remember that [uuid] was just used for [domain]. */
    fun noteUsed(context: Context, domain: String, uuid: String) {
        if (domain.isEmpty() || uuid.isEmpty()) return
        val store = prefs(context)
        val editor = store.edit().putString("last:$domain", "$uuid|${System.currentTimeMillis()}")
        pruneOldest(store, editor)
        editor.apply()
    }

    /**
     * Drop everything but the newest [MAX_ENTRIES] before the write lands.
     *
     * The file holds one small entry per domain — 64 is decades of browsing —
     * so a full scan here costs nothing and keeps the file from growing
     * without bound on a device that visits one site per letter.
     */
    private fun pruneOldest(store: SharedPreferences, editor: SharedPreferences.Editor) {
        val all = store.all
        if (all.size < MAX_ENTRIES) return
        all.entries
            .sortedBy { it.value?.toString()?.substringAfter('|', "0")?.toLongOrNull() ?: 0L }
            .take(all.size - MAX_ENTRIES + 1)
            .forEach { (key, _) -> editor.remove(key) }
    }
}
