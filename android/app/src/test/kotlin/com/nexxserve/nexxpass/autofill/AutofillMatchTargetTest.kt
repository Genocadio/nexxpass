package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Tests for the identity rule handed to the record matcher.
 *
 * A request that names a web domain matches by **domain alone** — the app
 * that delivered the page (browser, WebView host, in-app tab) is not
 * identity, because browsers change while sites stay. A request without a
 * domain is a native app screen and matches by **package only**. A browser
 * package is never identity, even without a domain, so legacy
 * `"Captured from <browser>"` notes cannot fire either.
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
    fun `a browser package is dropped even when there is no domain`() {
        // A browser's own native screen names the browser, never a service —
        // legacy "Captured from <browser>" notes must not fire from it.
        assertEquals(
            "",
            AutofillMatchTarget.packageFor("", "com.brave.browser", true)
        )
    }

    @Test
    fun `a non-browser package is dropped when a domain is known`() {
        // Web identity is the domain alone: a credential captured through any
        // app must fill the same site in every browser and WebView later, so
        // the capturing package is never stamped or checked alongside a domain.
        assertEquals(
            "",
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
