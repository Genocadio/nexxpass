package com.nexxserve.nexxpass.security

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test
import javax.crypto.KeyGenerator
import kotlin.io.encoding.Base64

class SealedValuesTest {
    private val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
    private val sealer = SealedValues { key }
    private val secret = "hunter2 – ünïcode".toByteArray()

    @Test
    fun roundTrips() {
        val sealed = sealer.seal("f", "k", secret)
        assertArrayEquals(secret, sealer.open("f", "k", sealed))
    }

    @Test
    fun freshIvEachTime() {
        assertNotEquals(sealer.seal("f", "k", secret), sealer.seal("f", "k", secret))
    }

    @Test
    fun boundToItsSlot() {
        val sealed = sealer.seal("f", "k", secret)
        assertNull(sealer.open("f", "other", sealed))
        assertNull(sealer.open("other", "k", sealed))
    }

    @Test
    fun tamperingFails() {
        val bytes = Base64.decode(sealer.seal("f", "k", secret))
        bytes[bytes.size - 1] = (bytes[bytes.size - 1].toInt() xor 1).toByte()
        assertNull(sealer.open("f", "k", Base64.encode(bytes)))
    }

    @Test
    fun anotherKeyFails() {
        val other = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val sealed = sealer.seal("f", "k", secret)
        assertNull(SealedValues { other }.open("f", "k", sealed))
    }

    @Test
    fun garbageIsRejected() {
        assertNull(sealer.open("f", "k", "not base64 at all!"))
        assertNull(sealer.open("f", "k", Base64.encode(ByteArray(10))))
        assertNull(sealer.open("f", "k", ""))
    }
}
