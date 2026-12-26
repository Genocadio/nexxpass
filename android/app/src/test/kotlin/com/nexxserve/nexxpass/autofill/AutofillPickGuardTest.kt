package com.nexxserve.nexxpass.autofill

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

/** [AutofillPickGuard]: a row's token names its record, and nothing else does. */
class AutofillPickGuardTest {
    private var now = 1_000_000L

    @Before
    fun setUp() {
        AutofillPickGuard.revokeAll()
        AutofillPickGuard.clock = { now }
    }

    @After
    fun tearDown() {
        AutofillPickGuard.revokeAll()
        AutofillPickGuard.clock = System::currentTimeMillis
    }

    private fun pick(uuid: String) = AutofillPickGuard.Pick(
        kind = AutofillPickGuard.KIND_LOGIN, uuid = uuid, title = "Mail", username = "me",
        domain = "mail.example.com",
    )

    @Test
    fun `a token returns the record it was issued for`() {
        val a = AutofillPickGuard.issue(pick("a"))
        val b = AutofillPickGuard.issue(pick("b"))
        assertNotEquals(a, b)
        assertEquals("a", AutofillPickGuard.lookup(a)?.uuid)
        assertEquals("b", AutofillPickGuard.lookup(b)?.uuid)
        assertEquals(64, a.length)
    }

    @Test
    fun `a token survives a failed pick and a retry`() {
        val t = AutofillPickGuard.issue(pick("a"))
        assertEquals("a", AutofillPickGuard.lookup(t)?.uuid)
        assertEquals("a", AutofillPickGuard.lookup(t)?.uuid)
    }

    @Test
    fun `unknown, missing and forged tokens name nothing`() {
        AutofillPickGuard.issue(pick("a"))
        assertNull(AutofillPickGuard.lookup(null))
        assertNull(AutofillPickGuard.lookup(""))
        assertNull(AutofillPickGuard.lookup("0".repeat(64)))
    }

    @Test
    fun `tokens expire with the fill UI`() {
        val t = AutofillPickGuard.issue(pick("a"))
        now += AutofillPickGuard.TTL_MS - 1
        assertEquals("a", AutofillPickGuard.lookup(t)?.uuid)
        now += 2
        assertNull(AutofillPickGuard.lookup(t))
    }

    @Test
    fun `the oldest rows give way past the cap`() {
        val first = AutofillPickGuard.issue(pick("first"))
        repeat(AutofillPickGuard.MAX_OUTSTANDING) { AutofillPickGuard.issue(pick("r$it")) }
        assertNull(AutofillPickGuard.lookup(first))
    }

    @Test
    fun `the record map carries display fields only`() {
        val r = pick("a").record()
        assertEquals(setOf("uuid", "title", "username", "cardBrand", "recordType"), r.keys)
    }
}
