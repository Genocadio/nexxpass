package com.nexxserve.nexxpass.autofill

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Unit tests for [AutofillLaunchGuard] — the control that stops a third-party
 * app from launching `AutofillAuthActivity` with a forged Intent and receiving
 * decrypted credentials through the activity result.
 */
class AutofillLaunchGuardTest {

    @Before
    fun setUp() {
        AutofillLaunchGuard.revokeAll()
    }

    @After
    fun tearDown() {
        AutofillLaunchGuard.revokeAll()
    }

    @Test
    fun `an issued token is accepted`() {
        val token = AutofillLaunchGuard.issue()
        assertTrue(AutofillLaunchGuard.consume(token))
    }

    @Test
    fun `a token cannot be replayed`() {
        val token = AutofillLaunchGuard.issue()
        assertTrue(AutofillLaunchGuard.consume(token))
        // The same Intent must not authenticate a second time.
        assertFalse(AutofillLaunchGuard.consume(token))
    }

    @Test
    fun `a missing token is rejected`() {
        AutofillLaunchGuard.issue()
        assertFalse(AutofillLaunchGuard.consume(null))
    }

    @Test
    fun `a forged token is rejected`() {
        AutofillLaunchGuard.issue()
        assertFalse(AutofillLaunchGuard.consume("deadbeef"))
        assertFalse(AutofillLaunchGuard.consume(""))
        assertFalse(AutofillLaunchGuard.consume("0".repeat(64)))
    }

    @Test
    fun `a forged attempt does not invalidate a legitimate token`() {
        val token = AutofillLaunchGuard.issue()

        // An attacker probes with a guessed value...
        assertFalse(AutofillLaunchGuard.consume("nope"))

        // ...the real launch still succeeds.
        assertTrue(AutofillLaunchGuard.consume(token))
    }

    @Test
    fun `multiple outstanding tokens are each accepted once`() {
        // A locked-state fill response carries both a dropdown authentication
        // row and an inline suggestion, each with its own PendingIntent.
        val dropdown = AutofillLaunchGuard.issue()
        val inline = AutofillLaunchGuard.issue()

        assertTrue(AutofillLaunchGuard.consume(inline))
        assertTrue(AutofillLaunchGuard.consume(dropdown))
        assertFalse(AutofillLaunchGuard.consume(inline))
    }

    @Test
    fun `issued tokens are unpredictable and unique`() {
        val tokens = (1..64).map { AutofillLaunchGuard.issue() }
        assertEquals("tokens must be unique", 64, tokens.toSet().size)
        // 32 random bytes rendered as hex.
        assertTrue(tokens.all { it.length == 64 })
        assertNotEquals(tokens[0], tokens[1])
    }

    @Test
    fun `revoking clears outstanding tokens`() {
        val token = AutofillLaunchGuard.issue()
        AutofillLaunchGuard.revokeAll()
        assertFalse(AutofillLaunchGuard.consume(token))
    }
}
