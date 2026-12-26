package com.nexxserve.nexxpass.autofill

import android.app.PendingIntent
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.content.SharedPreferences
import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.service.autofill.SaveInfo
import android.service.autofill.SaveRequest
import android.util.Log
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import com.nexxserve.nexxpass.R
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.MATCH_ANY_TEXT
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.buildFillResponseForStructure
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.buildInlinePresentation
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.FILL_ENGINE_WAIT_MS
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.obtainEngine
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.queryBridge
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.releaseBackgroundEngine
import com.nexxserve.nexxpass.autofill.AutofillPrefs.PREF_FILE
import com.nexxserve.nexxpass.autofill.AutofillPrefs.PREF_FILL_ENABLED
import com.nexxserve.nexxpass.autofill.AutofillPrefs.blockedSites
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.extractDomain
import com.nexxserve.nexxpass.autofill.AutofillPrefs.excludedPackages
import com.nexxserve.nexxpass.autofill.AutofillPrefs.saveOffersEnabled
import com.nexxserve.nexxpass.autofill.AutofillPrefs.useInlineSuggestions
import com.nexxserve.nexxpass.autofill.AutofillSaveInfoBuilder.attachCardSaveInfo
import com.nexxserve.nexxpass.autofill.AutofillSaveInfoBuilder.attachIdentitySaveInfo
import com.nexxserve.nexxpass.autofill.AutofillSaveInfoBuilder.attachSaveInfo
import com.nexxserve.nexxpass.autofill.AutofillStructureParser.parseForm
import com.nexxserve.nexxpass.autofill.AutofillStructureParser.walkBudgetOf
import java.util.concurrent.ExecutorService

/**
 * NexxPass Autofill Service.
 *
 * Supports dropdown suggestions and Android 11+ keyboard inline suggestions
 * (Gboard, Samsung Keyboard, etc.). Runs in the same process as the main
 * Flutter app and shares the Rust vault session.
 */
@RequiresApi(Build.VERSION_CODES.O)
class NexxPassAutofillService : AutofillService() {

    companion object {
        private const val TAG = "NexxPassAutofill"
        const val ACTION_UNLOCK_FOR_AUTOFILL = "com.nexxserve.nexxpass.UNLOCK_FOR_AUTOFILL"
        const val ACTION_SAVE_AND_UNLOCK = "com.nexxserve.nexxpass.SAVE_AND_UNLOCK"
        const val ACTION_SEARCH_AND_FILL = "com.nexxserve.nexxpass.SEARCH_AND_FILL"
        const val EXTRA_SEARCH_DOMAIN = "com.nexxserve.nexxpass.EXTRA_SEARCH_DOMAIN"

        /**
         * The package of the app the fill request came from, so the picker can
         * name it. Separate from the domain (which says *where on the web*)
         * and from the capture's `package` (which is `AutofillMatchTarget`'s
         * answer and is empty for a web form) — this is the raw calling
         * package, always.
         */
        const val EXTRA_SEARCH_PACKAGE = "com.nexxserve.nexxpass.EXTRA_SEARCH_PACKAGE"

        /**
         * Which kind of record the search screen may list: `"login"` or
         * `"card"`. A payment form's search screen shows cards only, so a
         * username is never displayed next to a card number field.
         */
        const val EXTRA_SEARCH_FORM_KIND = "com.nexxserve.nexxpass.EXTRA_SEARCH_FORM_KIND"

        /**
         * True when a fill request was generated in browser compatibility mode
         * (password values may be obfuscated). API 29+ only.
         */
        fun isCompatMode(request: FillRequest): Boolean =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                (request.flags and FillRequest.FLAG_COMPATIBILITY_MODE_REQUEST) ==
                FillRequest.FLAG_COMPATIBILITY_MODE_REQUEST

        /**
         * PendingIntent flags for activities the framework launches on our
         * behalf (authentication / search rows). Mutable on Android 12+ so the
         * framework can attach its result data.
         */
        fun authenticatingPendingIntentFlags(): Int =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_CANCEL_CURRENT
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
    }

    private val executor: ExecutorService = AutofillWorker.newExecutor("nexxpass-autofill-fill")

    /** Save requests: walked apart from fills (see [onSaveRequest]). */
    private val saveExecutor: ExecutorService = AutofillWorker.newExecutor("nexxpass-autofill-save")

