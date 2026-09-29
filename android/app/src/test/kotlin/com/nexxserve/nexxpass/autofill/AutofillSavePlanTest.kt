package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Tests for the gate that decides whether NexxPass attaches `SaveInfo` to a fill
 * response.
 *
 * The framework shows its "save this password?" prompt purely because a response
 * carried `SaveInfo`; it never asks the service whether saving makes sense. The
 * service used to attach `SaveInfo` whenever *any* field was recognised, falling
 * back to the first username id when there was no password — so any screen with a
 * username-ish field produced a save prompt.
 */
class AutofillSavePlanTest {

    @Test
    fun `a username-only screen never produces a save plan`() {
        for (usernames in listOf(
            listOf("email"),
            listOf("user", "email"),
            listOf("searchByEmail"),
            emptyList<String>()
        )) {
            assertNull(
                "a screen with usernames $usernames must not be offered for saving",
                AutofillSavePlan.of(emptyList<String>(), usernames)
            )
        }
    }

    @Test
    fun `a screen with no fields at all produces no plan`() {
        assertNull(AutofillSavePlan.of(emptyList<String>(), emptyList<String>()))
    }

    @Test
    fun `the password is required and the username is optional`() {
        val plan = AutofillSavePlan.of(listOf("pw"), listOf("email"))
        assertEquals(listOf("pw"), plan!!.required)
        assertEquals(listOf("email"), plan.optional)
    }

    @Test
    fun `extra passwords are optional and the required one is not repeated`() {
        val plan = AutofillSavePlan.of(listOf("pw1", "pw2"), listOf("pw1", "email"))
        assertEquals(listOf("pw1"), plan!!.required)
        assertEquals(listOf("pw2", "email"), plan.optional)
    }

    @Test
    fun `a password-only screen produces an empty optional list`() {
        val plan = AutofillSavePlan.of(listOf("pw"), emptyList<String>())
        assertEquals(listOf("pw"), plan!!.required)
        assertTrue("optional must be empty", plan.optional.isEmpty())
    }

    @Test
    fun `duplicate ids are collapsed`() {
        val plan = AutofillSavePlan.of(listOf("pw", "pw"), listOf("email", "email"))
        assertEquals(listOf("pw"), plan!!.required)
        assertEquals(listOf("email"), plan.optional)
    }
}
