package com.nexxserve.nexxpass.passkey

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** NexxPass steps aside when a site does not accept the ES256 keys it creates. */
class PasskeyAlgorithmsTest {

    private fun options(params: String?) =
        """{"rp":{"id":"example.com"},"challenge":"Y2g"${if (params == null) "" else ""","pubKeyCredParams":$params"""}}"""

    @Test
    fun `the WebAuthn default and lists with ES256 are accepted`() {
        assertTrue(PasskeyAlgorithms.acceptsEs256(options(null)))
        assertTrue(PasskeyAlgorithms.acceptsEs256(options("[]")))
        assertTrue(
            PasskeyAlgorithms.acceptsEs256(
                options("""[{"type":"public-key","alg":-257},{"type":"public-key","alg":-7}]""")
            )
        )
        assertTrue(
            PasskeyAlgorithms.acceptsEs256(
                """{"publicKey":${options("""[{"type":"public-key","alg":-7}]""")}}"""
            )
        )
    }

    @Test
    fun `a site without ES256 is declined`() {
        assertFalse(PasskeyAlgorithms.acceptsEs256(options("""[{"type":"public-key","alg":-257}]""")))
        assertFalse(PasskeyAlgorithms.acceptsEs256(options("""[{"type":"public-key","alg":-8}]""")))
        assertFalse(PasskeyAlgorithms.acceptsEs256(options("""[{"type":"public-key"}]""")))
    }
}
