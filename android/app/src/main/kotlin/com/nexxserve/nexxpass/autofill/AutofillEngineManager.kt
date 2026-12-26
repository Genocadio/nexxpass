package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.autofill.FillCallback
import android.service.autofill.FillResponse
import android.util.Log
import androidx.annotation.RequiresApi
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The Flutter engine and Dart bridge the autofill surfaces talk to: reuse
 * the app's engine or warm one background engine, and run blocking bridge
 * queries off the main thread.
 */
@RequiresApi(Build.VERSION_CODES.O)
internal object AutofillEngineManager {

    private const val TAG = "NexxPassAutofill"

    const val BRIDGE_CHANNEL = "com.nexxserve.nexxpass/autofill"

    const val ENGINE_ID = "com.nexxserve.nexxpass.autofill_engine"

    /** Upper bound on *creating* a background FlutterEngine. */
    private const val ENGINE_READY_TIMEOUT_MS = 3500L

    /**
     * How long a fill request waits for the Dart bridge to answer.
     *
     * Deliberately short, and deliberately not the same value the unlock
     * flow uses.  A fabric that says "locked" costs nothing: the vault
     * session lives in process memory, so a process that has just been
     * created — exactly the case where the bridge is still coming up —
     * cannot possibly hold an unlocked vault.  Answering promptly with the
     * unlock row is both faster and, for that case, always correct.
     */
    private const val BRIDGE_READY_TIMEOUT_MS = 1500L

    /**
     * How long the unlock flow waits for the bridge.
     *
     * It cannot proceed at all without it, and it runs behind a dialog the
     * user is already looking at, so it is worth being patient.
     */
    const val UNLOCK_ENGINE_READY_TIMEOUT_MS = 15000L

    /**
     * Per-probe timeout for a bridge call.
     *
     * The reply is posted to the main looper, which is busy while an app
     * cold-starts and while the IME animates in, so a tight timeout reports
     * "not ready" for a bridge that is in fact already answering.
     */
    private const val BRIDGE_PROBE_TIMEOUT_MS = 1200L

    private const val BRIDGE_PROBE_INTERVAL_MS = 100L

    private const val QUERY_TIMEOUT_MS = 2500L

    /**
     * How long a fill request waits for the engine before answering with
     * the unlock row instead.
     *
     * Short on purpose: only a process that was just created can miss the
     * bridge, and such a process cannot hold an unlocked vault, so the
     * unlock row is the right answer immediately.  Everything the engine
     * still has to do keeps running in the background.
     */
    internal const val FILL_ENGINE_WAIT_MS = 600L

    /**
     * How many times a bridge query re-arms its wait after being
     * interrupted before giving up and reporting "no result".
     *
     * Two attempts, not more: the interrupt seen in the field comes from
     * the service being torn down while a fill is in flight, and a second
     * interruption means that really is happening.
     */
    private const val MAX_BRIDGE_INTERRUPT_RETRIES = 2

    /** Timeout for a bridge call that decrypts and returns a password. */
    const val PASSWORD_TIMEOUT_MS = 4000L

    /** Argon2id master-password unlock can take several seconds. */
    const val UNLOCK_TIMEOUT_MS = 20000L

    @Volatile
    private var sharedBackgroundEngine: FlutterEngine? = null

    private val idleHandler = Handler(Looper.getMainLooper())

    init {
        AutofillSession.onGraceExtend = { ms -> notifyGraceExtend(ms) }
    }

    /** Returns an already-live FlutterEngine without cold-starting one. */
    private fun liveEngineOrNull(): FlutterEngine? =
        FlutterEngineCache.getInstance().get(ENGINE_ID) ?: sharedBackgroundEngine

    /**
     * Pushes a short grace extension into Rust via whichever FlutterEngine is
     * already running (no-op if no engine is live).
     */
    fun notifyGraceExtend(ms: Long = 30_000L) {
        val engine = liveEngineOrNull() ?: return
        idleHandler.post {
            try {
                MethodChannel(engine.dartExecutor.binaryMessenger, BRIDGE_CHANNEL)
                    .invokeMethod("extendGrace", mapOf("ms" to ms.toInt()))
            } catch (_: Throwable) {}
        }
    }

