package com.nexxserve.nexxpass.autofill

import java.security.MessageDigest
import java.security.SecureRandom

/**
 * One-time launch token guarding [AutofillAuthActivity].
 *
 * That activity is `exported` so the Android autofill framework can reach it
 * through the PendingIntent created by [NexxPassAutofillService].  An exported
 * activity can be started by any installed app, and this one builds a
 * `FillResponse` from the `AssistStructure` it is handed and returns it as the
 * activity result — so without a guard another app could send a forged Intent
 * and receive **decrypted credentials** through its activity result.
 *
 * The service therefore issues a fresh, unpredictable token for every launch
 * and embeds it in the Intent.  The activity accepts a launch only when it
 * presents a currently-issued token, which is consumed on use.  A third-party
 * app can neither read the PendingIntent-wrapped Intent nor guess a 256-bit
 * token, so a forged launch is rejected before any biometric prompt is shown.
 *
 * This is deliberately independent of `Activity.getCallingPackage()` /
 * `getLaunchedFromPackage()`: the package attributed to a PendingIntent launch
 * varies across Android versions and OEMs, whereas possession of the token is
 * unambiguous.
 *
 * Deliberately free of Android APIs so it can be exercised by a plain JVM
 * unit test.
 */
object AutofillLaunchGuard {

    /** Intent extra carrying the one-time launch token. */
    const val EXTRA_TOKEN = "com.nexxserve.nexxpass.EXTRA_LAUNCH_TOKEN"

    private const val TOKEN_BYTES = 32
    private const val MAX_OUTSTANDING = 16
    private const val TOKEN_TTL_MS = 120_000L // 2-minute expiration window

    private val random = SecureRandom()

    /**
     * Outstanding tokens with timestamp, insertion-ordered so the eldest can be evicted.
     *
     * More than one can be live at a time: a single locked-state fill response
     * carries both a dropdown authentication row and an inline (keyboard)
     * suggestion, each backed by its own PendingIntent.
     */
    private val issued = LinkedHashMap<String, Long>()

    private fun pruneExpired(now: Long = System.currentTimeMillis()) {
        val iterator = issued.entries.iterator()
        while (iterator.hasNext()) {
            val entry = iterator.next()
            if (now - entry.value > TOKEN_TTL_MS) {
                iterator.remove()
            }
        }
    }

    /** Issue a fresh token for an activity launch. */
    @Synchronized
    fun issue(): String {
        val now = System.currentTimeMillis()
        pruneExpired(now)
        val bytes = ByteArray(TOKEN_BYTES)
        random.nextBytes(bytes)
        val token = bytes.toHex()
        if (issued.size >= MAX_OUTSTANDING) {
            val oldest = issued.keys.firstOrNull()
            if (oldest != null) issued.remove(oldest)
        }
        issued[token] = now
        return token
    }

    /**
     * True when [candidate] is currently outstanding and unexpired. Does not consume it, so a
     * cancelled biometric prompt can retry the same keyboard chip.
     */
    @Synchronized
    fun isIssued(candidate: String?): Boolean {
        if (candidate == null) return false
        val now = System.currentTimeMillis()
        pruneExpired(now)
        val candidateBytes = candidate.toByteArray(Charsets.UTF_8)
        for (token in issued.keys) {
            if (MessageDigest.isEqual(token.toByteArray(Charsets.UTF_8), candidateBytes)) {
                return true
            }
        }
        return false
    }

    /**
     * Validate and consume a token. Returns true only once per issued token.
     */
    @Synchronized
    fun consume(candidate: String?): Boolean {
        if (candidate == null) return false
        val now = System.currentTimeMillis()
        pruneExpired(now)
        val candidateBytes = candidate.toByteArray(Charsets.UTF_8)
        val match = issued.keys.firstOrNull { token ->
            MessageDigest.isEqual(token.toByteArray(Charsets.UTF_8), candidateBytes)
        } ?: return false
        issued.remove(match)
        return true
    }

    /** Discard all outstanding tokens. */
    @Synchronized
    fun revokeAll() {
        issued.clear()
    }

    private fun ByteArray.toHex(): String {
        val digits = "0123456789abcdef"
        val out = StringBuilder(size * 2)
        for (b in this) {
            val v = b.toInt() and 0xFF
            out.append(digits[v ushr 4])
            out.append(digits[v and 0x0F])
        }
        return out.toString()
    }
}
