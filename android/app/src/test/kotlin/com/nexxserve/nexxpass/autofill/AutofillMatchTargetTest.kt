package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Tests for the rule that stops a browser's package from acting as an identity
 * signal.
 *
 * Records captured through autofill store `"Captured from <package>"` in their
 * notes, and the matcher treats that as identity. For an app that is correct; for
 * a browser it is not, because the package names the browser rather than the
 * site. Passing the browser package on a web page made one saved login match
 * every domain the browser visited.
 */
class AutofillMatchTargetTest {

    @Test
    fun `a browser package is dropped when a domain is known`() {
        // e.g. github.com in Brave: the package says nothing about the site.
        assertEquals(
            "",
            AutofillMatchTarget.packageFor("github.com", "com.mycompany.app.soulbrowser", true)
        )
    }

    @Test
    fun `a browser package is kept when there is no domain`() {
        // A browser's own native screen (settings, downloads) is an app screen,
        // so the package is still the identity.
        assertEquals(
            "com.brave.browser",
            AutofillMatchTarget.packageFor("", "com.brave.browser", true)
        )
    }

    @Test
    fun `a non-browser package is kept even when a domain is known`() {
        // A WebView inside an ordinary app: a record captured natively from that
        // app must still be offered, so the package stays.
        assertEquals(
            "com.example.bank",
            AutofillMatchTarget.packageFor("bank.example.com", "com.example.bank", false)
        )
    }

    @Test
    fun `a non-browser package is kept when there is no domain`() {
        assertEquals("com.spotify.music", AutofillMatchTarget.packageFor("", "com.spotify.music", false))
    }

    @Test
    fun `an unknown package is passed through untouched`() {
        assertEquals("", AutofillMatchTarget.packageFor("github.com", "", true))
        assertEquals("", AutofillMatchTarget.packageFor("github.com", "", false))
    }
}
