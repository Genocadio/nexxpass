package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** [OriginTrust]'s pure rules: who may say which site a request is for. */
class OriginTrustTest {
    private val chrome = "F0:FD:6C:5B:41:0F:25:CB:25:C3:B5:33:46:C8:97:2F:AE:30:F8:EE:74:11:DF:91:04:80:AD:6B:2D:60:DB:83"
    private val other = "AA:" + "00:".repeat(30) + "BB"

    private fun list(vararg entries: Pair<String, String>, build: String = "release") = """
        {"apps":[${entries.joinToString(",") { (p, f) ->
            """{"type":"android","info":{"package_name":"$p","signatures":[{"build":"$build","cert_fingerprint_sha256":"$f"}]}}"""
        }}]}
    """

    @Test
    fun `a listed browser with its own key is trusted`() {
        val l = OriginTrust.parseBrowserList(list("com.android.chrome" to chrome))
        assertTrue(OriginTrust.browserTrusted(l, "com.android.chrome", setOf(chrome)))
        assertTrue(OriginTrust.browserTrusted(l, "com.android.chrome", setOf(chrome.lowercase())))
    }

    @Test
    fun `a browser's package name with another key is not`() {
        // A sideloaded app calling itself com.android.chrome, signed by anyone else.
        val l = OriginTrust.parseBrowserList(list("com.android.chrome" to chrome))
        assertFalse(OriginTrust.browserTrusted(l, "com.android.chrome", setOf(other)))
        assertFalse(OriginTrust.browserTrusted(l, "com.android.chrome", emptySet()))
    }

    @Test
    fun `an unlisted app is not, whatever its key`() {
        val l = OriginTrust.parseBrowserList(list("com.android.chrome" to chrome))
        assertFalse(OriginTrust.browserTrusted(l, "com.evil.bank", setOf(chrome)))
    }

    @Test
    fun `userdebug keys and malformed entries are ignored`() {
        assertTrue(OriginTrust.parseBrowserList(list("x.y" to chrome, build = "userdebug")).isEmpty())
        assertTrue(OriginTrust.parseBrowserList(list("x.y" to "not-a-fingerprint")).isEmpty())
        assertTrue(OriginTrust.parseBrowserList("""{"apps":[{"type":"web"}]}""").isEmpty())
    }

    @Test
    fun `the bundled lists parse and name the common browsers`() {
        val assets = listOf("src/main/assets/fido2_privileged_google.json", "src/main/assets/autofill_trusted_browsers.json")
            .map { File(it) }
        assertTrue(assets.all { it.exists() })
        val merged = assets.flatMap { OriginTrust.parseBrowserList(it.readText()).entries }
            .groupBy({ it.key }, { it.value }).mapValues { (_, v) -> v.flatten().toSet() }
        for (pkg in listOf(
            "com.android.chrome", "org.mozilla.firefox", "com.brave.browser", "com.microsoft.emmx",
            "com.sec.android.app.sbrowser", "com.duckduckgo.mobile.android", "com.vivaldi.browser",
        )) {
            assertTrue(pkg, merged[pkg].orEmpty().isNotEmpty())
        }
        assertTrue(merged.values.flatten().all { it.length == 95 })
    }

    @Test
    fun `fingerprints are colon-separated uppercase SHA-256`() {
        val fp = OriginTrust.fingerprint("abc".toByteArray())
        assertEquals(95, fp.length)
        assertEquals("BA:78:16:BF", fp.take(11))
    }
}
