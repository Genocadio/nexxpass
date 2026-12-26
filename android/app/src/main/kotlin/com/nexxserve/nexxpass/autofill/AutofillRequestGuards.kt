package com.nexxserve.nexxpass.autofill

import android.content.IntentSender
import android.os.CancellationSignal
import android.os.SystemClock
import android.service.autofill.FillCallback
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.util.Log
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Limits on one walk of a screen's view tree.
 *
 * The tree comes from another app, so its size is the other app's choice: a
 * page can nest views thousands deep or hold tens of thousands of them. A
 * login form never needs either, so past these limits the walk stops, and
 * [truncated] says so in the log rather than the service running out of stack
 * or time.
 */
internal class WalkBudget(
    private val maxNodes: Int = MAX_NODES,
    private val maxDepth: Int = MAX_DEPTH,
) {
    var nodes = 0
        private set
    var truncated = false
        private set

    /**
     * Counts one node at [depth] (1 for a window's root). False when the walk
     * must skip it and everything under it.
     */
    fun enter(depth: Int): Boolean {
        if (depth > maxDepth || nodes >= maxNodes) {
            truncated = true
            return false
        }
        nodes++
        return true
    }

    companion object {
        /** Far above any real form; a long web page reports a few thousand. */
        const val MAX_NODES = 10_000

        /** Deep enough for nested web layouts, far below a stack overflow. */
        const val MAX_DEPTH = 200
    }
}

/** Threads for autofill work, with room for the recursive tree walks. */
internal object AutofillWorker {
    /**
     * An ordinary thread's stack (about 1 MB on Android) overflows well inside
     * what a hostile tree can nest; the walks that are not capped by
     * [WalkBudget] still get this much room.
     */
    const val STACK_BYTES = 32L * 1024 * 1024

    fun newExecutor(name: String): ExecutorService =
        Executors.newSingleThreadExecutor { r ->
            Thread(null, r, name, STACK_BYTES).apply { isDaemon = true }
        }
}

/**
 * Why a fill request got the answer it did, logged once per request.
 *
 * Only these codes, form kinds and counts are logged: never a field's value,
 * a domain or an account name. They are what turns "autofill didn't show up"
 * into a cause.
 */
internal enum class FillOutcome(val code: String) {
    OFFERED("offered"),
    NOTHING_TO_OFFER("nothing-to-offer"),
    UNLOCK("unlock"),
    COLD_START("cold-start"),
    DISABLED("disabled"),
    NO_CONTEXT("no-context"),
    OWN_APP("own-app"),
    SKIPPED_SCREEN("skipped-screen"),
    BLOCKED_SITE("blocked-site"),
    NO_FORM("no-form"),
    NO_FIELDS("no-fields"),
    CANCELED("canceled"),
    SHUTTING_DOWN("shutting-down"),
    TOO_DEEP("too-deep"),
    ERROR("error"),
}

/**
 * Answers one fill request exactly once.
 *
 * The framework throws if a callback is answered twice, and on a worker
 * thread that throw takes the whole process down, so every path goes through
 * here: the first answer wins, later ones are dropped. A request the
 * framework cancelled is answered with nothing.
 */
internal class FillReply(
    private val callback: FillCallback,
    signal: CancellationSignal,
) {
    private val answered = AtomicBoolean(false)
    private val startedAt = SystemClock.elapsedRealtime()

    @Volatile
    private var canceled = signal.isCanceled

    /** The form kind, once known, for the log line. */
    @Volatile
    var kind: String = "-"

    /** The tree walk's size, once known, for the log line. */
    @Volatile
    var walk: WalkBudget? = null

    init {
        try {
            signal.setOnCancelListener { canceled = true }
        } catch (_: RuntimeException) {
            // A signal takes one listener; without it the checks still read
            // isCanceled through [canceled]'s initial value.
        }
    }

    val isCanceled: Boolean get() = canceled

    val isAnswered: Boolean get() = answered.get()

    fun send(response: FillResponse?, outcome: FillOutcome) {
        if (!answered.compareAndSet(false, true)) return
        val final = if (canceled && outcome != FillOutcome.CANCELED) FillOutcome.CANCELED else outcome
        val w = walk
        Log.i(
            TAG,
            "fill: ${final.code} kind=$kind nodes=${w?.nodes ?: 0} " +
                "truncated=${w?.truncated ?: false} " +
                "ms=${SystemClock.elapsedRealtime() - startedAt}"
        )
        try {
            callback.onSuccess(if (final == FillOutcome.CANCELED) null else response)
        } catch (e: RuntimeException) {
            // The framework already gave up on this request (timed out, or
            // the session ended): nothing is left to answer.
            Log.w(TAG, "fill: answer not delivered (${e.javaClass.simpleName})")
        }
    }

    /** The response as built: rows when there are any, nothing otherwise. */
    fun onSuccess(response: FillResponse?) =
        send(response, if (response != null) FillOutcome.OFFERED else FillOutcome.NOTHING_TO_OFFER)

    private companion object {
        const val TAG = "NexxPassAutofill"
    }
}

/** Answers one save request exactly once; see [FillReply]. */
internal class SaveReply(private val callback: SaveCallback) {
    private val answered = AtomicBoolean(false)

    val isAnswered: Boolean get() = answered.get()

    fun onSuccess() = answer { callback.onSuccess() }

    fun onSuccess(sender: IntentSender) = answer { callback.onSuccess(sender) }

    fun onFailure(message: CharSequence?) = answer { callback.onFailure(message) }

    private inline fun answer(block: () -> Unit) {
        if (!answered.compareAndSet(false, true)) return
        try {
            block()
        } catch (e: RuntimeException) {
            Log.w(TAG, "save: answer not delivered (${e.javaClass.simpleName})")
        }
    }

    private companion object {
        const val TAG = "NexxPassAutofill"
    }
}