    /**
     * Routes `ACTION_SCREEN_OFF` to Rust's `vault_on_device_locked()` through
     * any live background autofill engine when `MainActivity` is not attached.
     */
    fun notifyDeviceLocked() {
        val engine = liveEngineOrNull() ?: return
        idleHandler.post {
            try {
                MethodChannel(engine.dartExecutor.binaryMessenger, BRIDGE_CHANNEL)
                    .invokeMethod("onDeviceLocked", null)
            } catch (_: Throwable) {}
        }
    }

    private const val ENGINE_IDLE_TIMEOUT_MS = 15 * 60 * 1000L // 15 minutes

    private val idleTimeoutRunnable = Runnable {
        Log.i(TAG, "Autofill background engine idle timeout reached; releasing engine to reclaim RAM")
        releaseBackgroundEngine()
    }

    private fun scheduleIdleTimeout() {
        idleHandler.removeCallbacks(idleTimeoutRunnable)
        idleHandler.postDelayed(idleTimeoutRunnable, ENGINE_IDLE_TIMEOUT_MS)
    }

    @Synchronized
    fun releaseBackgroundEngine() {
        idleHandler.removeCallbacks(idleTimeoutRunnable)
        val engine = sharedBackgroundEngine ?: return
        sharedBackgroundEngine = null
        val looper = Looper.getMainLooper()
        val destroyTask = Runnable {
            try {
                engine.destroy()
                Log.i(TAG, "releaseBackgroundEngine: destroyed background engine")
            } catch (e: Exception) {
                Log.e(TAG, "releaseBackgroundEngine failed: ${e.message}", e)
            }
        }
        if (Looper.myLooper() == looper) {
            destroyTask.run()
        } else {
            Handler(looper).post(destroyTask)
        }
    }

    // ── Delivery after unlock ───────────────────────────────────────────
    // The unlocked FillResponse is delivered by the framework itself: the
    // locked response declares setAuthentication(...), and
    // AutofillAuthActivity returns the unlocked response to the framework in
    // EXTRA_AUTHENTICATION_RESULT.
    //
    // There is deliberately no "re-invoke the stored FillCallback" path. A
    // FillCallback is single-use, and respondUnlock consumes its callback
    // when it returns the locked row, so any later onSuccess() on that
    // callback throws IllegalStateException("Already called") and can never
    // deliver anything.

    /**
     * Prefer the running main engine; else spawn (once) and warm a background one.
     *
     * @param readyTimeoutMs how long to wait for the Dart side to answer.
     * @return the engine, or null when it is not answering yet.  A null
     *   return does **not** mean the engine was thrown away — see below.
     */
    fun obtainEngine(
        context: Context,
        readyTimeoutMs: Long = BRIDGE_READY_TIMEOUT_MS
    ): FlutterEngine? {
        val startedAt = SystemClock.elapsedRealtime()
        // The app's own engine is fully initialised before it is cached.
        FlutterEngineCache.getInstance()[ENGINE_ID]?.let {
            Log.d(TAG, "obtainEngine: cached main engine; waiting for bridge")
            if (awaitBridgeReady(it, readyTimeoutMs)) {
                logEnginePath("main", startedAt)
                return it
            }
            Log.w(TAG, "obtainEngine: cached bridge not ready; warming fallback")
        }

        val warm = sharedBackgroundEngine
        val engine = warm
            ?: createAndCacheBackgroundEngine(context)
            ?: return null

        scheduleIdleTimeout()

        val path = if (warm != null) "background-warm" else "background-cold"
        if (awaitBridgeReady(engine, readyTimeoutMs)) {
            logEnginePath(path, startedAt)
            return engine
        }
        Log.w(TAG, "obtainEngine: bridge not ready within ${readyTimeoutMs}ms")
        logEnginePath("$path-not-ready", startedAt)
        return null
    }

