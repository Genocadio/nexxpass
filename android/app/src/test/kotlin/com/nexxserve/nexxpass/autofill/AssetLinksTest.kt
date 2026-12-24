package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress

/** [AssetLinks]' pure rules: what counts as a grant, and which hosts may be asked. */
class AssetLinksTest {
    private val cert = "14:6D:E9:83:C5:73:06:50:D8:EE:B9:95:2F:34:FC:64:16:A0:83:42:E6:1D:BE:A8:8A:04:96:B2:3F:CF:44:E5"

    private fun statement(
        relation: String = "delegate_permission/common.get_login_creds",
        pkg: String = "com.example.app",
        fp: String = cert,
        namespace: String = "android_app",
    ) = """{"relation":["$relation"],"target":{"namespace":"$namespace","package_name":"$pkg","sha256_cert_fingerprints":["$fp"]}}"""

    @Test
    fun `a login grant to this package and key counts`() {
        assertTrue(AssetLinks.grants("[${statement()}]", "com.example.app", setOf(cert)))
        assertTrue(
            AssetLinks.grants(
                "[${statement(relation = "delegate_permission/common.handle_all_urls")}]",
                "com.example.app", setOf(cert.lowercase()),
            )
        )
    }

    @Test
    fun `anything else grants nothing`() {
        val app = "com.example.app"
        assertFalse(AssetLinks.grants("[${statement(pkg = "com.other")}]", app, setOf(cert)))
        assertFalse(AssetLinks.grants("[${statement(fp = "AA:BB")}]", app, setOf(cert)))
        assertFalse(AssetLinks.grants("[${statement(relation = "other/thing")}]", app, setOf(cert)))
        assertFalse(AssetLinks.grants("[${statement(namespace = "web")}]", app, setOf(cert)))
        assertFalse(AssetLinks.grants("""[{"include":"https://evil.example/x.json"}]""", app, setOf(cert)))
        assertFalse(AssetLinks.grants("not json", app, setOf(cert)))
        assertFalse(AssetLinks.grants("[${statement()}]", app, emptySet()))
    }

    @Test
    fun `only public DNS names are fetched`() {
        assertTrue(AssetLinks.isFetchableHost("accounts.example.com"))
        assertTrue(AssetLinks.isFetchableHost("Example.COM."))
        for (h in listOf(
            "", "localhost", "printer.local", "router.lan", "nas.home", "svc.internal",
            "10.0.0.1", "192.168.1.1", "1.2.3.4", "[::1]", "::1", "intranet",
            "a..b.com", "-bad.example.com", "x_y.example.com", "evil.com/path", "evil.com:8443",
        )) {
            assertFalse(h, AssetLinks.isFetchableHost(h))
        }
    }

    @Test
    fun `private and special addresses are refused`() {
        fun ip(s: String) = InetAddress.getByName(s)
        assertTrue(AssetLinks.isPublicAddress(ip("93.184.216.34")))
        assertTrue(AssetLinks.isPublicAddress(ip("2606:2800:220:1:248:1893:25c8:1946")))
        for (s in listOf(
            "127.0.0.1", "10.1.2.3", "172.16.0.1", "192.168.0.1", "169.254.1.1", "0.0.0.0",
            "100.64.0.1", "224.0.0.1", "::1", "fe80::1", "fd00::1", "::ffff:10.0.0.1",
        )) {
            assertFalse(s, AssetLinks.isPublicAddress(ip(s)))
        }
    }
}
