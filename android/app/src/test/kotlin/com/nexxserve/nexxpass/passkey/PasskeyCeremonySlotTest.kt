package com.nexxserve.nexxpass.passkey

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** [PasskeyCeremonySlot]: one unlock covers its own sign-in, and nothing else. */
class PasskeyCeremonySlotTest {
    private var now = 5_000_000L
    private lateinit var slot: PasskeyCeremonySlot

    @Before
    fun setUp() {
        slot = PasskeyCeremonySlot(clock = { now })
    }

    private fun json(challenge: String) =
        """{"challenge":"$challenge","rpId":"example.com","userVerification":"required"}"""

    private fun ceremony(
        pkg: String = "com.android.chrome",
        rpId: String = "example.com",
        origin: String = "https://example.com",
        challenge: String = "Y2hhbGxlbmdlLTE",
        hash: ByteArray? = byteArrayOf(1, 2, 3),
    ) = PasskeyCeremonySlot.ceremonyOf(pkg, rpId, origin, json(challenge), hash)!!

    @Test
    fun theSameRequestIsCoveredOnce() {
        slot.record(ceremony())
        assertTrue(slot.consume(ceremony()))
        assertFalse("one use only", slot.consume(ceremony()))
    }

    @Test
    fun originsAreComparedNormalised() {
        slot.record(ceremony(origin = "https://example.com"))
        assertTrue(slot.consume(ceremony(origin = "https://Example.com:443/")))
    }

    @Test
    fun expiresAfterTheTimeLimit() {
        slot.record(ceremony())
        now += PasskeyCeremonySlot.TTL_MS + 1
        assertFalse(slot.consume(ceremony()))
    }

    @Test
    fun stillValidAtTheTimeLimit() {
        slot.record(ceremony())
        now += PasskeyCeremonySlot.TTL_MS
        assertTrue(slot.consume(ceremony()))
    }

    @Test
    fun aNewRequestFromTheSameSiteIsNotCovered() {
        slot.record(ceremony(challenge = "first"))
        assertFalse(slot.consume(ceremony(challenge = "second")))
    }

    @Test
    fun aMismatchStillUsesUpTheSlot() {
        slot.record(ceremony())
        assertFalse(slot.consume(ceremony(challenge = "other")))
        assertFalse(slot.consume(ceremony()))
    }

    @Test
    fun anotherSiteOriginOrAppIsNotCovered() {
        slot.record(ceremony())
        assertFalse(slot.consume(ceremony(rpId = "evil.example")))
        slot.record(ceremony())
        assertFalse(slot.consume(ceremony(origin = "https://login.example.com")))
        slot.record(ceremony())
        assertFalse(slot.consume(ceremony(pkg = "org.mozilla.firefox")))
    }

    @Test
    fun differentClientDataHashesAreNotCovered() {
        slot.record(ceremony(hash = byteArrayOf(1, 2, 3)))
        assertFalse(slot.consume(ceremony(hash = byteArrayOf(9, 9, 9))))
    }

    @Test
    fun aHashOnOneSideOnlyFallsBackToTheChallenge() {
        slot.record(ceremony(hash = null))
        assertTrue(slot.consume(ceremony(hash = byteArrayOf(1, 2, 3))))
    }

    @Test
    fun clearDropsIt() {
        slot.record(ceremony())
        slot.clear()
        assertFalse(slot.consume(ceremony()))
    }

    @Test
    fun aNewRelayReplacesTheOldOne() {
        slot.record(ceremony(challenge = "first"))
        slot.record(ceremony(challenge = "second"))
        assertFalse(slot.consume(ceremony(challenge = "first")))
        slot.record(ceremony(challenge = "first"))
        slot.record(ceremony(challenge = "second"))
        assertTrue(slot.consume(ceremony(challenge = "second")))
    }

    @Test
    fun nothingRecordedMeansNothingCovered() {
        assertFalse(slot.consume(ceremony()))
    }

    @Test
    fun aRequestWithoutAChallengeHasNoIdentity() {
        assertNull(PasskeyCeremonySlot.ceremonyOf("p", "example.com", "https://example.com", "{}", null))
        assertNull(PasskeyCeremonySlot.ceremonyOf("p", "example.com", "https://example.com", "not json", null))
        assertNull(PasskeyCeremonySlot.ceremonyOf("", "example.com", "https://example.com", json("c"), null))
        assertNotNull(PasskeyCeremonySlot.ceremonyOf("p", "example.com", "https://example.com", json("c"), null))
    }

    @Test
    fun matchingRequestWithinTtlIsRejectedWhenLockEpochAdvances() {
        slot.record(ceremony(), lockEpoch = 5L)
        now += 1_000L // well within 60s TTL
        assertFalse(
            "vault lock between relay and assertion must invalidate slot",
            slot.consume(ceremony(), currentLockEpoch = 6L),
        )
        // Slot is also cleared after the rejected attempt.
        assertFalse(slot.consume(ceremony(), currentLockEpoch = 5L))
    }

    @Test
    fun matchingRequestWithSameLockEpochSucceedsOnce() {
        slot.record(ceremony(), lockEpoch = 5L)
        now += 1_000L
        assertTrue(slot.consume(ceremony(), currentLockEpoch = 5L))
        assertFalse(slot.consume(ceremony(), currentLockEpoch = 5L))
    }
}