    /**
     * One line per engine lookup for the cold-start measurements in
     * docs/autofill-review.md §10.1: which engine answered, how long it took,
     * and the process's memory (PSS, read only when an engine was started).
     */
    private fun logEnginePath(path: String, startedAt: Long) {
        val ms = SystemClock.elapsedRealtime() - startedAt
        val pss = if (path.startsWith("background-cold")) {
            " pssKb=${android.os.Debug.getPss()}"
        } else {
            ""
        }
        Log.i(TAG, "engine: path=$path ms=$ms$pss")
    }

    /**
     * Create the background engine at most once, and cache it immediately.
     *
     * The caching is the important part.  This used to keep the engine only
     * once the Dart bridge had answered, so a slow cold start discarded a
     * live engine — its Dart entrypoint kept running and its Rust binding
     * kept its memory — while the very next request built another one.  A
     * device that had been idle could therefore spawn engine after engine
     * and still never find a warm bridge.  Caching up front means the second
     * request always reuses the first engine, and the bridge it is warming
     * only has to come up once.
     */
    @Synchronized
    private fun createAndCacheBackgroundEngine(context: Context): FlutterEngine? {
        sharedBackgroundEngine?.let { return it }

        val latch = CountDownLatch(1)
        var created: FlutterEngine? = null
        val createTask = Runnable {
            try {
                created = createBackgroundEngine(context)
            } catch (e: Exception) {
                Log.e(TAG, "createBackgroundEngine failed: ${e.message}", e)
            } finally {
                latch.countDown()
            }
        }
        val looper = Looper.getMainLooper()
        if (Looper.myLooper() == looper) {
            createTask.run()
        } else {
            Handler(looper).post(createTask)
        }
        try {
            latch.await(ENGINE_READY_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (e: InterruptedException) {
            Log.w(TAG, "obtainEngine latch.await interrupted")
        }

        created?.let { sharedBackgroundEngine = it }
        return created
    }

    private fun createBackgroundEngine(context: Context): FlutterEngine {
        Log.i(TAG, "createBackgroundEngine: warming background engine")
        val appCtx = context.applicationContext
        val loader = FlutterInjector.instance().flutterLoader()
        if (!loader.initialized()) {
            loader.startInitialization(appCtx)
            loader.ensureInitializationComplete(appCtx, arrayOfNulls(0))
        }
        val entrypoint = DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "autofillMain")
        val engine = FlutterEngine(appCtx)
        GeneratedPluginRegistrant.registerWith(engine)
        com.nexxserve.nexxpass.security.DeviceKeyChannel.register(appCtx, engine.dartExecutor.binaryMessenger)
        engine.dartExecutor.executeDartEntrypoint(entrypoint)
        return engine
    }

    /** Poll `isUnlocked` until the Dart bridge handler is registered. */
    private fun awaitBridgeReady(engine: FlutterEngine, timeoutMs: Long): Boolean {
        // Spins on the blocking probe below, so it inherits the same
        // main-thread ban — and on the main thread it would not merely
        // deadlock once, it would busy-wait the whole `timeoutMs`.
        if (Looper.myLooper() == Looper.getMainLooper()) {
            Log.e(TAG, "awaitBridgeReady refused: called on the main thread")
            return false
        }
        val messenger = engine.dartExecutor.binaryMessenger ?: return false
        val channel = MethodChannel(messenger, BRIDGE_CHANNEL)
        val deadline = SystemClock.elapsedRealtime() + timeoutMs
        while (SystemClock.elapsedRealtime() < deadline) {
            val ok = queryBridgeSync(channel, "isUnlocked", null, BRIDGE_PROBE_TIMEOUT_MS)
            if (ok is Boolean) return true
            try {
                Thread.sleep(BRIDGE_PROBE_INTERVAL_MS)
            } catch (_: InterruptedException) {
                return false
            }
        }
        return false
    }

    fun queryBridge(
        engine: FlutterEngine,
        method: String,
        args: Map<String, Any?>?,
        timeoutMs: Long = QUERY_TIMEOUT_MS
    ): Any? {
        val messenger = engine.dartExecutor.binaryMessenger ?: return null
        return queryBridgeSync(MethodChannel(messenger, BRIDGE_CHANNEL), method, args, timeoutMs)
    }

    fun queryBridgeSync(
        channel: MethodChannel,
        method: String,
        args: Any?,
        timeoutMs: Long
    ): Any? {
        // The bridge reply is delivered on the platform thread, so this
        // function waits for a runnable that only the platform thread can
        // execute. Calling it *on* the platform thread is therefore a
        // guaranteed self-deadlock: `invokeMethod` is posted to the main
        // looper and the main looper immediately blocks on the latch below,
        // wedging the entire UI for `timeoutMs`. Every caller today runs on
        // a background executor, but nothing enforces that, so refuse (and
        // say so) rather than hang the app.
        if (Looper.myLooper() == Looper.getMainLooper()) {
            Log.e(
                TAG,
                "queryBridgeSync method=$method refused: blocking probe on " +
                    "the main thread would deadlock"
            )
            return null
        }

        val handler = Handler(Looper.getMainLooper())
        val start = SystemClock.elapsedRealtime()

        // Retry once, and only for an *interrupted* wait.  A spurious
        // interrupt — the service being unbound mid-fill is the case seen
        // in practice — must not be reported as "no result": every caller
        // reads a null as "the vault has nothing for this site" and builds
        // a response with zero logins, so one stray interrupt makes the
        // suggestions vanish until the user refocuses the field.  The
        // interrupt flag is cleared by the throw, so the second wait can
        // complete; the original deadline still bounds the whole call.
        var interrupted = 0
        while (true) {
            val latch = CountDownLatch(1)
            var result: Any? = null
            var error = false

            handler.post {
                try {
                    channel.invokeMethod(method, args, object : MethodChannel.Result {
                        override fun success(o: Any?) {
                            result = o
                            latch.countDown()
                        }

                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                            Log.e(TAG, "queryBridgeSync method=$method error=$errorCode")
                            error = true
                            latch.countDown()
                        }

                        override fun notImplemented() {
                            Log.e(TAG, "queryBridgeSync method=$method notImplemented")
                            error = true
                            latch.countDown()
                        }
                    })
                } catch (e: Exception) {                        Log.e(TAG, "queryBridgeSync method=$method post exception: ${e.javaClass.simpleName}")
                    error = true
                    latch.countDown()
                }
            }

            val remaining = timeoutMs - (SystemClock.elapsedRealtime() - start)
            if (remaining <= 0L) {
                Log.w(TAG, "queryBridgeSync method=$method timed out after ${timeoutMs}ms")
                return null
            }
            val completed = try {
                latch.await(remaining, TimeUnit.MILLISECONDS)
            } catch (e: InterruptedException) {
                interrupted++
                Log.w(
                    TAG,
                    "queryBridgeSync method=$method interrupted " +
                        "(attempt $interrupted of $MAX_BRIDGE_INTERRUPT_RETRIES)"
                )
                if (interrupted >= MAX_BRIDGE_INTERRUPT_RETRIES) return null
                continue
            }
            if (!completed) {
                Log.w(TAG, "queryBridgeSync method=$method timed out after ${timeoutMs}ms")
                return null
            }
            val elapsed = SystemClock.elapsedRealtime() - start
            if (error) {
                Log.e(TAG, "queryBridgeSync method=$method failed after ${elapsed}ms")
                return null
            }
            // Method + latency only: `fillForPackage` / `listRecords` / `fillPassword`
            // results carry vault contents (titles, usernames, passwords) and never
            // belong in logcat.
            Log.d(TAG, "queryBridgeSync method=$method ok in ${elapsed}ms")
            return result
        }
    }
}
