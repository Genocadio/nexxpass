package com.nexxserve.nexxpass.autofill

import java.util.concurrent.atomic.AtomicInteger

/**
 * Process-wide counter: an autofill unlock/search/passkey activity is in the
 * foreground.
 *
 * The Flutter app's lifecycle observer would otherwise lock the vault when
 * [AutofillAuthActivity] pauses [MainActivity]. Password managers must keep
 * the session open until the user returns to the login field.
 *
 * Uses a reference counter ([acquire] / [release]) instead of a bare boolean so
 * overlapping activity transitions (where the incoming activity's `onCreate`
 * runs before the outgoing activity's `onDestroy`) never clear the flag while a
 * surface is still live.
 */
object AutofillSession {
    private val activeCount = AtomicInteger(0)

    val active: Boolean
        get() = activeCount.get() > 0

    fun acquire() {
        activeCount.incrementAndGet()
    }

    fun release() {
        activeCount.updateAndGet { current -> if (current > 0) current - 1 else 0 }
    }

    /**
     * How long after the last autofill activity the auto-lock keeps deferring.
     *
     * A multi-step login spends minutes in *another* app: the vault unlocks
     * for step one, the user types, gets redirected, and step two arrives.
     * With a short auto-lock (users do set 0/15/30 seconds) the background
     * lock lands between the steps and re-prompts inside a flow the user is
     * already halfway through. [noteAutofillActivity] — called on every fill
     * request and on every successful cascade unlock — opens this window; the
     * Dart side retries its suppressed lock every 5s and the lock lands the
     * moment the window closes, so this only ever *delays* a lock, never
     * cancels one. Two minutes equals the default auto-lock timeout: long
     * enough to type an email and survive a redirect, short enough that an
     * abandoned flow is not left open.
     */
    private const val FLOW_WINDOW_MS = 120_000L

    @Volatile
    private var lastFlowActivityAt: Long = 0L

    /**
     * Hook wired by [AutofillEngineManager] to push a short grace window
     * (`vault_extend_grace(30_000)`) into Rust whenever an autofill or passkey
     * flow progresses, so a 0s background lock never kills an in-flight pick.
     */
    @Volatile
    var onGraceExtend: ((Long) -> Unit)? = null

    /** Note that an autofill flow (fill request or unlock) just progressed. */
    fun noteAutofillActivity() {
        lastFlowActivityAt = android.os.SystemClock.elapsedRealtime()
        try {
            onGraceExtend?.invoke(30_000L)
        } catch (_: Throwable) {}
    }

    /** True while that flow window is still open. */
    fun isFlowWindowOpen(): Boolean {
        val last = lastFlowActivityAt
        return last != 0L && android.os.SystemClock.elapsedRealtime() - last <= FLOW_WINDOW_MS
    }

    /**
     * True when the most recent fill request came from browser compatibility
     * mode, where password values in the structure can be obfuscated.
     *
     * The fill request itself holds the flag, but the response rebuilt after
     * an in-popup unlock (`AutofillAuthActivity`) no longer has access to it,
     * so the flag is carried here for that rebuild.
     */
    @Volatile
    var isCompatMode: Boolean = false
}
