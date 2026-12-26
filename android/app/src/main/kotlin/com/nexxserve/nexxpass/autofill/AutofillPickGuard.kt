package com.nexxserve.nexxpass.autofill

import java.security.SecureRandom

/**
 * Binds each suggestion row to the one record it offers.
 *
 * A suggestion row no longer carries its values: it carries an
 * authentication intent into [AutofillPickActivity], which decrypts the
 * record only once it is picked (and learns *which* one was picked, so the
 * use can be noted and a 2FA code copied). That activity is exported, so the
 * intent's extras are not trusted: they hold nothing but a random token, and
 * the record the row stands for lives here, in this process, keyed by it. A
 * forged launch can neither guess a token nor swap the record of a real one.
 *
 * Not consumed on use: a pick can fail (the vault locked meanwhile and the
 * unlock was cancelled) and the person taps the row again. Rows live as long
 * as the fill UI does, so tokens last [TTL_MS] rather than the two minutes of
 * [AutofillLaunchGuard]. A process death forgets them all: the row then
 * cancels and the next focus builds fresh ones.
 *
 * Free of Android APIs so it unit-tests on the JVM.
 */
object AutofillPickGuard {

    const val EXTRA_TOKEN = "com.nexxserve.nexxpass.EXTRA_PICK_TOKEN"

    const val KIND_LOGIN = "login"
    const val KIND_CARD = "card"
    const val KIND_IDENTITY = "identity"

    internal const val TTL_MS = 30 * 60_000L
    internal const val MAX_OUTSTANDING = 96
    private const val TOKEN_BYTES = 32

    /** What one row offers. No secret: only what the row already shows. */
    data class Pick(
        val kind: String,
        val uuid: String,
        val title: String,
        val username: String = "",
        val cardBrand: String = "",
        /** The verified site the row was offered for, or "" (see [OriginTrust]). */
        val domain: String = "",
        val packageName: String = "",
    ) {
        /** The record map the dataset builders read. */
        fun record(): Map<String, Any?> = mapOf(
            "uuid" to uuid,
            "title" to title,
            "username" to username,
            "cardBrand" to cardBrand,
            "recordType" to kind,
        )
    }

    private class Entry(val pick: Pick, val issuedAt: Long)

    private val random = SecureRandom()
    private val issued = LinkedHashMap<String, Entry>()

    /** For tests: the clock. */
    @Volatile
    internal var clock: () -> Long = System::currentTimeMillis

    @Synchronized
    fun issue(pick: Pick): String {
        val now = clock()
        prune(now)
        while (issued.size >= MAX_OUTSTANDING) {
            val eldest = issued.keys.firstOrNull() ?: break
            issued.remove(eldest)
        }
        val bytes = ByteArray(TOKEN_BYTES).also { random.nextBytes(it) }
        val token = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
        issued[token] = Entry(pick, now)
        return token
    }

    /** The row behind [token], or null for an unknown, expired or missing one. */
    @Synchronized
    fun lookup(token: String?): Pick? {
        if (token.isNullOrEmpty()) return null
        prune(clock())
        // Map lookup on a 256-bit random key: nothing to learn from timing
        // that guessing the key would not need anyway.
        return issued[token]?.pick
    }

    @Synchronized
    fun revokeAll() = issued.clear()

    private fun prune(now: Long) {
        val it = issued.entries.iterator()
        while (it.hasNext()) {
            if (now - it.next().value.issuedAt > TTL_MS) it.remove()
        }
    }
}
