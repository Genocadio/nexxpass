package com.nexxserve.nexxpass

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import javax.crypto.KeyGenerator

/**
 * Window security and the background worker the platform channels share.
 *
 * Owns `FLAG_SECURE` for [activity] and the single crypto thread that
 * Keystore and encrypted-storage handlers run on, so that no method-channel
 * callback blocks the UI thread.
 */
internal class PlatformSecurityHelper(private val activity: Activity) {
    /**
     * Single background thread for Keystore and encrypted-storage work.
     *
     * Flutter delivers `MethodChannel` callbacks on the main thread, so any
     * handler that touches the Android Keystore or Keystore-encrypted prefs
     * would otherwise block the UI.  A first-time `KeyGenerator.generateKey()`
     * or the first use of the prefs' Keystore key is a hardware
     * round-trip that can take hundreds of milliseconds, which is long enough to
     * drop frames and, on slow devices, trip an ANR.
     */
    val cryptoExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    val mainHandler = Handler(Looper.getMainLooper())

    /**
     * Run [work] on [cryptoExecutor] and deliver the outcome back on the UI
     * thread. `MethodChannel.Result` MUST be completed on the platform thread,
     * so callers never resume the Dart future from the worker thread.
     */
    fun <T> offMainThread(
        work: () -> T,
        onSuccess: (T) -> Unit,
        onFailure: (Exception) -> Unit
    ) {
        cryptoExecutor.execute {
            try {
                val value = work()
                mainHandler.post { onSuccess(value) }
            } catch (e: Exception) {
                mainHandler.post { onFailure(e) }
            }
        }
    }


    fun shutdown() {
        cryptoExecutor.shutdownNow()
    }

    fun applySecureFlag(enabled: Boolean) {
        activity.runOnUiThread {
            val flags = WindowManager.LayoutParams.FLAG_SECURE
            if (enabled) {
                activity.window.addFlags(flags)
            } else {
                activity.window.clearFlags(flags)
            }
        }
    }
}
