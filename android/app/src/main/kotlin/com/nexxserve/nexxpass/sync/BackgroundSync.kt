package com.nexxserve.nexxpass.sync

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Background sync on Android, kept honest about what is possible.
 *
 * Syncing needs the device signing key and the vault key, which exist only in
 * memory while the vault is unlocked. So a job never starts the app or
 * touches storage itself: it wakes a process that is still alive (the app
 * in the background, vault not yet locked) and asks the running Dart sync
 * engine to sync. With no live engine, or a locked vault, it does nothing
 * and reports success. Nothing is decrypted or sent by this class.
 *
 * Two jobs: a periodic one (every 30 min, network required) while sync is on,
 * and a one-off when the app goes to the background with edits still queued,
 * so they reach the server even if the person switches apps right away.
 */
object BackgroundSync {
    private const val TAG = "NexxPassBgSync"
    const val CHANNEL = "com.nexxserve.nexxpass/background_sync"
    private const val PERIODIC = "nexxpass_sync_periodic"
    private const val SOON = "nexxpass_sync_soon"

    /** How long a job waits for the Dart sync to finish. */
    private const val SYNC_TIMEOUT_S = 90L

    @Volatile
    private var channel: MethodChannel? = null

    private val main = Handler(Looper.getMainLooper())

    /** Called from configureFlutterEngine: binds the channel both ways. */
    fun attach(context: Context, messenger: BinaryMessenger) {
        val appContext = context.applicationContext
        val ch = MethodChannel(messenger, CHANNEL)
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "schedulePeriodic" -> {
                    schedulePeriodic(appContext)
                    result.success(null)
                }
                "syncSoon" -> {
                    syncSoon(appContext)
                    result.success(null)
                }
                "cancelAll" -> {
                    cancelAll(appContext)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        channel = ch
    }

    /** The engine is going away: jobs find no one to ask and do nothing. */
    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private fun networkConstraints() = Constraints.Builder()
        .setRequiredNetworkType(NetworkType.CONNECTED)
        .build()

    fun schedulePeriodic(context: Context) {
        val request = PeriodicWorkRequestBuilder<SyncWorker>(30, TimeUnit.MINUTES)
            .setConstraints(networkConstraints())
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 1, TimeUnit.MINUTES)
            .build()
        WorkManager.getInstance(context)
            .enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.KEEP, request)
    }

    fun syncSoon(context: Context) {
        val request = OneTimeWorkRequestBuilder<SyncWorker>()
            .setConstraints(networkConstraints())
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(context)
            .enqueueUniqueWork(SOON, ExistingWorkPolicy.REPLACE, request)
    }

    fun cancelAll(context: Context) {
        val wm = WorkManager.getInstance(context)
        wm.cancelUniqueWork(PERIODIC)
        wm.cancelUniqueWork(SOON)
    }

    /**
     * Asks the live Dart engine to sync and waits for its answer:
     * "synced", "skipped" (locked, sync off), or "failed" (worth a retry).
     * Runs on the worker's thread; the channel call is posted to main.
     */
    internal fun requestSync(): String {
        val ch = channel ?: return "skipped"
        val answer = AtomicReference("failed")
        val done = CountDownLatch(1)
        main.post {
            try {
                ch.invokeMethod("syncNow", null, object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        answer.set(result as? String ?: "failed")
                        done.countDown()
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        Log.w(TAG, "sync error: $code")
                        done.countDown()
                    }

                    override fun notImplemented() {
                        answer.set("skipped")
                        done.countDown()
                    }
                })
            } catch (e: Exception) {
                Log.w(TAG, "sync request failed: ${e.javaClass.simpleName}")
                done.countDown()
            }
        }
        if (!done.await(SYNC_TIMEOUT_S, TimeUnit.SECONDS)) {
            Log.w(TAG, "sync timed out")
            return "failed"
        }
        return answer.get()
    }
}

class SyncWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result = when (BackgroundSync.requestSync()) {
        "failed" -> if (runAttemptCount < 3) Result.retry() else Result.success()
        else -> Result.success()
    }
}