    /**
     * Fills currently inside [handleFill].
     *
     * Only read for logging: [onDestroy] reports whether it raced an active
     * fill, which is the difference between "the service was idle" and "the
     * service was torn down while the user was looking at a login form".
     */
    @Volatile
    private var inFlightFills = 0

    private val prefs: SharedPreferences by lazy {
        getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
    }

    private val isFillEnabled: Boolean
        get() = prefs.getBoolean(PREF_FILL_ENABLED, true)

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        Log.i(TAG, "onTrimMemory: level=$level")
        // Do not tear down the background engine at TRIM_MEMORY_RUNNING_LOW or
        // TRIM_MEMORY_RUNNING_CRITICAL while the user is actively interacting:
        // releasing it forces the very next autofill request into a 1.3s+ cold
        // isolate start. Release only once the process is backgrounded and
        // eligible for LRU reclamation (MODERATE / COMPLETE), or after the
        // 15-minute idle timer fires.
        if (level >= ComponentCallbacks2.TRIM_MEMORY_MODERATE) {
            releaseBackgroundEngine()
        }
    }

    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback
    ) {
        val reply = FillReply(callback, cancellationSignal)
        if (!isFillEnabled) return reply.send(null, FillOutcome.DISABLED)
        if (reply.isCanceled) return reply.send(null, FillOutcome.CANCELED)

        val contexts = request.fillContexts
        if (contexts.isEmpty()) return reply.send(null, FillOutcome.NO_CONTEXT)
        val structure = contexts.last().structure
        val packageName = structure.activityComponent?.packageName ?: ""
        if (packageName.isEmpty() || packageName == applicationContext.packageName) {
            return reply.send(null, FillOutcome.OWN_APP)
        }

        // The OS asking for the device credential is not a login.  Its PIN box is
        // a genuine textPassword field, so it would otherwise pass every check
        // and invite the user to type a vault password into the lock screen.
        if (AutofillSkipList.shouldSkip(
                packageName,
                structure.activityComponent?.className,
                excludedPackages(this)
            )
        ) {
            return reply.send(null, FillOutcome.SKIPPED_SCREEN)
        }

        // Remembered for the post-unlock rebuild in AutofillAuthActivity.
        AutofillSession.isCompatMode = isCompatMode(request)

        // Everything that reads the tree runs on the worker: the tree is the
        // other app's, of any size and depth, and the main thread is neither
        // the place to wait for it nor deep enough to walk it.
        try {
            executor.execute {
                inFlightFills++
                try {
                    if (reply.isCanceled) return@execute reply.send(null, FillOutcome.CANCELED)
                    reply.walk = walkBudgetOf(structure)
                    val form = parseForm(structure)
                        ?: return@execute reply.send(null, FillOutcome.NO_FORM)
                    reply.kind = form.formKind

                    // A blocked site or app gets nothing, locked or not: no
                    // unlock row, no save prompt. Same site as the matcher
                    // sees: the verified domain, else the app (never a
                    // browser's own package).
                    val domain = OriginTrust.trustedDomain(
                        this, packageName, form.domain.ifEmpty { extractDomain(structure) }
                    )
                    val site = domain.ifEmpty {
                        AutofillMatchTarget.packageFor(
                            domain,
                            packageName,
                            AutofillMatchTarget.isBrowserPackage(this, packageName),
                        )
                    }
                    if (AutofillSitePolicy.isBlocked(site, blockedSites(this))) {
                        return@execute reply.send(null, FillOutcome.BLOCKED_SITE)
                    }

                    // The user is filling a credential form in another app: an
                    // autofill flow is live. [AutofillSession] opens its window
                    // from here, refreshed by every further request, so a short
                    // auto-lock cannot land between step one and step two of the
                    // login the user is inside.
                    AutofillSession.noteAutofillActivity()

                    if (Log.isLoggable(TAG, Log.DEBUG)) {
                        val inline = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                            request.inlineSuggestionsRequest != null
                        Log.d(
                            TAG,
                            "onFillRequest: pkg=$packageName, kind=${form.formKind}, " +
                                "fields=${form.fillableIds.size}, inlineReq=$inline, " +
                                "compat=${AutofillSession.isCompatMode}"
                        )
                    }
                    handleFill(request, form, reply)
                } catch (e: StackOverflowError) {
                    reply.send(null, FillOutcome.TOO_DEEP)
                } catch (e: Throwable) {
                    Log.e(TAG, "handleFill failed: ${e.javaClass.simpleName}", e)
                    reply.send(null, FillOutcome.ERROR)
                } finally {
                    inFlightFills--
                    // Whatever happened above, the request is answered.
                    if (!reply.isAnswered) reply.send(null, FillOutcome.ERROR)
                }
            }
        } catch (e: java.util.concurrent.RejectedExecutionException) {
            // The service is being torn down; a fresh instance will get its own
            // request. Answer this one instead of throwing into the binder call.
            reply.send(null, FillOutcome.SHUTTING_DOWN)
        }
    }

    /** Save requests are handled off the binder thread by [AutofillSaveCoordinator]. */
    private val saveCoordinator by lazy { AutofillSaveCoordinator(this) }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        val reply = SaveReply(callback)
        // The save walks every screen of the flow; like a fill, that is worker
        // work. It has its own thread so a fill waiting on the engine never
        // holds a save back.
        try {
            saveExecutor.execute {
                try {
                    saveCoordinator.handleSave(request, reply)
                } catch (e: StackOverflowError) {
                    Log.w(TAG, "save: tree too deep")
                    reply.onSuccess()
                } catch (e: Throwable) {
                    Log.e(TAG, "save failed: ${e.javaClass.simpleName}", e)
                    reply.onSuccess()
                }
            }
        } catch (e: java.util.concurrent.RejectedExecutionException) {
            reply.onSuccess()
        }
    }

    // ── Service lifecycle ───────────────────────────────────────────────────
    //
    // The framework unbinds and destroys this service whenever it decides the
    // session is over — in a Chromium browser that happens *during* a fill
    // request, because the renderer re-parses the form on every focus change
    // and the framework tears the old session down while the new one starts.
    // Log the transitions so that race is visible in logcat instead of only
    // through its symptoms.

    override fun onUnbind(intent: Intent?): Boolean {
        Log.i(TAG, "onUnbind: executorShutdown=${executor.isShutdown}")
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        // `shutdown()` and not `shutdownNow()`: the latter interrupts the
        // worker mid-`fillForPackage`, and an interrupted bridge query returns
        // null — which the fill path reads as "the vault has no match for this
        // site", so the user gets a response with zero logins and has to
        // refocus the field to see their entries.  A fill that is already in
        // flight has a few hundred milliseconds of work left at most, and its
        // `FillCallback` is a binder proxy that stays valid after this service
        // is destroyed, so letting it finish actually delivers the response
        // that would otherwise be dropped.
        Log.i(
            TAG,
            "onDestroy: executor.shutdown() (in-flight fills=$inFlightFills keep running)"
        )
        executor.shutdown()
        saveExecutor.shutdown()
        super.onDestroy()
    }

    /**
     * Serve a parsed form: unlock, or build the real response.
     *
     * The whole [ParsedForm] is carried rather than a username/password pair
     * because a payment or address form has neither, and the two decisions made
     * here both need the kind:
     *
     *  - the *authentication* row needs the ids of the fields the user is
     *    trying to fill, which are the form's own fields for every kind;
     *  - the *SaveInfo* attached to that row must describe the same kind, or a
     *    card form would be offered a "save password" prompt for its card
     *    number.
     */
    private fun handleFill(
        fillRequest: FillRequest,
        form: ParsedForm,
        callback: FillReply
    ) {
        // A cold process cannot hold an unlocked vault — its Dart isolate and
        // Rust state were just created — so there is no value in waiting the
        // full engine warm-up (3.5s) for an answer that is always "unlock".
        // The IME draws skeleton chips for the whole wait, which is what the
        // user sees as greyed-out suggestions.  The engine is cached and keeps
        // warming in the background, so the unlock this row leads to finds it
        // ready.  A warm engine answers `isUnlocked` in single-digit ms, well
        // inside this budget.
        val engine = obtainEngine(this, FILL_ENGINE_WAIT_MS)
        if (engine == null) {
            // The bridge has not come up yet.  That only happens on a process
            // that was just created, which by construction cannot hold an
            // unlocked vault, so the unlock row is not a guess — it is the
            // answer.  The engine is cached and warming in the background, so
            // the unlock this row leads to finds it ready.
            if (callback.isCanceled) return callback.send(null, FillOutcome.CANCELED)
            respondUnlock(fillRequest, callback, form, FillOutcome.COLD_START)
            return
        }
        if (callback.isCanceled) return callback.send(null, FillOutcome.CANCELED)

        val unlocked = queryBridge(engine, "isUnlocked", null) as? Boolean ?: false
        if (callback.isCanceled) return callback.send(null, FillOutcome.CANCELED)
        if (!unlocked) {
            respondUnlock(fillRequest, callback, form, FillOutcome.UNLOCK)
            return
        }

        val inlineReq = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) fillRequest.inlineSuggestionsRequest else null
        val structure = fillRequest.fillContexts.last().structure
        val response = buildFillResponseForStructure(
            this, structure, inlineReq, engine, isCompatMode(fillRequest)
        )
        callback.onSuccess(response)
    }

    /**
     * The locked-state row as an *authentication dataset*.
     *
     * A response-level `setAuthentication` gets no dataset adapter in
     * `FillUi`, and `setFilterText` hides such a UI on the first non-empty
     * text reported for any tracked view — which a browser reports for its
     * omnibox ~40ms after the row appears, as the redirect rewrites the URL
     * bar. An auth dataset is adapter-backed and carries the match-any
     * filter, so the row follows the same filter path as the record rows;
     * its own presentation shows before the tap, and the unlocked
     * `FillResponse` replaces it afterwards. Bitwarden ships its locked
     * rows the same way. Tapping it starts [AutofillAuthActivity], which
     * returns that response through
     * `AutofillManager.EXTRA_AUTHENTICATION_RESULT` — the same
     * result contract as the response-level path, which
     * `Session.setAuthenticationResultLocked` accepts either way.
     */
    private fun buildUnlockDataset(
        presentation: RemoteViews,
        sender: IntentSender,
        ids: Array<AutofillId>
    ): Dataset {
        val builder = Dataset.Builder(presentation).setAuthentication(sender)
        for (id in ids) {
            // The field ids make the row eligible for the focused field. The
            // empty values are placeholders: the FillResponse the unlock
            // activity returns replaces this dataset outright.
            builder.setValue(id, AutofillValue.forText(""), MATCH_ANY_TEXT)
        }
        return builder.build()
    }

    /**
     * Return a fill response with no credentials but an "Unlock NexxPass"
     * authentication row, plus SaveInfo so a submitted form can still be
     * captured.
     *
     * The row is offered for every form kind: a "forgot password" email box, a
     * checkout address and a card number are all worth filling once the vault
     * is open. SaveInfo is per-kind for the same reason — see [handleFill] —
     * and follows the same two rules everywhere: nothing is attached in
     * compatibility mode, because the framework hands over obfuscated values.
     */
    private fun respondUnlock(
        fillRequest: FillRequest,
        callback: FillReply,
        form: ParsedForm,
        outcome: FillOutcome,
    ) {
        try {
            val ids = form.fillableIds.distinct().toTypedArray()
            if (ids.isEmpty()) {
                callback.send(null, FillOutcome.NO_FIELDS)
                return
            }

            val presentation = RemoteViews(packageName, R.layout.autofill_unlock_item).apply {
                setTextViewText(R.id.autofill_unlock_title, "NexxPass")
                setTextViewText(R.id.autofill_unlock_subtitle, "Unlock to fill")
            }
            // Do not set FLAG_ACTIVITY_NEW_TASK: the AutofillManager starts this
            // with startIntentSenderForResult and must receive EXTRA_AUTHENTICATION_RESULT.
            val token = AutofillLaunchGuard.issue()
            val authIntent = Intent(this, AutofillAuthActivity::class.java).apply {
                action = ACTION_UNLOCK_FOR_AUTOFILL
                putExtra(AutofillLaunchGuard.EXTRA_TOKEN, token)
            }
            val flags = authenticatingPendingIntentFlags()
            val sender = PendingIntent.getActivity(this, token.hashCode(), authIntent, flags).intentSender

            val responseBuilder = FillResponse.Builder()
            var inlineAttached = false

            // The dropdown row is an *authentication dataset* rather than a
            // response-level `setAuthentication` — the difference decides
            // whether it survives a browser's mid-session omnibox rewrite (see
            // [buildUnlockDataset]). The one exception is the inline chip
            // below: only response-level auth can carry it, and chips live
            // inside the IME where another view's text changes never reach
            // them, so that path is not exposed to the race.
            val unlockDataset = buildUnlockDataset(presentation, sender, ids)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val inlineRequest = fillRequest.inlineSuggestionsRequest
                // Same rule as the record paths: a browser in compatibility
                // mode gets the unlock row as a dropdown entry, not a chip in
                // the keyboard strip (see [useInlineSuggestions]).
                val inlineSpec = if (useInlineSuggestions(this, AutofillSession.isCompatMode)) {
                    inlineRequest?.inlinePresentationSpecs?.firstOrNull()
                } else null
                if (inlineSpec != null) {
                    val inlineToken = AutofillLaunchGuard.issue()
                    val inlineIntent = Intent(this, AutofillAuthActivity::class.java).apply {
                        action = ACTION_UNLOCK_FOR_AUTOFILL
                        putExtra(AutofillLaunchGuard.EXTRA_TOKEN, inlineToken)
                    }
                    val unlockPendingIntent = PendingIntent.getActivity(
                        this,
                        inlineToken.hashCode(),
                        inlineIntent,
                        flags
                    )
                    val inlinePresentation = buildInlinePresentation(
                        this,
                        inlineSpec,
                        "NexxPass",
                        "Unlock to fill",
                        unlockPendingIntent
                    )
                    if (inlinePresentation != null) {
                        responseBuilder.setAuthentication(ids, sender, presentation, inlinePresentation)
                        inlineAttached = true
                    } else {
                        responseBuilder.addDataset(unlockDataset)
                    }
                } else {
                    responseBuilder.addDataset(unlockDataset)
                }
            } else {
                responseBuilder.addDataset(unlockDataset)
            }

            // Declaring the rest of the screen ignored (mirroring the record
            // paths, and Bitwarden) stops the framework from reacting to value
            // changes on views this form does not use — above all the browser
            // omnibox, whose mid-session URL rewrite would otherwise hide this
            // row the moment it appears.
            if (form.ignoredIds.isNotEmpty()) {
                responseBuilder.setIgnoredIds(*form.ignoredIds.toTypedArray())
            }

            // SaveInfo describes the kind of record this form submits, so the
            // prompt the framework raises after unlock is the matching one.
            val unlockComponent = fillRequest.fillContexts.lastOrNull()?.structure?.activityComponent
            val unlockPkg = unlockComponent?.packageName ?: ""
            val unlockClass = unlockComponent?.className
            val saveInfoAttached = if (!saveOffersEnabled(this) || AutofillSkipList.shouldSkipSave(
                    unlockPkg,
                    unlockClass,
                    form.formKind,
                    excludedPackages(this)
                )
            ) {
                false
            } else {
                when (form) {
                    is ParsedForm.Login -> attachSaveInfo(
                        responseBuilder,
                        form.parsed.usernameIds,
                        form.parsed.passwordIds,
                        AutofillSession.isCompatMode,
                    )
                    is ParsedForm.Card ->
                        attachCardSaveInfo(responseBuilder, form.parsed, AutofillSession.isCompatMode)
                    is ParsedForm.Identity ->
                        attachIdentitySaveInfo(responseBuilder, form.parsed, AutofillSession.isCompatMode)
                }
            }

            // Locked state: exactly one "Unlock NexxPass" entry — a chip in
            // the keyboard strip for apps, a dropdown row for browsers.
            Log.i(
                TAG,
                "respondUnlock: kind=${form.formKind}, authIds=${ids.size}, saveInfo=$saveInfoAttached, " +
                    "inlineRequested=${fillRequest.inlineSuggestionsRequest != null}, inlineAttached=$inlineAttached"
            )

            callback.send(responseBuilder.build(), outcome)
        } catch (e: Exception) {
            Log.e(TAG, "respondUnlock exception: ${e.javaClass.simpleName}", e)
            callback.send(null, FillOutcome.ERROR)
        }
    }
}
