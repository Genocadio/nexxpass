package com.nexxserve.nexxpass.security

import android.content.Context
import android.util.Base64
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Keeps the device Secret Key (`lib/services/device_key_service.dart`,
 * `docs/vault-format.md` §10) in its own [KeystorePrefs] file, sealed by the
 * Android Keystore key. A restored backup of the prefs file cannot be opened
 * on another device (the Keystore key never leaves this one), so it reads as
 * no key at all.
 *
 * Registered on every Flutter engine that can check a master password: the
 * app's and the autofill / passkey background engine.
 */
object DeviceKeyChannel {
    private const val TAG = "DeviceKeyChannel"
    private const val CHANNEL = "com.nexxserve.nexxpass/device_key"
    private const val FILE = "nexxpass_device_key_v1"
    private const val NAME = "device_key"
    private const val KEY_LEN = 32

    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "nexxpass-device-key").apply { isDaemon = true }
    }

    @Volatile
    private var store: KeystorePrefs? = null

    private fun store(context: Context): KeystorePrefs =
        store ?: synchronized(this) {
            store ?: KeystorePrefs.open(context, FILE, null).also { store = it }
        }

    fun register(context: Context, messenger: BinaryMessenger) {
        val appCtx = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            val key = if (call.method == "write") call.argument<ByteArray>("key") else null
            worker.execute {
                val reply: Any? = try {
                    when (call.method) {
                        "read" -> read(appCtx)
                        "write" -> key != null && key.size == KEY_LEN && write(appCtx, key)
                        "delete" -> store(appCtx).remove(NAME)
                        else -> NOT_IMPLEMENTED
                    }
                } catch (e: Exception) {
                    Log.e(TAG, "${call.method} failed: ${e.javaClass.simpleName}")
                    if (call.method == "read") null else false
                } finally {
                    key?.fill(0)
                }
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    if (reply === NOT_IMPLEMENTED) result.notImplemented() else result.success(reply)
                }
            }
        }
    }

    private val NOT_IMPLEMENTED = Any()

    private fun read(context: Context): ByteArray? {
        val encoded = store(context).getString(NAME) ?: return null
        val bytes = Base64.decode(encoded, Base64.NO_WRAP)
        return if (bytes.size == KEY_LEN) bytes else null
    }

    private fun write(context: Context, key: ByteArray): Boolean =
        store(context).putString(NAME, Base64.encodeToString(key, Base64.NO_WRAP))
}
