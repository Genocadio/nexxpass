package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The bridge's answer about a site, and the http rule the update prompt uses. */
class AutofillSitePolicyTest {

    @Test
    fun `a blocked site is read from the bridge answer`() {
        val policy = AutofillSitePolicy.from(
            mapOf("records" to emptyList<Any>(), "blocked" to true, "insecure" to false, "saveAllowed" to false)
        )
        assertEquals(AutofillSitePolicy(blocked = true, insecure = false, saveAllowed = false), policy)
    }

    @Test
    fun `an answer without a policy blocks nothing`() {
        assertEquals(
            AutofillSitePolicy(blocked = false, insecure = false, saveAllowed = true),
            AutofillSitePolicy.from(mapOf("records" to emptyList<Any>())),
        )
        assertEquals(
            AutofillSitePolicy(blocked = false, insecure = false, saveAllowed = true),
            AutofillSitePolicy.from(null),
        )
    }

    @Test
    fun `plain http off this device is insecure`() {
        assertTrue(AutofillSitePolicy.isInsecureUrl("http://router.example/login"))
        assertTrue(AutofillSitePolicy.isInsecureUrl(" HTTP://Bank.Example "))
        assertTrue(AutofillSitePolicy.isInsecureUrl("http://user@192.168.1.1:8080/"))
    }

    @Test
    fun `https, loopback and app captures are not`() {
        assertFalse(AutofillSitePolicy.isInsecureUrl("https://bank.example"))
        assertFalse(AutofillSitePolicy.isInsecureUrl("http://localhost:3000/"))
        assertFalse(AutofillSitePolicy.isInsecureUrl("http://127.0.0.1"))
        assertFalse(AutofillSitePolicy.isInsecureUrl("http://[::1]:8080/"))
        assertFalse(AutofillSitePolicy.isInsecureUrl("http://app.localhost"))
        assertFalse(AutofillSitePolicy.isInsecureUrl("androidapp://com.example"))
        assertFalse(AutofillSitePolicy.isInsecureUrl(""))
        assertFalse(AutofillSitePolicy.isInsecureUrl(null))
    }

    @Test
    fun `the local copy blocks a site, its subdomains and an app by the app's rule`() {
        val blocked = setOf("bank.example", "com.bank.app")
        assertTrue(AutofillSitePolicy.isBlocked("bank.example", blocked))
        assertTrue(AutofillSitePolicy.isBlocked("WWW.Bank.example", blocked))
        assertTrue(AutofillSitePolicy.isBlocked("login.bank.example", blocked))
        assertTrue(AutofillSitePolicy.isBlocked("com.bank.app", blocked))
        assertFalse(AutofillSitePolicy.isBlocked("otherbank.example", blocked))
        assertFalse(AutofillSitePolicy.isBlocked("bank.example.evil", blocked))
        assertFalse(AutofillSitePolicy.isBlocked("", blocked))
        assertFalse(AutofillSitePolicy.isBlocked("bank.example", emptySet()))
    }
}
