package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Cross-step memory and recency ordering.
 *
 * The scenario the whole file is built around: two logins for one domain,
 * the user picks one on step one, and step two must rank that same record
 * first — either because the page still shows the account it collected, or
 * because the pick was remembered per domain.
 */
class AutofillRankingTest {

    private fun record(uuid: String, username: String = "$uuid@example.com") =
        mapOf<String, Any?>("uuid" to uuid, "username" to username, "title" to uuid)

    // -- Signal 1: the screen says so ---------------------------------------

    @Test
    fun `evidence promotes the matching record and reports its uuid`() {
        val a = record("a")
        val b = record("b")
        val c = record("c")

        val result = AutofillRanking.rank(
            records = listOf(a, b, c),
            siteEvidence = listOf("Sign in", "b@example.com"),
            recentUuid = null,
        )

        assertEquals("b", result.records.first()["uuid"])
        assertEquals("b", result.matchedUuid)
        // The rest keep matcher order behind it.
        assertEquals(listOf("b", "a", "c"), result.records.map { it["uuid"] })
    }

    @Test
    fun `evidence matching ignores case and surrounding space`() {
        val a = record("a", username = "Reallionel@GitHub.com")

        val result = AutofillRanking.rank(
            records = listOf(record("x"), a),
            siteEvidence = listOf("  reallionel@github.com \n"),
            recentUuid = null,
        )

        assertEquals("a", result.records.first()["uuid"])
        assertEquals("a", result.matchedUuid)
    }

    @Test
    fun `evidence wins over recency`() {
        // The screen names the account in use — that beats last month's pick.
        val result = AutofillRanking.rank(
            records = listOf(record("old"), record("shown")),
            siteEvidence = listOf("shown@example.com"),
            recentUuid = "old",
        )
        assertEquals("shown", result.records.first()["uuid"])
        assertEquals("shown", result.matchedUuid)
    }

    @Test
    fun `blank or unrelated evidence promotes nothing`() {
        val a = record("a")
        val b = record("b")

        val result = AutofillRanking.rank(
            records = listOf(a, b),
            siteEvidence = listOf("", "   ", "Email or phone", "Forgot email?"),
            recentUuid = null,
        )

        assertEquals(listOf("a", "b"), result.records.map { it["uuid"] })
        assertNull(result.matchedUuid)
    }

    @Test
    fun `records without a username are never matched by evidence`() {
        val nameless = mapOf<String, Any?>("uuid" to "n", "username" to "", "title" to "n")

        val result = AutofillRanking.rank(
            records = listOf(nameless, record("u")),
            siteEvidence = listOf(""),  // would match an empty username if blank strings counted
            recentUuid = null,
        )

        assertEquals(listOf("n", "u"), result.records.map { it["uuid"] })
        assertNull(result.matchedUuid)
    }

    // -- Signal 2: the last pick --------------------------------------------

    @Test
    fun `recency promotes the last used record for the domain`() {
        val result = AutofillRanking.rank(
            records = listOf(record("a"), record("b"), record("c")),
            siteEvidence = emptyList(),
            recentUuid = "c",
        )
        assertEquals(listOf("c", "a", "b"), result.records.map { it["uuid"] })
        // Recency is known history, not fresh proof: nothing is re-noted.
        assertNull(result.matchedUuid)
    }

    @Test
    fun `recency for a record outside the match list is ignored`() {
        val result = AutofillRanking.rank(
            records = listOf(record("a"), record("b")),
            siteEvidence = emptyList(),
            recentUuid = "from-another-domain",
        )
        assertEquals(listOf("a", "b"), result.records.map { it["uuid"] })
        assertNull(result.matchedUuid)
    }

    // -- Degenerate inputs ---------------------------------------------------

    @Test
    fun `an empty list stays empty`() {
        val result = AutofillRanking.rank(
            records = emptyList(),
            siteEvidence = listOf("someone@example.com"),
            recentUuid = "a",
        )
        assertTrue(result.records.isEmpty())
        assertNull(result.matchedUuid)
    }

    @Test
    fun `promotion never drops or duplicates a record`() {
        val records = listOf(record("a"), record("b"), record("c"), record("d"))
        val result = AutofillRanking.rank(
            records = records,
            siteEvidence = listOf("c@example.com"),
            recentUuid = null,
        )
        assertEquals(4, result.records.size)
        assertEquals(
            records.map { it["uuid"] }.toSet(),
            result.records.map { it["uuid"] }.toSet(),
        )
        // Identity is preserved: the very same instances flow through.
        records.forEach { original ->
            assertSame(original, result.records.first { it["uuid"] == original["uuid"] })
        }
    }
}
