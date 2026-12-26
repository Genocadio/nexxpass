package com.nexxserve.nexxpass.passkey

import org.json.JSONObject

/**
 * Lets one passkey sign-in reuse the unlock that started it, so a locked
 * vault asks once instead of twice.
 *
 * With the vault locked, a sign-in has two steps: the unlock relay unlocks
 * the vault (one prompt) and returns the passkey list, then the chosen
 * passkey's assertion would ask again to prove user verification. Both steps
 * come from the same Credential Manager request, so the relay records it
 * here and the assertion may skip its prompt **only** for that same request:
 *
 * - same calling app, relying party and normalised origin;
 * - same WebAuthn challenge (and the same client-data hash when both steps
 *   carry one), so a new request from the same site, such as a "confirm it's
 *   you" step, is never covered;
 * - within [TTL_MS] on the monotonic clock;
 * - once: any attempt clears the slot, matching or not.
 *
 * It is recorded only after a real unlock found passkeys, and lives in memory
 * only: a killed process, a lock or a mismatch means the usual prompt.
 */
class PasskeyCeremonySlot(
    private val clock: () -> Long,
    private val ttlMs: Long = TTL_MS,
) {
    /** What identifies one request. */
    class Ceremony(
        val callingPackage: String,
        val rpId: String,
        val origin: String,
        val challenge: String,
        val clientDataHash: ByteArray?,
    ) {
        fun matches(other: Ceremony): Boolean =
            callingPackage == other.callingPackage &&
                rpId == other.rpId &&
                origin == other.origin &&
                challenge == other.challenge &&
                (clientDataHash == null || other.clientDataHash == null ||
                    clientDataHash.contentEquals(other.clientDataHash))
    }

    private class Entry(
        val ceremony: Ceremony,
        val lockEpoch: Long,
        val expiresAt: Long,
    )

    private var slot: Entry? = null

    /** Records [ceremony] bound to Rust's monotonic [lockEpoch], replacing any earlier one. */
    @Synchronized
    fun record(ceremony: Ceremony, lockEpoch: Long = 0L) {
        slot = Entry(ceremony, lockEpoch, clock() + ttlMs)
    }

    /** True only when [ceremony] is the recorded one, [currentLockEpoch] still
     *  matches (no vault lock happened in between), and the TTL has not
     *  elapsed. Always clears the slot. */
    @Synchronized
    fun consume(ceremony: Ceremony, currentLockEpoch: Long = 0L): Boolean {
        val entry = slot ?: return false
        slot = null
        val now = clock()
        return currentLockEpoch == entry.lockEpoch &&
            now <= entry.expiresAt &&
            entry.ceremony.matches(ceremony)
    }

    @Synchronized
    fun clear() {
        slot = null
    }

    companion object {
        /** Long enough to pick a passkey from the system sheet. */
        const val TTL_MS = 60_000L

        /**
         * The request's identity, or null when it has no challenge (then
         * nothing is recorded or skipped).
         */
        fun ceremonyOf(
            callingPackage: String,
            rpId: String,
            origin: String,
            requestJson: String,
            clientDataHash: ByteArray?,
        ): Ceremony? {
            val challenge = try {
                JSONObject(requestJson).optString("challenge", "")
            } catch (_: Exception) {
                ""
            }
            if (challenge.isEmpty() || callingPackage.isEmpty() || rpId.isEmpty() || origin.isEmpty()) {
                return null
            }
            return Ceremony(
                callingPackage = callingPackage,
                rpId = rpId,
                origin = PasskeyOrigin.normalizeOrigin(origin),
                challenge = challenge,
                clientDataHash = clientDataHash?.takeIf { it.isNotEmpty() },
            )
        }
    }
}
