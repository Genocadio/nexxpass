package com.nexxserve.nexxpass.security

import java.nio.ByteBuffer
import kotlin.io.encoding.Base64
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * AES-256-GCM sealing for one preference value, free of Android types so it
 * is unit-tested on the JVM with a software key ([KeystorePrefs] gives it the
 * Keystore one).
 *
 * A sealed value is `base64(version ‖ iv(12) ‖ ciphertext+tag)`. The
 * preferences file name and the key name are bound in as associated data, so
 * a value copied to another key or file fails to open instead of being read
 * as that key's value.
 */
class SealedValues(private val key: () -> SecretKey) {

    fun seal(file: String, name: String, plaintext: ByteArray): String {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        // The provider picks the IV: Android Keystore refuses caller IVs for
        // encryption (randomized encryption is required), and GCM must never
        // reuse one under a key.
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(aad(file, name))
        val iv = cipher.iv
        require(iv.size == IV_BYTES) { "unexpected GCM IV size ${iv.size}" }
        val sealed = cipher.doFinal(plaintext)
        val out = ByteBuffer.allocate(1 + IV_BYTES + sealed.size)
            .put(VERSION).put(iv).put(sealed).array()
        return Base64.encode(out)
    }

    /** The plaintext, or null when [sealed] is malformed, tampered, or for another slot. */
    fun open(file: String, name: String, sealed: String): ByteArray? {
        val bytes = try {
            Base64.decode(sealed)
        } catch (_: IllegalArgumentException) {
            return null
        }
        if (bytes.size < 1 + IV_BYTES + TAG_BYTES || bytes[0] != VERSION) return null
        return try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(
                Cipher.DECRYPT_MODE,
                key(),
                GCMParameterSpec(TAG_BYTES * 8, bytes, 1, IV_BYTES),
            )
            cipher.updateAAD(aad(file, name))
            cipher.doFinal(bytes, 1 + IV_BYTES, bytes.size - 1 - IV_BYTES)
        } catch (_: java.security.GeneralSecurityException) {
            null
        }
    }

    private fun aad(file: String, name: String): ByteArray =
        "nexxpass.prefs.v1\u0000$file\u0000$name".toByteArray(Charsets.UTF_8)

    companion object {
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
        const val TAG_BYTES = 16
        private const val VERSION: Byte = 1
    }
}
