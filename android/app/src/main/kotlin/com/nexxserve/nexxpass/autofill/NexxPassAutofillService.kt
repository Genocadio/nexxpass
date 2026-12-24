package com.nexxserve.nexxpass.autofill

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.content.SharedPreferences
import android.graphics.drawable.Icon
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.InlinePresentation
import android.service.autofill.SaveCallback
import android.service.autofill.SaveInfo
import android.service.autofill.SaveRequest
import android.util.Log
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.view.inputmethod.InlineSuggestionsRequest
import android.widget.RemoteViews
import android.widget.inline.InlinePresentationSpec
import androidx.annotation.RequiresApi
import androidx.autofill.inline.v1.InlineSuggestionUi
import com.nexxserve.nexxpass.MainActivity
import com.nexxserve.nexxpass.R
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import java.util.regex.Pattern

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
        const val BRIDGE_CHANNEL = "com.nexxserve.nexxpass/autofill"
        const val ENGINE_ID = "com.nexxserve.nexxpass.autofill_engine"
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

        /** `recordType` value the bridge reports for a card record. */
        private const val CARD_RECORD_TYPE = "card"

        /** `recordType` value the bridge reports for a login record. */
        private const val LOGIN_RECORD_TYPE = "login"

        /** `recordType` / `formKind` value for a personal-details record. */
        private const val IDENTITY_RECORD_TYPE = "identity"

        /**
         * Length of passwords offered by the "Generate password" row.
         *
         * A single shared value for both the bridge (Rust generator) and the
         * in-process fallback, so a suggested password looks the same however
         * it was produced.
         */
        private const val GENERATED_PASSWORD_LENGTH = 20

        /**
         * Regex attached to every dataset field so the framework's text filter
         * can never empty the list.
         *
         * `FillUi` re-filters the dropdown whenever *any* tracked view's text
         * changes and hides it once no dataset matches ("No dataset matches
         * filter..."). A browser's omnibox is such a view, and its URL is
         * rewritten mid-session by redirects — text like "github.com/login"
         * that no credential value is a prefix of. A service-set regex is the
         * only lever the framework offers against that branch (Bitwarden
         * leaves its rows unfiltered for the same reason); the *other* branch,
         * the framework's three-character input cap, has no service-side
         * escape at all — it is why a browser's underfield dropdown can still
         * be hidden by a late omnibox rewrite, and why the keyboard's inline
         * chips (re-filtered only on the focused field) are the stable
         * surface in browsers.
         */
        private val MATCH_ANY_TEXT: Pattern = Pattern.compile(".*")

        const val PREF_FILE = "nexxpass_autofill"
        const val PREF_FILL_ENABLED = "fill_enabled"

        /** Whether forms carry SaveInfo, so the OS offers to save what was typed. */
        const val PREF_SAVE_ENABLED = "save_enabled"

        fun saveOffersEnabled(context: Context): Boolean =
            context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
                .getBoolean(PREF_SAVE_ENABLED, true)

        /**
         * Where suggestions appear: `true` = the keyboard's inline suggestion
         * strip (Android 11+ `InlinePresentation`), `false` = only the
         * dropdown below the form field. Written by the Settings screen;
         * read here at fill time.
         */
        const val PREF_INLINE_SUGGESTIONS = "inline_suggestions"

        /**
         * User-managed set of Android package names excluded from both
         * autofill suggestions and save prompts.
         */
        const val PREF_EXCLUDED_PACKAGES = "excluded_packages"

        fun excludedPackages(context: Context): Set<String> =
            context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
                .getStringSet(PREF_EXCLUDED_PACKAGES, emptySet())
                ?.mapNotNull { AutofillSkipList.normalizePackageName(it) }
                ?.toSet()
                ?: emptySet()

        /**
         * Whether inline (keyboard) suggestions are allowed, read straight
         * from prefs because the fill-response builders are static helpers
         * with no service instance to ask. With the dropdown-only style no
         * inline spec is attached, so every dataset falls back to its plain
         * dropdown presentation.
         */
        private fun inlineSuggestionsEnabled(context: Context): Boolean =
            context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
                .getBoolean(PREF_INLINE_SUGGESTIONS, true)

        /**
         * Whether a given request may carry inline (keyboard-strip) chips.
         *
         * Two reasons to say no: the user turned chips off
         * ([inlineSuggestionsEnabled]), or the request comes from a browser in
         * compatibility mode — and the browser case is not cosmetic.
         *
         * Dropping chips into the IME strip changes the keyboard's layout;
         * Chromium answers that by rewriting what its omnibox displays (full
         * URL → bare domain), and the framework treats *any* text change in a
         * compat-mode "url bar" as proof the page changed under the user. It
         * then finishes the whole session (AOSP `Session.java`: "Finishing
         * session because URL bar changed") roughly 50ms after the request,
         * tearing down every suggestion it just accepted. The user sees chips
         * flash and vanish, or never see them at all, until they refocus the
         * field — which settles the omnibox, so the *next* session survives.
         *
         * A dropdown is a separate window floating over the page: it leaves
         * the IME's layout alone, the omnibox never reacts, and the session
         * survives. Verified on Brave (github.com/login): inline chips were
         * killed 3/3 times, the dropdown rendered 3/3 times.
         */
        private fun useInlineSuggestions(context: Context, isCompatMode: Boolean): Boolean =
            !isCompatMode && inlineSuggestionsEnabled(context)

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
        private const val FILL_ENGINE_WAIT_MS = 600L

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
            // The app's own engine is fully initialised before it is cached.
            FlutterEngineCache.getInstance()[ENGINE_ID]?.let {
                Log.d(TAG, "obtainEngine: cached main engine; waiting for bridge")
                if (awaitBridgeReady(it, readyTimeoutMs)) return it
                Log.w(TAG, "obtainEngine: cached bridge not ready; warming fallback")
            }

            val engine = sharedBackgroundEngine
                ?: createAndCacheBackgroundEngine(context)
                ?: return null

            scheduleIdleTimeout()

            if (awaitBridgeReady(engine, readyTimeoutMs)) return engine
            Log.w(TAG, "obtainEngine: bridge not ready within ${readyTimeoutMs}ms")
            return null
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

        /**
         * Build an unlocked FillResponse given an AssistStructure and unlocked FlutterEngine.
         * Used by both standard fill and post-biometric unlock in AutofillAuthActivity.
         *
         * The response always contains a "Search NexxPass" dataset: when no
         * record matches, when the match list was capped, or when the user
         * simply wants a different login, the popup must still offer a way into
         * the vault. Bitwarden ("My vault") and 1Password ("Open 1Password")
         * behave the same way.
         */
        fun buildFillResponseForStructure(
            context: Context,
            structure: AssistStructure,
            inlineRequest: InlineSuggestionsRequest?,
            engine: FlutterEngine,
            isCompatMode: Boolean = false
        ): FillResponse? {
            val packageName = structure.activityComponent?.packageName ?: ""
            if (packageName.isEmpty() || packageName == context.applicationContext.packageName) {
                return null
            }

            // A payment form, a sign-in form and an address form are never
            // offered each other's records: one screen yields one kind of
            // suggestion. The card number anchors the payment form and the
            // password anchors the sign-in form, so a screen holding an account
            // form, an address form and a payment form resolves to the payment
            // form and the rest of the page is declared unfillable.
            val form = parseForm(structure) ?: return null
            when (form) {
                is ParsedForm.Card -> return buildCardFillResponseForStructure(
                    context, structure, inlineRequest, engine, form.parsed, isCompatMode
                )
                is ParsedForm.Identity -> return buildIdentityFillResponseForStructure(
                    context, structure, inlineRequest, engine, form.parsed, isCompatMode
                )
                is ParsedForm.Login -> Unit
            }
            val login = (form as ParsedForm.Login).parsed
            val distinctUsernames = login.usernameIds
            val distinctPasswords = login.passwordIds
            val fillableIds = (distinctUsernames + distinctPasswords).distinct()
            if (fillableIds.isEmpty()) return null

            // Only a verified browser, or an app the site itself names, may say
            // which site this is (see [OriginTrust]); anyone else is matched by
            // package alone.
            val domain = OriginTrust.trustedDomain(
                context, packageName, login.domain.ifEmpty { extractDomain(structure) }
            )
            // An https login is never offered on the plain-http version of
            // its site (API 28+ reports the scheme; older devices say "").
            val scheme = if (domain.isNotEmpty()) findWebScheme(structure) else ""
            // Web identity is the domain alone: a credential captured through
            // any app (browsers change) must still fill here, and an app's own
            // credential must only ever be offered when the request has no
            // domain. See [AutofillMatchTarget].
            // An app goes to the matcher with its certificates, so a login
            // pinned to the real app is never offered to a look-alike.
            val matchTarget = AutofillMatchTarget.appFacet(
                context,
                AutofillMatchTarget.packageFor(
                    domain,
                    packageName,
                    AutofillMatchTarget.isBrowserPackage(context, packageName)
                ),
            )
            val raw = queryBridge(
                engine,
                "fillForPackage",
                mapOf<String, Any?>("domain" to domain, "package" to matchTarget, "scheme" to scheme)
            )

            // Rust returns best-match-first: exact host, then subdomain, then
            // registrable domain, then title/notes heuristics. Before the cap
            // runs, the screen itself gets a vote: a record the structure
            // already names — a prefilled identifier, or the email a first
            // step displayed as text above this form — is the credential in
            // use and goes first, then the record last used on this domain.
            // See [AutofillRanking]; the cap stays at three rows either way.
            val siteEvidence = identifierValuesIn(structure, login.usernameIds) +
                staticAccountTexts(structure)
            val ranked = AutofillRanking.rank(
                records = decodeRecords(raw),
                siteEvidence = siteEvidence,
                recentUuid = AutofillRecencyStore.lastUsedUuid(context, domain),
            )
            ranked.matchedUuid?.let { AutofillRecencyStore.noteUsed(context, domain, it) }
            val records = ranked.records.take(AutofillDatasetLimits.MAX_DROPDOWN_DATASETS)
            if (Log.isLoggable(TAG, Log.DEBUG)) {
                Log.d(
                    TAG,
                    "buildFillResponseForStructure: pkg=$packageName, domain=$domain, " +
                        "records=${records.size}, evidence=${siteEvidence.size}, " +
                        "matched=${ranked.matchedUuid != null}, compat=$isCompatMode"
                )
            }

            val responseBuilder = FillResponse.Builder()

            // One inline suggestion spec per record, with the *last* spec
            // reserved for the vault-search row. When the IME offers fewer
            // specs than there are records, the surplus records still appear
            // in the dropdown — they just do not get a keyboard chip.
            // Inline (keyboard) suggestions are a user preference: with the
            // dropdown-only style this is null, so every dataset below keeps
            // its plain dropdown presentation.
            val specs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                useInlineSuggestions(context, isCompatMode)
            ) {
                inlineRequest?.inlinePresentationSpecs
            } else null
            // Reserve the last spec for the search row, and the one before it
            // for the generate row when it is present; records take the rest,
            // up to the inline cap.
            val reservedSpecs = 1 + if (records.isEmpty() && distinctPasswords.isNotEmpty()) 1 else 0
            val recordSpecCount = AutofillDatasetLimits.inlineSpecCount(
                specs?.size ?: 0,
                hasReservedExtra = reservedSpecs == 2
            )

            // Nothing is decrypted here: each row is bound to its record and
            // decrypted only when picked (see [AutofillPickActivity]).
            var specIndex = 0
            for (record in records) {
                val spec = if (specIndex < recordSpecCount) specs!![specIndex++] else null
                val uuid = record["uuid"] as? String ?: continue
                val sender = AutofillPickActivity.pickSender(
                    context,
                    AutofillPickGuard.Pick(
                        kind = AutofillPickGuard.KIND_LOGIN,
                        uuid = uuid,
                        title = record["title"] as? String ?: "",
                        username = record["username"] as? String ?: "",
                        domain = domain,
                        packageName = packageName,
                    ),
                )
                buildDataset(
                    context,
                    spec,
                    engine,
                    record,
                    distinctUsernames,
                    distinctPasswords,
                    pickSender = sender,
                )?.let { responseBuilder.addDataset(it) }
            }

            val searchSpec = if (!specs.isNullOrEmpty()) specs.last() else null
            buildSearchDataset(
                context, searchSpec, domain, fillableIds, sourcePackage = packageName
            )?.let {
                responseBuilder.addDataset(it)
            }
            Log.i(TAG, "buildFillResponseForStructure: inlineSpecs=${specs?.size ?: 0}, searchInline=${searchSpec != null}")

            // Nothing in the vault matched this form: the screen is most
            // likely a signup or a change-password page, so besides the
            // search row above offer a freshly generated strong password.
            // Never shown alongside matches — on a plain login form the
            // saved credentials are the right answer.
            val offerGenerate = records.isEmpty() && distinctPasswords.isNotEmpty()
            if (offerGenerate) {
                val generateSpec = specs?.getOrNull(specs.size - 2)
                buildGenerateDataset(context, generateSpec, engine, distinctPasswords)?.let {
                    responseBuilder.addDataset(it)
                }
            }

            // Fields outside the selected form (a second login form, a signup
            // form, an OTP box) are declared unfillable for this request so no
            // dataset can ever target them.
            if (login.ignoredIds.isNotEmpty()) {
                responseBuilder.setIgnoredIds(*login.ignoredIds.toTypedArray())
            }

            if (saveOffersEnabled(context) && !AutofillSkipList.shouldSkipSave(
                    packageName,
                    structure.activityComponent?.className,
                    LOGIN_RECORD_TYPE,
                    excludedPackages(context)
                )
            ) {
                attachSaveInfo(responseBuilder, distinctUsernames, distinctPasswords, isCompatMode)
            }

            return responseBuilder.build()
        }

        /**
         * Build a single dataset (username + password values) for a record.
         *
         * [inlineSpec] is the one keyboard suggestion slot this dataset may
         * use, or `null` to make it a dropdown-only entry.
         */
        fun buildDataset(
            context: Context,
            inlineSpec: InlinePresentationSpec?,
            engine: FlutterEngine,
            record: Map<String, Any?>,
            usernameIds: List<AutofillId>,
            passwordIds: List<AutofillId>,
            prefetchedPassword: String? = null,
            pickSender: IntentSender? = null,
        ): Dataset? {
            val uuid = record["uuid"] as? String ?: return null
            val username = record["username"] as? String ?: ""
            val title = record["title"] as? String ?: ""
            // The record title is often the captured URL (for example
            // accounts.google.com), while the username is the identity the
            // user needs to distinguish between multiple accounts on that
            // site. Put the identity first in both dropdown and keyboard UI.
            val displayTitle = username.ifEmpty { title.ifEmpty { "NexxPass" } }
            val displaySubtitle = if (username.isNotEmpty()) {
                title.takeIf { it.isNotEmpty() && it != username } ?: "Saved login"
            } else {
                "Saved login"
            }

            val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
                setTextViewText(R.id.autofill_title, displayTitle)
                setTextViewText(R.id.autofill_subtitle, displaySubtitle)
            }

            val inlinePresentation = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
                val attributionPendingIntent = PendingIntent.getActivity(
                    context,
                    uuid.hashCode(),
                    Intent(context, MainActivity::class.java),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
                // On the keyboard inline strip, show only the username/identity when
                // present — no need to repeat the matched website name/URL.
                val inlineSubtitle = if (username.isNotEmpty()) "" else "Saved login"
                buildInlinePresentation(context, inlineSpec, displayTitle, inlineSubtitle, attributionPendingIntent)
            } else null

            val builder = Dataset.Builder(presentation)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlinePresentation != null) {
                builder.setInlinePresentation(inlinePresentation)
            }

            // `inline=true` is what puts this record in the keyboard's suggestion
            // strip instead of the dropdown under the field.  Paired with Gboard's
            // own `InlineSuggestionRenderService: measuredSize=...` lines it proves
            // the chip was both offered and rendered.
            //
            // The record's title is deliberately not logged: it is vault content,
            // not a field count, and logcat is readable by any app holding the
            // READ_LOGS-adjacent diagnostics permission on older releases.
            Log.i(
                TAG,
                "buildDataset: inline=${inlinePresentation != null}, " +
                    "userFields=${usernameIds.size}, pwFields=${passwordIds.size}"
            )

            if (pickSender != null) {
                // A pick row: placeholders now, the real values once picked.
                setPickPlaceholders(builder, usernameIds + passwordIds, pickSender)
                return builder.build()
            }

            for (id in usernameIds) {
                builder.setValue(id, AutofillValue.forText(username), MATCH_ANY_TEXT)
            }

            if (passwordIds.isNotEmpty()) {
                val password = prefetchedPassword ?: fetchPassword(engine, uuid)
                Log.i(TAG, "buildDataset: hasPw=${password.isNotEmpty()}, pwFieldsCount=${passwordIds.size}")
                if (password.isNotEmpty()) {
                    for (id in passwordIds) {
                        builder.setValue(id, AutofillValue.forText(password), MATCH_ANY_TEXT)
                    }
                }
            }

            return builder.build()
        }

        /**
         * Build a FillResponse for a card form.
         *
         * The card mirror of [buildFillResponseForStructure], with two
         * differences that are not incidental:
         *
         *  - `formKind` is `"card"`, so the vault returns cards and only cards;
         *    a login record is never decrypted for a payment form.
         *  - no "Generate password" row: a generated string is not a card
         *    number, and offering it on a payment form invites a failed order.
         */
        private fun buildCardFillResponseForStructure(
            context: Context,
            structure: AssistStructure,
            inlineRequest: InlineSuggestionsRequest?,
            engine: FlutterEngine,
            card: ParsedCard,
            isCompatMode: Boolean
        ): FillResponse? {
            val packageName = structure.activityComponent?.packageName ?: ""
            val fillableIds = card.fillableIds
            if (fillableIds.isEmpty()) return null

            val domain = OriginTrust.trustedDomain(
                context, packageName, card.domain.ifEmpty { extractDomain(structure) }
            )
            // An app goes to the matcher with its certificates, so a login
            // pinned to the real app is never offered to a look-alike.
            val matchTarget = AutofillMatchTarget.appFacet(
                context,
                AutofillMatchTarget.packageFor(
                    domain,
                    packageName,
                    AutofillMatchTarget.isBrowserPackage(context, packageName)
                ),
            )
            val raw = queryBridge(
                engine,
                "fillForPackage",
                mapOf<String, Any?>(
                    "domain" to domain,
                    "package" to matchTarget,
                    "formKind" to "card"
                )
            )

            // Belt and braces: the vault already filters by form kind, but a
            // login record must never reach a dataset builder here even if a
            // future bridge drops that argument.
            val records = decodeRecords(raw)
                .filter { it["recordType"] == CARD_RECORD_TYPE }
                .take(AutofillDatasetLimits.MAX_DROPDOWN_DATASETS)
            if (Log.isLoggable(TAG, Log.DEBUG)) {
                Log.d(
                    TAG,
                    "buildCardFillResponseForStructure: pkg=$packageName, domain=$domain, " +
                        "cards=${records.size}, compat=$isCompatMode"
                )
            }

            val responseBuilder = FillResponse.Builder()
            // Inline (keyboard) suggestions are a user preference: with the
            // dropdown-only style this is null, so every dataset below keeps
            // its plain dropdown presentation.
            val specs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                useInlineSuggestions(context, isCompatMode)
            ) {
                inlineRequest?.inlinePresentationSpecs
            } else null
            val searchSpec = if (!specs.isNullOrEmpty()) specs.last() else null
            val recordSpecCount = AutofillDatasetLimits.inlineSpecCount(specs?.size ?: 0)

            var specIndex = 0
            for (record in records) {
                val spec = if (specIndex < recordSpecCount) specs!![specIndex++] else null
                val uuid = record["uuid"] as? String ?: continue
                val sender = AutofillPickActivity.pickSender(
                    context,
                    AutofillPickGuard.Pick(
                        kind = AutofillPickGuard.KIND_CARD,
                        uuid = uuid,
                        title = record["title"] as? String ?: "",
                        cardBrand = record["cardBrand"] as? String ?: "",
                        domain = domain,
                        packageName = packageName,
                    ),
                )
                buildCardDataset(
                    context,
                    spec,
                    engine,
                    record,
                    card,
                    pickSender = sender,
                )?.let {
                    responseBuilder.addDataset(it)
                }
            }

            buildSearchDataset(
                context, searchSpec, domain, fillableIds, "card", sourcePackage = packageName
            )?.let {
                responseBuilder.addDataset(it)
            }

            if (card.ignoredIds.isNotEmpty()) {
                responseBuilder.setIgnoredIds(*card.ignoredIds.toTypedArray())
            }

            if (saveOffersEnabled(context) && !AutofillSkipList.shouldSkipSave(
                    packageName,
                    structure.activityComponent?.className,
                    CARD_RECORD_TYPE,
                    excludedPackages(context)
                )
            ) {
                attachCardSaveInfo(responseBuilder, card, isCompatMode)
            }

            return responseBuilder.build()
        }

        /**
         * Build a FillResponse for an identity form.
         *
         * The identity mirror of [buildCardFillResponseForStructure], with one
         * deliberate difference: **no "Generate password" row**, and no card
         * row. A generated string is not a postal code, and offering a saved
         * card's number on a shipping form invites a failed order.
         */
        private fun buildIdentityFillResponseForStructure(
            context: Context,
            structure: AssistStructure,
            inlineRequest: InlineSuggestionsRequest?,
            engine: FlutterEngine,
            identity: ParsedIdentity,
            isCompatMode: Boolean
        ): FillResponse? {
            val packageName = structure.activityComponent?.packageName ?: ""
            val fillableIds = identity.fillableIds
            if (fillableIds.isEmpty()) return null

            val domain = OriginTrust.trustedDomain(
                context, packageName, identity.domain.ifEmpty { extractDomain(structure) }
            )
            // An app goes to the matcher with its certificates, so a login
            // pinned to the real app is never offered to a look-alike.
            val matchTarget = AutofillMatchTarget.appFacet(
                context,
                AutofillMatchTarget.packageFor(
                    domain,
                    packageName,
                    AutofillMatchTarget.isBrowserPackage(context, packageName)
                ),
            )
            val raw = queryBridge(
                engine,
                "fillForPackage",
                mapOf<String, Any?>(
                    "domain" to domain,
                    "package" to matchTarget,
                    "formKind" to IDENTITY_RECORD_TYPE
                )
            )

            // Belt and braces, as for cards: the vault already filters by form
            // kind, but a login or card record must never reach a dataset
            // builder here even if a future bridge drops that argument.
            val records = decodeRecords(raw)
                .filter { it["recordType"] == IDENTITY_RECORD_TYPE }
                .take(AutofillDatasetLimits.MAX_DROPDOWN_DATASETS)
            Log.i(
                TAG,
                "buildIdentityFillResponseForStructure: pkg=$packageName, domain=$domain, " +
                    "identities=${records.size}, compat=$isCompatMode"
            )

            val responseBuilder = FillResponse.Builder()
            // Inline (keyboard) suggestions are a user preference: with the
            // dropdown-only style this is null, so every dataset below keeps
            // its plain dropdown presentation.
            val specs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                useInlineSuggestions(context, isCompatMode)
            ) {
                inlineRequest?.inlinePresentationSpecs
            } else null
            val searchSpec = if (!specs.isNullOrEmpty()) specs.last() else null
            val recordSpecCount = AutofillDatasetLimits.inlineSpecCount(specs?.size ?: 0)

            var specIndex = 0
            for (record in records) {
                val spec = if (specIndex < recordSpecCount) {
                    specs!![specIndex++]
                } else {
                    null
                }
                val uuid = record["uuid"] as? String ?: continue
                val sender = AutofillPickActivity.pickSender(
                    context,
                    AutofillPickGuard.Pick(
                        kind = AutofillPickGuard.KIND_IDENTITY,
                        uuid = uuid,
                        title = record["title"] as? String ?: "",
                        domain = domain,
                        packageName = packageName,
                    ),
                )
                buildIdentityDataset(
                    context,
                    spec,
                    engine,
                    record,
                    identity,
                    pickSender = sender,
                )?.let {
                    responseBuilder.addDataset(it)
                }
            }

            buildSearchDataset(
                context, searchSpec, domain, fillableIds,
                IDENTITY_RECORD_TYPE, sourcePackage = packageName
            )
                ?.let { responseBuilder.addDataset(it) }

            if (identity.ignoredIds.isNotEmpty()) {
                responseBuilder.setIgnoredIds(*identity.ignoredIds.toTypedArray())
            }

            if (saveOffersEnabled(context) && !AutofillSkipList.shouldSkipSave(
                    packageName,
                    structure.activityComponent?.className,
                    IDENTITY_RECORD_TYPE,
                    excludedPackages(context)
                )
            ) {
                attachIdentitySaveInfo(responseBuilder, identity, isCompatMode)
            }

            return responseBuilder.build()
        }

        /**
         * Build one dataset holding a record's personal details, or `null`
         * when the record has nothing this form can use.
         *
         * Nothing is fetched until here: the vault returns display fields with
         * the match list, and the name, address and identifiers arrive only for
         * the record the user is about to fill.
         */
        fun buildIdentityDataset(
            context: Context,
            inlineSpec: InlinePresentationSpec?,
            engine: FlutterEngine,
            record: Map<String, Any?>,
            identity: ParsedIdentity,
            prefetchedSecrets: Map<String, String>? = null,
            pickSender: IntentSender? = null,
        ): Dataset? {
            val uuid = record["uuid"] as? String ?: return null
            val title = record["title"] as? String ?: ""

            val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
                setTextViewText(R.id.autofill_title, title.ifEmpty { "NexxPass" })
                setTextViewText(R.id.autofill_subtitle, "Personal details")
            }

            val inlinePresentation =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
                    val attributionPendingIntent = PendingIntent.getActivity(
                        context,
                        uuid.hashCode(),
                        Intent(context, MainActivity::class.java),
                        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                    )
                    buildInlinePresentation(
                        context, inlineSpec, title.ifEmpty { "NexxPass" }, "Personal details",
                        attributionPendingIntent
                    )
                } else null

            val builder = Dataset.Builder(presentation)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlinePresentation != null) {
                builder.setInlinePresentation(inlinePresentation)
            }

            if (pickSender != null) {
                setPickPlaceholders(builder, identity.targets.keys.toList(), pickSender)
                return builder.build()
            }

            val secrets = prefetchedSecrets ?: fetchIdentity(engine, uuid) ?: return null
            if (secrets.isEmpty()) {
                Log.w(TAG, "buildIdentityDataset: no identity values, dropping dataset")
                return null
            }

            var filled = 0
            for ((id, target) in identity.targets) {
                val value = identityValueFor(target, secrets) ?: continue
                builder.setValue(id, value, MATCH_ANY_TEXT)
                filled++
            }
            // Field *counts* only. A record's title, name, address and
            // identifiers are all vault content, so none of them reach the log.
            Log.i(
                TAG,
                "buildIdentityDataset: fields=$filled/${identity.targets.size}, " +
                    "inline=${inlinePresentation != null}"
            )
            return builder.build()
        }

        /**
         * The `AutofillValue` for one identity field, or `null` when the record
         * has nothing for it — an empty field is left for the user rather than
         * blanked, which is the difference between "I have no phone number
         * saved" and "I just erased the one you typed".
         */
        private fun identityValueFor(
            target: IdentityTarget,
            secrets: Map<String, String>
        ): AutofillValue? {
            val text = secrets[target.role.secretKey]?.takeIf { it.isNotBlank() } ?: return null
            // A country or state dropdown has to be filled by adapter index:
            // the framework drops a value the list does not contain.
            if (target.autofillType == android.view.View.AUTOFILL_TYPE_LIST) {
                val index = target.options.indexOfFirst { it.trim() == text }
                    .takeIf { it >= 0 }
                    ?: return null
                return AutofillValue.forList(index)
            }
            return AutofillValue.forText(text)
        }

        /** Decrypts one identity record through the bridge. */
        fun fetchIdentity(engine: FlutterEngine, uuid: String): Map<String, String>? {
            val raw = queryBridge(
                engine, "fillIdentity", mapOf<String, Any?>("uuid" to uuid), PASSWORD_TIMEOUT_MS
            )
            return decodeIdentityMap(raw)
        }

        private fun decodeIdentityMap(raw: Any?): Map<String, String>? {
            val map = raw as? Map<*, *> ?: return null
            return map.entries
                .mapNotNull { (key, value) ->
                    val text = value as? String ?: return@mapNotNull null
                    (key as? String)?.let { it to text }
                }
                .toMap()
        }

        /**
         * Build one dataset holding a card's fields, or `null` when the record
         * has no number to offer.
         *
         * Nothing is fetched until here: the vault returns display fields with
         * the match list, and the number, code and expiry arrive only for the
         * record the user is about to fill.
         */
        fun buildCardDataset(
            context: Context,
            inlineSpec: InlinePresentationSpec?,
            engine: FlutterEngine,
            record: Map<String, Any?>,
            card: ParsedCard,
            prefetchedSecrets: Map<String, Any?>? = null,
            pickSender: IntentSender? = null,
        ): Dataset? {
            val uuid = record["uuid"] as? String ?: return null
            val title = record["title"] as? String ?: ""
            val brand = record["cardBrand"] as? String ?: ""
            val displayTitle = title.ifEmpty { brand.ifEmpty { "NexxPass" } }
            val displaySubtitle = if (brand.isNotEmpty()) brand else "Saved card"

            val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
                setTextViewText(R.id.autofill_title, displayTitle)
                setTextViewText(R.id.autofill_subtitle, displaySubtitle)
            }

            val inlinePresentation =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
                    val attributionPendingIntent = PendingIntent.getActivity(
                        context,
                        uuid.hashCode(),
                        Intent(context, MainActivity::class.java),
                        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                    )
                    buildInlinePresentation(
                        context, inlineSpec, displayTitle, brand, attributionPendingIntent
                    )
                } else null

            val builder = Dataset.Builder(presentation)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlinePresentation != null) {
                builder.setInlinePresentation(inlinePresentation)
            }

            if (pickSender != null) {
                setPickPlaceholders(builder, card.targets.keys.toList(), pickSender)
                return builder.build()
            }

            val secrets = prefetchedSecrets ?: fetchCard(engine, uuid) ?: return null
            val number = secrets.digits("number")
            if (number.isEmpty()) {
                Log.w(TAG, "buildCardDataset: no card number, dropping dataset")
                return null
            }

            var filled = 0
            for ((id, target) in card.targets) {
                val value = cardValueFor(target, secrets, number) ?: continue
                builder.setValue(id, value, MATCH_ANY_TEXT)
                filled++
            }
            // Field *counts* only. A card's title, number, code and holder name
            // are all vault content, so none of them reach the log.
            Log.i(
                TAG,
                "buildCardDataset: fields=$filled/${card.targets.size}, " +
                    "inline=${inlinePresentation != null}"
            )
            return builder.build()
        }

        /**
         * The `AutofillValue` for one card field, or `null` when the record has
         * nothing for it — an empty card field is left for the user rather than
         * blanked.
         */
        private fun cardValueFor(
            target: CardTarget,
            secrets: Map<String, Any?>,
            number: String
        ): AutofillValue? {
            val text = when (target.role) {
                CardFieldClassifier.CardRole.NUMBER -> number
                // Spacing is how humans write a card number and a CVV; the
                // field is numeric and many apps reject anything else.
                CardFieldClassifier.CardRole.CODE -> secrets.digits("code")
                CardFieldClassifier.CardRole.CARDHOLDER -> secrets.text("cardholderName")
                CardFieldClassifier.CardRole.BRAND -> secrets.text("cardBrand")
                // One field, two values: MM + YY, the shape a single expiry
                // input wants.
                CardFieldClassifier.CardRole.EXPIRY_DATE -> {
                    val month = secrets.expiryMonth()
                    val year = secrets.expiryYear()
                    if (month == null || year == null) "" else
                        month.toString().padStart(2, '0') + year.toString().takeLast(2)
                }
                CardFieldClassifier.CardRole.EXPIRY_MONTH -> secrets.expiryMonth()?.toString().orEmpty()
                CardFieldClassifier.CardRole.EXPIRY_YEAR -> secrets.expiryYear()?.toString().orEmpty()
                CardFieldClassifier.CardRole.IGNORE -> ""
            }
            if (text.isEmpty()) return null

            // A dropdown has to be filled by adapter index: the framework drops
            // a value the list does not contain.
            if (target.autofillType == android.view.View.AUTOFILL_TYPE_LIST) {
                return listValueFor(target, text)
            }
            return AutofillValue.forText(text)
        }

        private fun listValueFor(target: CardTarget, text: String): AutofillValue? {
            val options = target.options
            if (options.isEmpty()) return null
            val index = when (target.role) {
                CardFieldClassifier.CardRole.EXPIRY_MONTH ->
                    CardFieldClassifier.monthListIndex(
                        text.toIntOrNull() ?: return null, options.size
                    )
                CardFieldClassifier.CardRole.EXPIRY_YEAR ->
                    CardFieldClassifier.yearListIndex(
                        text.toIntOrNull() ?: return null, options
                    )
                else -> options.indexOfFirst { it == text }.takeIf { it >= 0 }
            } ?: return null
            return AutofillValue.forList(index)
        }

        /** Decrypts one card record through the bridge. */
        @Suppress("UNCHECKED_CAST")
        fun fetchCard(engine: FlutterEngine, uuid: String): Map<String, Any?>? {
            val raw = queryBridge(
                engine, "fillCard", mapOf<String, Any?>("uuid" to uuid), PASSWORD_TIMEOUT_MS
            )
            val map = raw as? Map<*, *> ?: return null
            return map as Map<String, Any?>
        }

        private fun Map<String, Any?>.text(key: String): String = (this[key] as? String).orEmpty()

        /** Reads a secret, keeping only digits. */
        private fun Map<String, Any?>.digits(key: String): String =
            text(key).filter { it.isDigit() }

        private fun Map<String, Any?>.expiryMonth(): Int? = when (val raw = this["expiryMonth"]) {
            is Number -> raw.toInt()
            is String -> raw.trim().toIntOrNull()
            else -> null
        }

        private fun Map<String, Any?>.expiryYear(): Int? = when (val raw = this["expiryYear"]) {
            is Number -> raw.toInt()
            is String -> raw.trim().toIntOrNull()
            else -> null
        }

        /**
         * A dataset that opens the vault search instead of filling directly.
         *
         * Android cannot build datasets lazily: every candidate password is
         * decrypted before the user picks anything. This row carries only
         * placeholders and an authentication IntentSender; the real values are
         * returned by [AutofillSearchActivity] after the user chooses a record.
         * It is what a fill response shows when nothing matched, when the
         * match list was capped, or when the user wants a different login.
         */
        /**
         * A pick row's fields: empty placeholders with the match-any filter
         * (so the row stays listed while the person types, like every other
         * row) and the authentication that fills the real values. The
         * framework never commits a placeholder: tapping the row runs the
         * authentication, and a cancelled one fills nothing.
         */
        private fun setPickPlaceholders(
            builder: Dataset.Builder,
            ids: List<AutofillId>,
            sender: IntentSender,
        ) {
            for (id in ids.distinct()) {
                builder.setValue(id, AutofillValue.forText(""), MATCH_ANY_TEXT)
            }
            builder.setAuthentication(sender)
        }

        /**
         * The page's scheme ("https", "http"), or "" when unknown: Android
         * reports it from API 28 only. Never read below that (it crashed
         * API 26/27 devices, review P0-3).
         */
        fun findWebScheme(structure: AssistStructure): String {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return ""
            fun walk(node: AssistStructure.ViewNode): String? {
                if (!node.webDomain.isNullOrBlank()) {
                    node.webScheme?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }?.let { return it }
                }
                for (i in 0 until node.childCount) walk(node.getChildAt(i))?.let { return it }
                return null
            }
            for (i in 0 until structure.windowNodeCount) {
                walk(structure.getWindowNodeAt(i).rootViewNode)?.let { return it }
            }
            return ""
        }

        fun buildSearchDataset(
            context: Context,
            inlineSpec: InlinePresentationSpec?,
            domain: String,
            fillableIds: List<AutofillId>,
            formKind: String = "login",
            sourcePackage: String = ""
        ): Dataset? {
            if (fillableIds.isEmpty()) return null
            val noun = when (formKind) {
                "card" -> "card"
                "identity" -> "identity"
                else -> "login"
            }
            val subtitle = if (domain.isNotEmpty()) "Find a $noun for $domain" else "Find a saved $noun"
            val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
                setTextViewText(R.id.autofill_title, "Search NexxPass")
                setTextViewText(R.id.autofill_subtitle, subtitle)
            }

            // Dropdown (and inline) launches get one-time tokens of their own:
            // a launch consumes its token, so sharing one would break the
            // second entry point after a cancelled first attempt.
            val dropdownToken = AutofillLaunchGuard.issue()
            val dropdownSender = PendingIntent.getActivity(
                context,
                dropdownToken.hashCode(),
                searchIntent(context, dropdownToken, domain, formKind, sourcePackage),
                authenticatingPendingIntentFlags()
            ).intentSender

            val builder = Dataset.Builder(presentation).setAuthentication(dropdownSender)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
                val inlineToken = AutofillLaunchGuard.issue()
                val inlineSender = PendingIntent.getActivity(
                    context,
                    inlineToken.hashCode() + 1,
                    searchIntent(context, inlineToken, domain, formKind, sourcePackage),
                    authenticatingPendingIntentFlags()
                )
                // Deliberately shorter than the dropdown subtitle: a chip with
                // a long domain renders very wide, and the IME then requests
                // fewer suggestion slots — which would crowd the "Generate
                // password" row out of the keyboard strip.
                buildInlinePresentation(
                    context, inlineSpec, "Search NexxPass",
                    "Find a saved ${if (formKind == "identity") "identity" else if (formKind == "card") "card" else "login"}",
                    inlineSender
                )?.let { builder.setInlinePresentation(it) }
            }

            // Placeholders keep the framework satisfied; they are replaced by
            // the dataset [AutofillSearchActivity] returns once the user has
            // picked a record, and never committed if the activity is
            // cancelled (the framework cancels the fill in that case).
            for (id in fillableIds) {
                builder.setValue(id, AutofillValue.forText(""), MATCH_ANY_TEXT, presentation)
            }
            return builder.build()
        }

        private fun searchIntent(
            context: Context,
            token: String,
            domain: String,
            formKind: String = "login",
            sourcePackage: String = ""
        ): Intent =
            Intent(context, AutofillSearchActivity::class.java).apply {
                action = ACTION_SEARCH_AND_FILL
                putExtra(AutofillLaunchGuard.EXTRA_TOKEN, token)
                putExtra(EXTRA_SEARCH_DOMAIN, domain)
                putExtra(EXTRA_SEARCH_FORM_KIND, formKind)
                putExtra(EXTRA_SEARCH_PACKAGE, sourcePackage)
            }

        /**
         * A dataset that fills a freshly generated strong password.
         *
         * Offered only when no saved login matched the form (see
         * [buildFillResponseForStructure]) — the "I'm creating an account"
         * case. The value comes from the Rust generator (the same uniform-
         * distribution core the app's generator screen uses) through the
         * bridge; a `SecureRandom` fallback keeps the row alive when the
         * bridge is briefly busy, so the suggestion never flickers in and
         * out. No authentication: tapping it fills directly, exactly like a
         * suggested credential.
         */
        fun buildGenerateDataset(
            context: Context,
            inlineSpec: InlinePresentationSpec?,
            engine: FlutterEngine?,
            passwordIds: List<AutofillId>
        ): Dataset? {
            if (passwordIds.isEmpty()) return null
            val password = generatePassword(engine)
            if (password.isEmpty()) return null
            return try {
                val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
                    setTextViewText(R.id.autofill_title, "Generate password")
                    setTextViewText(R.id.autofill_subtitle, "Strong, unique password")
                }
                val builder = Dataset.Builder(presentation)

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
                    val attributionPendingIntent = PendingIntent.getActivity(
                        context,
                        "nexxpass-generate".hashCode(),
                        Intent(context, MainActivity::class.java),
                        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                    )
                    buildInlinePresentation(
                        context, inlineSpec, "Generate password", "NexxPass", attributionPendingIntent
                    )?.let { builder.setInlinePresentation(it) }
                }

                for (id in passwordIds) {
                    builder.setValue(id, AutofillValue.forText(password), MATCH_ANY_TEXT)
                }
                Log.i(TAG, "buildGenerateDataset: len=${password.length}, pwFields=${passwordIds.size}")
                builder.build()
            } catch (e: Exception) {
                Log.e(TAG, "buildGenerateDataset failed: ${e.message}", e)
                null
            }
        }

        /** A strong password for the generate row; never logged. */
        fun generatePassword(engine: FlutterEngine?): String {
            if (engine != null) {
                val raw = queryBridge(
                    engine,
                    "generatePassword",
                    mapOf<String, Any?>("length" to GENERATED_PASSWORD_LENGTH),
                    PASSWORD_TIMEOUT_MS
                )
                if (raw is String && raw.isNotEmpty()) return raw
            }
            return fallbackGeneratePassword()
        }

        /**
         * In-process fallback for [generatePassword]: alphanumeric + symbols,
         * ambiguous characters excluded, drawn from `SecureRandom`. Used only
         * when the Rust bridge does not answer in time.
         */
        private fun fallbackGeneratePassword(): String {
            val chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#%^*"
            val rnd = java.security.SecureRandom()
            return buildString(GENERATED_PASSWORD_LENGTH) {
                repeat(GENERATED_PASSWORD_LENGTH) { append(chars[rnd.nextInt(chars.length)]) }
            }
        }

        /** Decrypts one record's password through the bridge, zeroing where possible. */
        fun fetchPassword(engine: FlutterEngine, uuid: String): String {
            val raw = queryBridge(
                engine, "fillPassword", mapOf<String, Any?>("uuid" to uuid), PASSWORD_TIMEOUT_MS
            )
            return decodePasswordRaw(raw)
        }

        private fun decodePasswordRaw(raw: Any?): String = when (raw) {
            is ByteArray -> String(raw, Charsets.UTF_8)
            is List<*> -> buildString {
                for (b in raw) {
                    val code = (b as? Number)?.toInt()
                    if (code != null) append(code.toChar())
                }
            }.also { zeroList(raw) }
            is String -> raw
            else -> ""
        }

        fun buildInlinePresentation(
            context: Context,
            spec: InlinePresentationSpec,
            title: String,
            subtitle: String,
            pendingIntent: PendingIntent
        ): InlinePresentation? {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
            return try {
                val builder = InlineSuggestionUi.newContentBuilder(pendingIntent)
                builder.setTitle(title.ifEmpty { "NexxPass" })
                if (subtitle.isNotEmpty()) {
                    builder.setSubtitle(subtitle)
                }
                builder.setContentDescription(if (subtitle.isNotEmpty()) "$title - $subtitle" else title)
                try {
                    val icon = Icon.createWithResource(context, R.mipmap.ic_launcher)
                    builder.setStartIcon(icon)
                } catch (_: Exception) {}
                val slice = builder.build().slice
                InlinePresentation(slice, spec, false)
            } catch (e: Exception) {
                Log.e(TAG, "buildInlinePresentation failed: ${e.message}", e)
                null
            }
        }

        /**
         * Attach `SaveInfo` so submitted credentials can be captured.
         *
         * Deliberately a no-op when the screen has no password field: the
         * framework decides to show its save UI from the `SaveInfo` alone, so
         * attaching it for a username-only screen makes NexxPass ask to save on
         * ordinary text fields.  Returns whether anything was attached.
         */
        fun attachSaveInfo(
            responseBuilder: FillResponse.Builder,
            usernameIds: List<AutofillId>,
            passwordIds: List<AutofillId>,
            isCompatMode: Boolean = false
        ): Boolean {
            // Compatibility mode gets no SaveInfo, and the reason is
            // twofold.  Password values in a legacy/compat structure can arrive
            // obfuscated, so offering to save would persist a masked string as
            // the password — which is also why Bitwarden skips SaveInfo for
            // the login partition in compat mode.  (Modern Brave/Chrome/
            // Firefox are capped out of compat mode — see the version caps in
            // autofill_service_config.xml — so they take this native path.)
            //
            // Worse, attaching one arms the framework's save-on-invisible
            // tracking: it watches the SaveInfo's ids across sessions and, when
            // the tracked ids of an *earlier* response go invisible (the page
            // navigated away), the client finishes the session it is currently
            // starting — observed killing a fill 6ms into the request, before
            // the response could arrive, because the previous page's ids were
            // the stale ones still registered. Reaching for
            // FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE to dodge the separate
            // URL-bar session kill is what arms that tracking in the first
            // place, so neither direction is safe here.
            if (isCompatMode) {
                Log.i(TAG, "attachSaveInfo: skipped (compatibility mode)")
                return false
            }
            val plan = AutofillSavePlan.of(passwordIds, usernameIds) ?: return false
            val saveInfoBuilder = SaveInfo.Builder(
                SaveInfo.SAVE_DATA_TYPE_PASSWORD,
                plan.required.toTypedArray()
            )
            if (plan.optional.isNotEmpty()) {
                saveInfoBuilder.setOptionalIds(plan.optional.toTypedArray())
            }
            responseBuilder.setSaveInfo(saveInfoBuilder.build())
            return true
        }

        /**
         * Attach a credit-card `SaveInfo` so a submitted payment form can be
         * captured.
         *
         * Mirrors [attachSaveInfo] for logins, with the same two deliberate
         * rules: nothing is attached in compatibility mode, and only the card
         * *number* is required. Every other card field is optional, because a
         * checkout form that asks for nothing but a number is still worth
         * saving and a form that asks for all of it must not be blocked by the
         * one field the user skipped. This matches Bitwarden's
         * `AutofillPartition.Card`.
         */
        fun attachCardSaveInfo(
            responseBuilder: FillResponse.Builder,
            card: ParsedCard,
            isCompatMode: Boolean = false
        ): Boolean {
            if (isCompatMode) {
                Log.i(TAG, "attachCardSaveInfo: skipped (compatibility mode)")
                return false
            }
            val required = card.numberIds
            if (required.isEmpty()) return false
            val optional = card.optionalIds
            val saveInfoBuilder = SaveInfo.Builder(
                SaveInfo.SAVE_DATA_TYPE_CREDIT_CARD,
                required.toTypedArray()
            )
            if (optional.isNotEmpty()) {
                saveInfoBuilder.setOptionalIds(optional.toTypedArray())
            }
            responseBuilder.setSaveInfo(saveInfoBuilder.build())
            Log.i(
                TAG,
                "attachCardSaveInfo: required=${required.size}, optional=${optional.size}"
            )
            return true
        }

        /**
         * Attach a personal-details `SaveInfo` so a submitted address or
         * signup form can be captured.
         *
         * The third mirror of [attachSaveInfo], and the only one with **no
         * required fields**. An identity form's identity is spread across
         * several boxes, none of which is decisive: a form asking for a name
         * and a city is a perfectly good address form, and requiring either
         * would suppress the save prompt on a page that asked for exactly what
         * it asked for. Bitwarden's `AutofillPartition.Identity` requires no
         * field either, for the same reason.
         *
         * Compatibility mode is skipped for the same reason as the other two:
         * a browser that obfuscates structure values would otherwise persist
         * masked strings as an address.
         */
        fun attachIdentitySaveInfo(
            responseBuilder: FillResponse.Builder,
            identity: ParsedIdentity,
            isCompatMode: Boolean = false
        ): Boolean {
            if (isCompatMode) {
                Log.i(TAG, "attachIdentitySaveInfo: skipped (compatibility mode)")
                return false
            }
            val optional = identity.optionalIds
            if (optional.isEmpty()) return false
            // `SaveInfo.Builder` takes required ids first, and an identity
            // form has none — so one filler id is required, then the real
            // fields are all optional. The filler is an id that is already
            // inside the form, and `setOptionalIds` covers it, so it never
            // gates the save.
            val filler = optional.first()
            val rest = optional.drop(1)
            val saveInfoBuilder = SaveInfo.Builder(
                SaveInfo.SAVE_DATA_TYPE_EMAIL_ADDRESS,
                arrayOf(filler)
            )
            if (rest.isNotEmpty()) {
                saveInfoBuilder.setOptionalIds(rest.toTypedArray())
            }
            responseBuilder.setSaveInfo(saveInfoBuilder.build())
            Log.i(
                TAG,
                "attachIdentitySaveInfo: optional=${optional.size}"
            )
            return true
        }

        @Suppress("UNCHECKED_CAST")
        fun zeroList(list: List<*>) {
            try {
                if (list is MutableList<*>) {
                    (list as MutableList<Any?>).fill(0)
                }
            } catch (_: Exception) {
                // Immutable platform list — best effort only.
            }
        }

        @Suppress("UNCHECKED_CAST")
        fun decodeRecords(raw: Any?): List<Map<String, Any?>> {
            if (raw !is Map<*, *>) return emptyList()
            val records = raw["records"] as? List<*> ?: return emptyList()
            return records.filterIsInstance<Map<*, *>>().map { it as Map<String, Any?> }
        }

        data class ParsedLogin(
            val usernameIds: List<AutofillId>,
            val passwordIds: List<AutofillId>,
            /** Web domain of the selected form ("" for native apps). */
            val domain: String = "",
            /** Text-entry ids outside the selected form; declared unfillable. */
            val ignoredIds: List<AutofillId> = emptyList(),
        )

        /**
         * What kind of form a screen holds, and the fields of it.
         *
         * A screen is one kind or the other: a payment form never offers a
         * login, a login form never offers a card, and neither ever offers
         * personal details. The variants are mutually exclusive, which is what
         * lets every downstream step — the vault query, the dataset, the save
         * prompt — ask for the right fields without re-parsing the structure.
         */
        sealed interface ParsedForm {
            val domain: String
            val ignoredIds: List<AutofillId>
            /** Every id the user may fill on this screen. */
            val fillableIds: List<AutofillId>
            /** The `formKind` the vault expects for this variant. */
            val formKind: String

            data class Login(val parsed: ParsedLogin) : ParsedForm {
                override val domain: String get() = parsed.domain
                override val ignoredIds: List<AutofillId> get() = parsed.ignoredIds
                override val fillableIds: List<AutofillId>
                    get() = (parsed.usernameIds + parsed.passwordIds).distinct()
                override val formKind: String get() = LOGIN_RECORD_TYPE
            }

            data class Card(val parsed: ParsedCard) : ParsedForm {
                override val domain: String get() = parsed.domain
                override val ignoredIds: List<AutofillId> get() = parsed.ignoredIds
                override val fillableIds: List<AutofillId> get() = parsed.fillableIds
                override val formKind: String get() = CARD_RECORD_TYPE
            }

            data class Identity(val parsed: ParsedIdentity) : ParsedForm {
                override val domain: String get() = parsed.domain
                override val ignoredIds: List<AutofillId> get() = parsed.ignoredIds
                override val fillableIds: List<AutofillId> get() = parsed.fillableIds
                override val formKind: String get() = IDENTITY_RECORD_TYPE
            }
        }

        /**
         * Parse a screen as a card form, a login form, or an identity form, and
         * return the one the user is actually in.
         *
         * ## Why this is a competition, not a ladder
         *
         * A checkout page holds a payment form, a shipping address and often a
         * sign-in box at once. Deciding the kind by *priority* — card, then
         * login, then identity — reads the tree once and is then wrong for the
         * rest of the user's session: focus the "Street address" box and a card
         * number ten fields away still wins, so the address being typed is
         * declared unfillable and no identity record is offered.
         *
         * Instead every parser runs, and the one whose fields include the
         * **focused** field wins. That is the user's statement of intent, and it
         * moves with them across the page, which is how Bitwarden selects too.
         * The safety property is unchanged: exactly one kind is returned, and
         * every other field on the screen stays in `ignoredIds`, so no dataset
         * can reach it.
         *
         * Each parser still resolves *within* its own kind first — focused
         * container, then sole group, then tree order — so a page with two
         * address forms fills the one being typed into. This only decides
         * between kinds.
         *
         * The field walk is shared: one [collectStructure] feeds all three
         * parsers, so a mixed page is read once rather than three times.
         */
        fun parseForm(structure: AssistStructure): ParsedForm? {
            val (snapshots, idsByKey) = collectStructure(structure)
            if (snapshots.isEmpty()) return null

            val login = LoginFormParser.selectForm(snapshots)?.let { buildParsedLogin(it, snapshots, idsByKey) }
            val card = CardFormParser.selectForm(snapshots)?.let { buildParsedCard(it, snapshots, idsByKey) }
            val identity = IdentityFormParser.selectForm(snapshots)
                ?.let { buildParsedIdentity(it, snapshots, idsByKey) }

            val keyOrder = snapshots.withIndex().associate { (index, snapshot) -> snapshot.key to index }
            val focusedKey = snapshots.firstOrNull { it.isFocused }?.key
            // Three candidates, each already resolved to one container by its
            // own parser, competing on focus and then anchors.
            val candidates = listOfNotNull(
                login?.let {
                    FormPartitionSelector.Candidate(
                        kind = FormPartitionSelector.Kind.LOGIN,
                        fillableKeys = it.usernameIds.mapNotNull { id -> id.toString() } +
                            it.passwordIds.mapNotNull { id -> id.toString() },
                        decisiveKeys = it.passwordIds.mapNotNull { id -> id.toString() },
                        order = keyOrder[it.passwordIds.firstOrNull()?.toString()]
                            ?: keyOrder[it.usernameIds.firstOrNull()?.toString()]
                            ?: 0,
                    )
                },
                card?.let {
                    FormPartitionSelector.Candidate(
                        kind = FormPartitionSelector.Kind.CARD,
                        fillableKeys = it.fillableIds.map { id -> id.toString() },
                        decisiveKeys = it.numberIds.map { id -> id.toString() },
                        order = keyOrder[it.numberIds.firstOrNull()?.toString()] ?: 0,
                    )
                },
                identity?.let {
                    // No decisive keys, deliberately. A name, a postcode and a
                    // phone each open an identity form, a billing form and a
                    // newsletter signup, so none of them is evidence of one
                    // kind over another. Identity therefore competes on size
                    // alone, which is what stops a two-field footer from
                    // displacing a real login form.
                    FormPartitionSelector.Candidate(
                        kind = FormPartitionSelector.Kind.IDENTITY,
                        fillableKeys = it.fillableIds.map { id -> id.toString() },
                        order = keyOrder[it.fillableIds.firstOrNull()?.toString()] ?: 0,
                    )
                },
            )

            return when (FormPartitionSelector.choose(candidates, focusedKey)) {
                FormPartitionSelector.Kind.LOGIN -> login?.let { ParsedForm.Login(it) }
                FormPartitionSelector.Kind.CARD -> card?.let { ParsedForm.Card(it) }
                FormPartitionSelector.Kind.IDENTITY -> identity?.let { ParsedForm.Identity(it) }
                null -> login?.let { ParsedForm.Login(it) }
                    ?: card?.let { ParsedForm.Card(it) }
                    ?: identity?.let { ParsedForm.Identity(it) }
            }
        }

        /**
         * Parse a screen the way Bitwarden/KeePassDX do: only a login form
         * (password + paired username, or a focused identifier on step 1),
         * grouped so a page holding several forms fills exactly one of them.
         *
         * Each field keeps its own web domain (inherited down the tree), so a
         * cross-origin login widget is matched against its own site rather
         * than the page that embedded it.
         */
        fun parseLogin(structure: AssistStructure): ParsedLogin? {
            val (snapshots, idsByKey) = collectStructure(structure)
            val selection = LoginFormParser.selectForm(snapshots) ?: return null
            return buildParsedLogin(selection, snapshots, idsByKey)
        }

        /**
         * Turn a [LoginFormParser] selection into ids, over an existing walk.
         *
         * Split out of [parseLogin] so [parseForm] can run all three parsers
         * over one shared field walk.
         */
        private fun buildParsedLogin(
            selection: LoginFormParser.LoginSelection,
            snapshots: List<LoginFormParser.FieldSnapshot>,
            idsByKey: Map<String, AutofillId>
        ): ParsedLogin? {
            val usernameIds = selection.usernameKeys.mapNotNull { idsByKey[it] }.distinct()
            val passwordIds = selection.passwordKeys.mapNotNull { idsByKey[it] }.distinct()
            if (usernameIds.isEmpty() && passwordIds.isEmpty()) return null

            val selectedKeys = selection.selectedKeys.ifEmpty {
                selection.usernameKeys + selection.passwordKeys
            }.toSet()
            val ignoredIds = idsByKey
                .filterKeys { it !in selectedKeys }
                .values
                .toList()
            val domain = snapshots
                .filter { it.key in selectedKeys }
                .mapNotNull { it.webDomain }
                .firstOrNull()
                ?: snapshots.mapNotNull { it.webDomain }.firstOrNull()
                ?: ""
            return ParsedLogin(usernameIds, passwordIds, domain, ignoredIds)
        }

        /** One walk of a structure: its fields, their ids, and how far it got. */
        private class StructureWalk(
            val snapshots: List<LoginFormParser.FieldSnapshot>,
            val idsByKey: Map<String, AutofillId>,
            val budget: WalkBudget,
        )

        /**
         * The last structure walked. One request parses its structure as a
         * login, a card and an identity form, and the response builder parses
         * it again: the tree is read once. Held weakly, so a finished
         * request's structure is not kept alive.
         */
        @Volatile
        private var lastWalk: Pair<java.lang.ref.WeakReference<AssistStructure>, StructureWalk>? = null

        private fun walkStructure(structure: AssistStructure): StructureWalk {
            lastWalk?.let { (ref, walk) -> if (ref.get() === structure) return walk }
            val snapshots = mutableListOf<LoginFormParser.FieldSnapshot>()
            val idsByKey = linkedMapOf<String, AutofillId>()
            val budget = WalkBudget()
            for (i in 0 until structure.windowNodeCount) {
                collectSnapshots(
                    structure.getWindowNodeAt(i).rootViewNode,
                    snapshots,
                    idsByKey,
                    inheritedDomain = null,
                    path = listOf(i),
                    inheritedLabel = null,
                    budget = budget,
                )
            }
            if (budget.truncated) {
                Log.w(TAG, "walk: stopped at ${budget.nodes} nodes (tree too large or too deep)")
            }
            return StructureWalk(snapshots, idsByKey, budget).also {
                lastWalk = java.lang.ref.WeakReference(structure) to it
            }
        }

        /** How large [structure]'s walk was, for the request log line. */
        internal fun walkBudgetOf(structure: AssistStructure): WalkBudget = walkStructure(structure).budget

        /** Walks every window once, returning the fields and their `AutofillId`s. */
        private fun collectStructure(
            structure: AssistStructure
        ): Pair<List<LoginFormParser.FieldSnapshot>, Map<String, AutofillId>> =
            walkStructure(structure).let { it.snapshots to it.idsByKey }

        /** One fillable card field: its role and everything needed to fill it. */
        data class CardTarget(
            val role: CardFieldClassifier.CardRole,
            /** `View.AUTOFILL_TYPE_*`: 1 text, 2 list. 0 when untyped. */
            val autofillType: Int,
            /** Adapter entries, for a list field. Empty for text fields. */
            val options: List<String>,
        )

        data class ParsedCard(
            /** Every fillable card field, keyed by id. */
            val targets: Map<AutofillId, CardTarget>,
            /**
             * The card number fields. Only these are required for a save
             * request — a checkout page asks for the name and expiry on its
             * own, and Bitwarden's `AutofillPartition.Card` requires the
             * number alone.
             */
            val numberIds: List<AutofillId>,
            /** Card fields other than the number: filled when set, saved when filled. */
            val optionalIds: List<AutofillId>,
            /** Web domain of the selected form ("" for native apps). */
            val domain: String = "",
            /** Text-entry ids outside the selected form; declared unfillable. */
            val ignoredIds: List<AutofillId> = emptyList(),
        ) {
            val fillableIds: List<AutofillId> get() = targets.keys.toList()
        }

        /**
         * Parse a screen as a card form, or return `null` when it is not one.
         *
         * Shares its field walk with [parseLogin] so a page holding both an
         * account form and a payment form is read once and split into two
         * disjoint selections: the caller offers cards for this screen, and
         * logins for the other, never a mix.
         */
        fun parseCard(structure: AssistStructure): ParsedCard? {
            val (snapshots, idsByKey) = collectStructure(structure)
            val selection = CardFormParser.selectForm(snapshots) ?: return null
            return buildParsedCard(selection, snapshots, idsByKey)
        }

        /**
         * Turn a [CardFormParser] selection into ids, over an existing walk.
         *
         * Split out of [parseCard] so [parseForm] can share one field walk
         * across all three parsers.
         */
        private fun buildParsedCard(
            selection: CardFormParser.CardSelection,
            snapshots: List<LoginFormParser.FieldSnapshot>,
            idsByKey: Map<String, AutofillId>
        ): ParsedCard? {
            val byKey = snapshots.associateBy { it.key }
            val selectedKeys = selection.selectedKeys.toSet()
            val targets = linkedMapOf<AutofillId, CardTarget>()
            fun add(keys: List<String>, role: CardFieldClassifier.CardRole) {
                for (key in keys) {
                    val id = idsByKey[key] ?: continue
                    val snapshot = byKey[key] ?: continue
                    targets[id] = CardTarget(
                        role = role,
                        autofillType = snapshot.autofillType,
                        options = snapshot.autofillOptions,
                    )
                }
            }
            add(selection.numberKeys, CardFieldClassifier.CardRole.NUMBER)
            add(selection.cardholderKeys, CardFieldClassifier.CardRole.CARDHOLDER)
            add(selection.expiryDateKeys, CardFieldClassifier.CardRole.EXPIRY_DATE)
            add(selection.expiryMonthKeys, CardFieldClassifier.CardRole.EXPIRY_MONTH)
            add(selection.expiryYearKeys, CardFieldClassifier.CardRole.EXPIRY_YEAR)
            add(selection.codeKeys, CardFieldClassifier.CardRole.CODE)
            add(selection.brandKeys, CardFieldClassifier.CardRole.BRAND)
            if (targets.isEmpty()) return null

            val numberIds = selection.numberKeys.mapNotNull { idsByKey[it] }.distinct()
            val optionalIds = (selection.selectedKeys - selection.numberKeys.toSet())
                .mapNotNull { idsByKey[it] }
                .filter { it in targets }
                .distinct()
            val ignoredIds = idsByKey
                .filterKeys { it !in selectedKeys }
                .values
                .toList()
            val domain = snapshots
                .filter { it.key in selectedKeys }
                .mapNotNull { it.webDomain }
                .firstOrNull()
                ?: snapshots.mapNotNull { it.webDomain }.firstOrNull()
                ?: ""
            return ParsedCard(targets, numberIds, optionalIds, domain, ignoredIds)
        }

        /** One fillable identity field: its role and how to write to it. */
        data class IdentityTarget(
            val role: IdentityFieldClassifier.IdentityRole,
            /** `View.AUTOFILL_TYPE_*`: 1 text, 2 list. 0 when untyped. */
            val autofillType: Int = 0,
            /** Adapter entries, for a country/state dropdown. Empty for text. */
            val options: List<String> = emptyList(),
        )

        data class ParsedIdentity(
            /** Every fillable identity field, keyed by id. */
            val targets: Map<AutofillId, IdentityTarget>,
            /**
             * The fields worth offering as save-optional.
             *
             * Nothing is required. An identity form has no single field whose
             * absence means the form was not an identity form — that test
             * already happened during classification — so requiring any of them
             * would suppress the save prompt on a page that legitimately asked
             * for nothing more than a name. Matches Bitwarden's
             * `AutofillPartition.Identity`, which requires no field either.
             */
            val optionalIds: List<AutofillId>,
            /** Web domain of the selected form ("" for native apps). */
            val domain: String = "",
            /** Text-entry ids outside the selected form; declared unfillable. */
            val ignoredIds: List<AutofillId> = emptyList(),
        ) {
            val fillableIds: List<AutofillId> get() = targets.keys.toList()
        }

        /**
         * Parse a screen as an identity form, or return `null` when it is not
         * one.
         *
         * Shares its field walk with [parseCard] and [parseLogin] so a checkout
         * holding an account, an address and a payment form is read once and
         * split into disjoint selections.
         */
        fun parseIdentity(structure: AssistStructure): ParsedIdentity? {
            val (snapshots, idsByKey) = collectStructure(structure)
            val selection = IdentityFormParser.selectForm(snapshots) ?: return null
            return buildParsedIdentity(selection, snapshots, idsByKey)
        }

        /**
         * Turn an [IdentityFormParser] selection into ids, over an existing walk.
         *
         * Split out of [parseIdentity] so [parseForm] can share one field walk
         * across all three parsers.
         */
        private fun buildParsedIdentity(
            selection: IdentityFormParser.IdentitySelection,
            snapshots: List<LoginFormParser.FieldSnapshot>,
            idsByKey: Map<String, AutofillId>
        ): ParsedIdentity? {
            val byKey = snapshots.associateBy { it.key }
            val selectedKeys = selection.selectedKeys.toSet()
            val targets = linkedMapOf<AutofillId, IdentityTarget>()
            for ((role, keys) in selection.targets) {
                for (key in keys) {
                    val id = idsByKey[key] ?: continue
                    val snapshot = byKey[key] ?: continue
                    targets[id] = IdentityTarget(
                        role = role,
                        autofillType = snapshot.autofillType,
                        options = snapshot.autofillOptions,
                    )
                }
            }
            if (targets.isEmpty()) return null

            val optionalIds = selection.savableTargets
                .flatMap { it.second }
                .mapNotNull { idsByKey[it] }
                .filter { it in targets }
                .distinct()
            val ignoredIds = idsByKey
                .filterKeys { it !in selectedKeys }
                .values
                .toList()
            val domain = snapshots
                .filter { it.key in selectedKeys }
                .mapNotNull { it.webDomain }
                .firstOrNull()
                ?: snapshots.mapNotNull { it.webDomain }.firstOrNull()
                ?: ""
            return ParsedIdentity(targets, optionalIds, domain, ignoredIds)
        }

        private fun collectSnapshots(
            node: AssistStructure.ViewNode,
            out: MutableList<LoginFormParser.FieldSnapshot>,
            idsByKey: MutableMap<String, AutofillId>,
            inheritedDomain: String?,
            path: List<Int>,
            /**
             * Text of the closest `TextView` seen so far, in tree order.
             *
             * Android labels a field by putting a `TextView` above it inside
             * the same container — that is what `TextInputLayout` does — and the
             * framework reports that text on the `TextView`, not on the input.
             * Carried down the walk so a native field with no hint, no
             * `autofillId` suffix and no content description is still readable,
             * which is the difference between filling a native app's checkout
             * and not.
             */
            inheritedLabel: String?,
            budget: WalkBudget,
        ) {
            if (!budget.enter(path.size)) return
            val webDomain = node.webDomain
                ?.let { cleanDomain(it) }
                ?.takeIf { it.isNotEmpty() }
                ?: inheritedDomain
            // Only a static text node can be a label. A node that is itself an
            // entry carries the *user's* content, which must never be fed to a
            // classifier, so anything the framework typed as fillable — or
            // anything with its own autofillId — is excluded. `isEditable` is
            // not on ViewNode, so the autofillId check stands in for it.
            val isStaticText = node.visibility == android.view.View.VISIBLE &&
                !isTextEntry(node) &&
                !isListEntry(node) &&
                node.autofillId == null &&
                node.htmlInfo == null &&
                node.inputType == 0
            val ownLabel = if (isStaticText) {
                node.text?.toString()?.takeIf { it.isNotBlank() } ?: inheritedLabel
            } else {
                inheritedLabel
            }
            if (node.visibility == android.view.View.VISIBLE) {
                val autofillId = node.autofillId
                if (autofillId != null) {
                    // Record every visible id, field or not.  Only ids the
                    // parsers recognise become fields, but the *rest* must
                    // still reach `ignoredIds` on the response: a browser
                    // reports its omnibox as an autofillable view, rewrites
                    // that text mid-session, and the framework otherwise hides
                    // the freshly shown dropdown to "re-filter" it (Bitwarden
                    // ignores every non-fillable id for the same reason).
                    idsByKey.putIfAbsent(autofillId.toString(), autofillId)
                }
                // Spinners (month/year pickers) are not text entries but are
                // card fields, and only reachable through autofillOptions.
                if (autofillId != null && (isTextEntry(node) || isListEntry(node))) {
                    val key = autofillId.toString()
                    idsByKey[key] = autofillId
                    val html = node.htmlInfo
                    val attrs = html?.attributes
                    fun htmlAttr(name: String): String? =
                        attrs?.find { it.first.equals(name, ignoreCase = true) }?.second
                    out.add(
                        LoginFormParser.FieldSnapshot(
                            key = key,
                            inputType = node.inputType,
                            autofillHints = node.autofillHints,
                            idEntry = node.idEntry,
                            hint = node.hint?.toString(),
                            contentDescription = node.contentDescription?.toString(),
                            visibleLabel = ownLabel,
                            htmlType = htmlAttr("type"),
                            htmlName = htmlAttr("name"),
                            htmlId = htmlAttr("id"),
                            htmlAutocomplete = htmlAttr("autocomplete"),
                            isFocused = node.isFocused,
                            autofillType = node.autofillType,
                            autofillOptions = node.autofillOptions
                                ?.map { it.toString() }
                                .orEmpty(),
                            path = path,
                            webDomain = webDomain,
                        )
                    )
                }
            }
            for (i in 0 until node.childCount) {
                collectSnapshots(
                    node.getChildAt(i), out, idsByKey, webDomain, path + i, ownLabel, budget
                )
            }
        }
        fun isTextEntry(node: AssistStructure.ViewNode): Boolean {
            // Only nodes the Android autofill framework has typed as text are candidates.
            // inputType alone is not reliable — inputType != 0 is true for search bars,
            // URL bars, message fields, etc. AUTOFILL_TYPE_TEXT is the framework-assigned
            // type that only applies to fields the framework itself considers fillable text.
            if (node.autofillType == android.view.View.AUTOFILL_TYPE_TEXT) return true
            // HTML inputs in WebViews have autofillType=NONE but can still be filled.
            val htmlInfo = node.htmlInfo ?: return false
            val tag = htmlInfo.tag?.lowercase()
            if (tag != "input" && tag != "textarea") return false
            val type = htmlInfo.attributes
                ?.find { it.first.equals("type", ignoreCase = true) }
                ?.second
                ?.lowercase()
            return !AutofillFieldClassifier.isNonTextHtmlType(type)
        }

        /**
         * Whether a node is a dropdown, i.e. one the framework expects to be
         * filled by adapter index rather than by text.
         */
        fun isListEntry(node: AssistStructure.ViewNode): Boolean {
            if (node.autofillType != android.view.View.AUTOFILL_TYPE_LIST) return false
            if (!node.autofillOptions.isNullOrEmpty()) return true
            // WebView <select>: the framework leaves the type unset, so the
            // HTML tag is the only thing that says "this is a list".
            return node.htmlInfo?.tag?.lowercase() == "select"
        }

        /**
         * Extract the web domain from the AssistStructure, or "" for a native app.
         *
         * We do NOT fall back to window titles.  Many apps ship titles that look like
         * domains (e.g. "Spotify", "netflix.com" in the activity label), and treating
         * them as domains sends the vault into title-based matching and produces
         * autofill suggestions on unrelated screens.
         */
        fun extractDomain(structure: AssistStructure): String {
            for (i in 0 until structure.windowNodeCount) {
                val d = findWebDomain(structure.getWindowNodeAt(i).rootViewNode)
                if (!d.isNullOrBlank()) return cleanDomain(d)
            }
            return ""
        }


        fun cleanDomain(raw: String): String {
            var s = raw.trim()
            if (s.startsWith("http://", ignoreCase = true) || s.startsWith("https://", ignoreCase = true)) {
                try {
                    val uri = android.net.Uri.parse(s)
                    val host = uri.host
                    if (!host.isNullOrBlank()) s = host
                } catch (_: Exception) {}
            }
            if (s.contains("/")) {
                s = s.substringBefore("/")
            }
            if (s.contains(":")) {
                s = s.substringBefore(":")
            }
            return s.removePrefix("www.").trim().trimEnd('/', '\\')
        }

        /**
         * Screen-level fallback for the web domain. Field-level domains (see
         * [parseLogin]) are preferred; this is only used when no field was
         * classified, e.g. on the save path.
         *
         * The old `webScheme` + `text` fallback is deliberately gone:
         * `getWebScheme` is API 28 only (a crash on API 26/27 devices), and
         * reading a page's *text* as a domain offered credentials on pages
         * whose text merely looked like one.
         */
        fun findWebDomain(node: AssistStructure.ViewNode): String? {
            node.webDomain?.let { raw ->
                val trimmed = cleanDomain(raw)
                if (trimmed.isNotEmpty()) return trimmed
            }
            for (i in 0 until node.childCount) {
                findWebDomain(node.getChildAt(i))?.let { return it }
            }
            return null
        }

        fun collectValuesForIds(
            node: AssistStructure.ViewNode,
            usernameIds: Set<AutofillId>,
            passwordIds: Set<AutofillId>,
            onUsername: (String) -> Unit,
            onPassword: (String) -> Unit,
            onPasswordWithId: ((AutofillId, String) -> Unit)? = null
        ) {
            val id = node.autofillId
            if (id != null && (id in usernameIds || id in passwordIds)) {
                val value = node.autofillValue?.textValue?.toString()
                    ?: node.text?.toString()
                if (!value.isNullOrBlank()) {
                    if (id in passwordIds) {
                        onPassword(value)
                        onPasswordWithId?.invoke(id, value)
                    } else {
                        onUsername(value)
                    }
                }
            }
            for (i in 0 until node.childCount) {
                collectValuesForIds(
                    node.getChildAt(i), usernameIds, passwordIds,
                    onUsername, onPassword, onPasswordWithId
                )
            }
        }

        /**
         * The text the form's identifier fields currently hold.
         *
         * [passwordIds] is passed empty on purpose: a password value is never
         * fetched here — not compared, not retained, not logged. The strings
         * that come back are handed to [AutofillRanking], matched against
         * record usernames, and dropped with this call's frame.
         */
        private fun identifierValuesIn(
            structure: AssistStructure,
            usernameIds: List<AutofillId>,
        ): List<String> {
            if (usernameIds.isEmpty()) return emptyList()
            val ids = usernameIds.toSet()
            val out = mutableListOf<String>()
            for (i in 0 until structure.windowNodeCount) {
                collectValuesForIds(
                    structure.getWindowNodeAt(i).rootViewNode,
                    ids,
                    emptySet(),
                    onUsername = { out.add(it) },
                    onPassword = {},
                )
            }
            return out
        }

        /** Longest account-name text [staticAccountTexts] will carry. */
        private const val MAX_EVIDENCE_TEXT = 256

        /**
         * Plain text the screen displays that names an account.
         *
         * A second step usually has no identifier input left at all: the page
         * *shows* the email it collected on the first step — a bare `<div>`
         * above the password box. That text is the loudest statement a page
         * makes about which login it is running, so it counts as evidence for
         * [AutofillRanking] — the difference between picking the right one of
         * two Google logins at step two and picking twice.
         *
         * Only static text qualifies: no view the framework typed as fillable,
         * mirroring the label walk's rule (entries carry the *user's* content).
         * Unlike that walk, htmlInfo presence is not disqualifying — a browser
         * may tag its text nodes — because the safety property here is not
         * "is this a label" but exact equality with a saved username, which a
         * page about some other account cannot satisfy. The text is never
         * logged and never stored.
         */
        private fun staticAccountTexts(structure: AssistStructure): List<String> {
            val out = mutableListOf<String>()
            for (i in 0 until structure.windowNodeCount) {
                collectStaticText(structure.getWindowNodeAt(i).rootViewNode, out)
            }
            return out
        }

        private fun collectStaticText(node: AssistStructure.ViewNode, out: MutableList<String>) {
            if (node.visibility == android.view.View.VISIBLE &&
                node.autofillId == null &&
                node.inputType == 0 &&
                node.autofillType == android.view.View.AUTOFILL_TYPE_NONE &&
                !isTextEntry(node) &&
                !isListEntry(node)
            ) {
                node.text?.toString()?.trim()?.let {
                    if (it.isNotEmpty() && it.length <= MAX_EVIDENCE_TEXT) out.add(it)
                }
            }
            for (i in 0 until node.childCount) {
                collectStaticText(node.getChildAt(i), out)
            }
        }

        /**
         * The value a filled field holds, or `null`.
         *
         * Spinners are the reason this exists: a month picker reports its
         * selection as an *index* into `autofillOptions`, not as text, so
         * reading only `autofillValue` would capture "3" for March's fourth
         * position. Falling back to the option at that index turns it back
         * into the month the user actually chose.
         */
        fun capturedValueOf(node: AssistStructure.ViewNode): String? {
            node.autofillValue?.textValue?.toString()?.let { if (it.isNotBlank()) return it }
            // A spinner holds no text value: `autofillValue` on such a node is
            // null or empty, and what the user chose is the node's own text, so
            // the fallback below is what actually reads a captured month or
            // year. (Reading a numeric index here would capture "3" for the
            // fourth position, not "April".)
            if (node.autofillType == android.view.View.AUTOFILL_TYPE_LIST) {
                node.text?.toString()?.let { if (it.isNotBlank()) return it }
            }
            node.text?.toString()?.let { if (it.isNotBlank()) return it }
            return null
        }

        /** @see CardFieldClassifier.parseExpiry */
        fun parseCardExpiry(raw: String): Pair<Int?, Int?> =
            CardFieldClassifier.parseExpiry(raw)

        /**
         * Read a captured card out of a save request's structures.
         *
         * The number is digits only — a form may hand back `4111 1111 1111
         * 1111` — and it is the one required field, so a form without one is
         * not a card form and returns null. Expiry is split from either a
         * combined field or separate month and year inputs.
         */
        fun collectCardValues(
            node: AssistStructure.ViewNode,
            targets: Map<AutofillId, CardTarget>,
            into: MutableMap<String, String>
        ): Boolean {
            var foundNumber = false
            val id = node.autofillId
            if (id != null && targets.containsKey(id)) {
                val value = capturedValueOf(node)
                if (!value.isNullOrBlank()) {
                    when (targets[id]?.role) {
                        CardFieldClassifier.CardRole.NUMBER -> {
                            into["number"] = value.filter { it.isDigit() }
                            foundNumber = into["number"]?.isNotEmpty() == true
                        }
                        CardFieldClassifier.CardRole.CODE ->
                            into.putIfAbsent("code", value.filter { it.isDigit() })
                        CardFieldClassifier.CardRole.CARDHOLDER ->
                            into.putIfAbsent("cardholderName", value)
                        CardFieldClassifier.CardRole.EXPIRY_DATE ->
                            into.putIfAbsent("expiry", value)
                        CardFieldClassifier.CardRole.EXPIRY_MONTH -> {
                            val (m, y) = parseCardExpiry(value)
                            if (m != null) into.putIfAbsent("expiryMonth", m.toString())
                            if (y != null) into.putIfAbsent("expiryYear", y.toString())
                        }
                        CardFieldClassifier.CardRole.EXPIRY_YEAR ->
                            CardFieldClassifier.parseYearOnly(value)?.let { year ->
                                into.putIfAbsent("expiryYear", year.toString())
                            }
                        CardFieldClassifier.CardRole.BRAND ->
                            into.putIfAbsent("brand", value)
                        else -> Unit
                    }
                }
            }
            for (i in 0 until node.childCount) {
                foundNumber = collectCardValues(node.getChildAt(i), targets, into) || foundNumber
            }
            return foundNumber
        }

        /**
         * Collect the personal details the user actually typed, keyed by the
         * same role names the vault writes back under.
         *
         * `putIfAbsent` throughout, so the first context to name a field wins
         * and a re-submitted step cannot overwrite what step 1 captured.
         *
         * Returns nothing: an identity form has no decisive field, so the
         * emptiness check happens once at the top level.
         */
        fun collectIdentityValues(
            node: AssistStructure.ViewNode,
            targets: Map<AutofillId, IdentityTarget>,
            into: MutableMap<String, String>
        ) {
            val id = node.autofillId
            if (id != null && targets.containsKey(id)) {
                val value = capturedValueOf(node)
                val role = targets[id]?.role
                if (!value.isNullOrBlank() && role != null && role.secretKey.isNotEmpty()) {
                    into.putIfAbsent(role.secretKey, value.trim())
                }
            }
            for (i in 0 until node.childCount) {
                collectIdentityValues(node.getChildAt(i), targets, into)
            }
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

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        val reply = SaveReply(callback)
        // The save walks every screen of the flow; like a fill, that is worker
        // work. It has its own thread so a fill waiting on the engine never
        // holds a save back.
        try {
            saveExecutor.execute {
                try {
                    handleSave(request, reply)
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

    private fun handleSave(request: SaveRequest, callback: SaveReply) {
        // No SaveInfo goes out while offers are off; a request from before the
        // switch was turned off is dropped all the same.
        if (!saveOffersEnabled(this)) {
            callback.onSuccess()
            return
        }
        val contexts = request.fillContexts
        if (contexts.isEmpty()) {
            callback.onSuccess()
            return
        }

        // No SaveInfo is ever attached to a skipped screen, so no save should
        // arrive from one; treat it defensively all the same.
        contexts.firstOrNull()?.structure?.let { first ->
            if (AutofillSkipList.shouldSkipSave(
                    first.activityComponent?.packageName ?: "",
                    first.activityComponent?.className,
                    userExcludedPackages = excludedPackages(this)
                )
            ) {
                callback.onSuccess()
                return
            }
        }

        var packageName = ""
        var domain = ""
        var username = ""
        var password = ""
        val usernameIds = mutableSetOf<AutofillId>()
        val passwordIds = mutableSetOf<AutofillId>()
        // Card fields, collected the same way across every context so a
        // two-page checkout (details, then payment) is captured whole.
        var cardTargets: Map<AutofillId, Companion.CardTarget> = emptyMap()
        val cardValues = mutableMapOf<String, String>()
        // Identity fields, same reasoning: a two-step "contact, then address"
        // signup is one record.
        var identityTargets: Map<AutofillId, Companion.IdentityTarget> = emptyMap()
        val identityValues = mutableMapOf<String, String>()

        // Scan all contexts (step-1 identifier + step-2 password, or step-1
        // address + step-2 payment).
        for (fillContext in contexts) {
            val structure = fillContext.structure
            if (packageName.isEmpty()) {
                packageName = structure.activityComponent?.packageName ?: ""
            }
            if (domain.isEmpty()) {
                domain = extractDomain(structure)
            }
            parseCard(structure)?.let { parsed ->
                // Merge: later contexts may add the fields an earlier one did
                // not have, and the first context to name a field keeps it.
                cardTargets = cardTargets + parsed.targets
            }
            parseLogin(structure)?.let { parsed ->
                usernameIds.addAll(parsed.usernameIds)
                passwordIds.addAll(parsed.passwordIds)
            }
            parseIdentity(structure)?.let { parsed ->
                identityTargets = identityTargets + parsed.targets
            }
        }

        // A capture keeps only a domain the caller could vouch for, so a
        // spoofed one can never seed a record that later fills the real site.
        domain = OriginTrust.trustedDomain(this, packageName, domain)

        // A card save takes precedence over an identity save, which takes
        // precedence over a login save: a checkout page has all three, and the
        // SaveInfo that was attached names the one the user was filling.
        // It is only a card save when a card NUMBER was found: a lone
        // cardholder-name field on an account page is not a payment form.
        val isCardSave = cardTargets.values.any {
            it.role == CardFieldClassifier.CardRole.NUMBER
        }
        val isIdentitySave = !isCardSave && identityTargets.isNotEmpty()

        // Skip rules depend on the kind of form being saved: identity saves in
        // messaging/notes apps must be dropped, logins there still save.
        val saveKind = when {
            isCardSave -> "card"
            isIdentitySave -> "identity"
            else -> "login"
        }
        if (AutofillSkipList.shouldSkipSave(
                packageName,
                contexts.firstOrNull()?.structure?.activityComponent?.className,
                saveKind,
                excludedPackages(this)
            )
        ) {
            Log.i(TAG, "onSaveRequest: skipping $saveKind save in $packageName")
            callback.onSuccess()
            return
        }
        if (isCardSave) {
            for (fillContext in contexts) {
                for (i in 0 until fillContext.structure.windowNodeCount) {
                    collectCardValues(
                        fillContext.structure.getWindowNodeAt(i).rootViewNode,
                        cardTargets,
                        cardValues
                    )
                }
            }
        }
        if (isIdentitySave) {
            for (fillContext in contexts) {
                for (i in 0 until fillContext.structure.windowNodeCount) {
                    collectIdentityValues(
                        fillContext.structure.getWindowNodeAt(i).rootViewNode,
                        identityTargets,
                        identityValues
                    )
                }
            }
        }

        if (isCardSave.not() && isIdentitySave.not() && passwordIds.isEmpty()) {
            callback.onSuccess()
            return
        }

        val passwordValues = LinkedHashMap<AutofillId, String>()
        for (fillContext in contexts) {
            val structure = fillContext.structure
            for (i in 0 until structure.windowNodeCount) {
                collectValuesForIds(
                    structure.getWindowNodeAt(i).rootViewNode,
                    usernameIds,
                    passwordIds,
                    onUsername = { u -> if (username.isEmpty() && u.isNotBlank()) username = u },
                    onPassword = {},
                    onPasswordWithId = { id, p ->
                        if (p.isNotBlank()) passwordValues.putIfAbsent(id, p)
                    }
                )
            }
        }
        // Pick the submitted password by role, not by last-seen order:
        // - one password field: its value;
        // - several (change-password): the last filled one (the new/confirm box);
        // - only the FIRST box filled on a multi-box form means the user typed
        //   the old password and left the new one empty: do not save that as
        //   the new password.
        if (passwordValues.isNotEmpty()) {
            val firstPasswordId = passwordIds.firstOrNull()
            if (passwordIds.size > 1 &&
                passwordValues.size == 1 &&
                passwordValues.keys.first() == firstPasswordId
            ) {
                Log.i(TAG, "onSaveRequest: only the current password was filled, discarding")
                callback.onSuccess()
                return
            }
            password = passwordValues.values.last()
        }

        if (packageName.isEmpty() || packageName == applicationContext.packageName) {
            callback.onSuccess()
            return
        }

        // The number is the one card field without which there is nothing to
        // store; a save request that carries no number is dropped rather than
        // persisted as a nameless card.
        if (isCardSave && cardValues["number"].isNullOrEmpty()) {
            Log.i(TAG, "onSaveRequest: card save with no number, discarding")
            callback.onSuccess()
            return
        }

        // An identity record with nothing in it is worse than no record: it
        // would sit in the vault offering to fill blanks.
        if (isIdentitySave && identityValues.isEmpty()) {
            Log.i(TAG, "onSaveRequest: identity save with no values, discarding")
            callback.onSuccess()
            return
        }

        if (!isCardSave && !isIdentitySave && password.isEmpty()) {
            callback.onSuccess()
            return
        }

        val title = if (domain.isNotEmpty()) domain else packageName
        val url = if (domain.isNotEmpty()) "https://$domain" else ""

        // Web captures carry no package at all: identity for a credential
        // with a domain is the domain itself, so it fills in any browser or
        // WebView later. Only a native capture (no domain) stamps
        // "Captured from <package>" — app credentials match their app.
        val captureTarget = AutofillMatchTarget.packageFor(
            domain,
            packageName,
            AutofillMatchTarget.isBrowserPackage(this, packageName)
        )

        if (Log.isLoggable(TAG, Log.DEBUG)) {
            Log.d(
                TAG,
                "onSaveRequest: pkg=$packageName, domain=$domain, card=$isCardSave, " +
                    "identity=$isIdentitySave, hasPw=${password.isNotEmpty()}"
            )
        }

        // A combined expiry field is authoritative; separate month and year
        // inputs have already been split into the two parts.
        if (isCardSave) {
            val combined = cardValues.remove("expiry")
            if (combined != null) {
                val (month, year) = parseCardExpiry(combined)
                if (month != null) cardValues["expiryMonth"] = month.toString()
                if (year != null) cardValues["expiryYear"] = year.toString()
            }
        }

        // `AppIdentity.ARG_SOURCE_PACKAGE` travels alongside these purely so
        // the save confirmation can name the app the capture came from: it is
        // the raw calling package, where `captureTarget` above is
        // `AutofillMatchTarget`'s answer and is deliberately empty for a web
        // capture. The bridge reads its arguments by name and ignores it.
        val captureArgs: Map<String, Any?> = if (isCardSave) {
            mapOf(
                "title" to title,
                "url" to url,
                "package" to captureTarget,
                AppIdentity.ARG_SOURCE_PACKAGE to packageName,
                "card" to true,
                "cardNumber" to cardValues["number"].orEmpty(),
                "cardholderName" to cardValues["cardholderName"].orEmpty(),
                "expMonth" to cardValues["expiryMonth"].orEmpty(),
                "expYear" to cardValues["expiryYear"].orEmpty(),
                "cardCode" to cardValues["code"].orEmpty(),
                "cardBrand" to cardValues["brand"].orEmpty(),
            )
        } else if (isIdentitySave) {
            mapOf(
                "title" to title,
                "url" to url,
                "package" to captureTarget,
                AppIdentity.ARG_SOURCE_PACKAGE to packageName,
                "identity" to true,
                "identityFullName" to identityValues["full_name"].orEmpty(),
                "identityEmail" to identityValues["email"].orEmpty(),
                "identityGivenName" to identityValues["given_name"].orEmpty(),
                "identityMiddleName" to identityValues["middle_name"].orEmpty(),
                "identityFamilyName" to identityValues["family_name"].orEmpty(),
                "identityStreetAddress" to identityValues["street_address"].orEmpty(),
                "identityExtendedAddress" to identityValues["extended_address"].orEmpty(),
                "identityFullAddress" to identityValues["full_address"].orEmpty(),
                "identityLocality" to identityValues["locality"].orEmpty(),
                "identityRegion" to identityValues["region"].orEmpty(),
                "identityCountry" to identityValues["country"].orEmpty(),
                "identityPostalCode" to identityValues["postal_code"].orEmpty(),
                "identityPhone" to identityValues["phone"].orEmpty(),
                "identityCompany" to identityValues["company"].orEmpty(),
                "identitySsn" to identityValues["ssn"].orEmpty(),
                "identityPassportNumber" to identityValues["passport_number"].orEmpty(),
                "identityLicenseNumber" to identityValues["license_number"].orEmpty(),
            )
        } else {
            mapOf(
                "title" to title,
                "username" to username,
                "password" to password,
                "url" to url,
                "domain" to domain,
                "package" to captureTarget,
                // Ties the new login to this app's certificate.
                "appPin" to AutofillMatchTarget.pinFacet(this, captureTarget),
                AppIdentity.ARG_SOURCE_PACKAGE to packageName,
            )
        }

        // Already on the save worker: the bridge call runs here, so a service
        // being torn down cannot reject it and drop the capture.
        run {
            try {
                val engine = obtainEngine(this)
                val unlocked = if (engine != null) {
                    queryBridge(engine, "isUnlocked", null) as? Boolean ?: false
                } else false

                if (unlocked && engine != null) {
                    val args = captureArgs
                    val map = queryBridge(
                        engine,
                        "saveCredential",
                        args,
                        PASSWORD_TIMEOUT_MS
                    ) as? Map<*, *>
                    when {
                        // Same username on the same site already exists in the
                        // vault: nothing is written until the user picks
                        // Update / Save as new / Discard.
                        map?.get("needsConfirmation") == true -> {
                            val confirmation = SaveConfirmActivity.confirmationFor(
                                args,
                                map["existing"] as? Map<*, *>
                            )
                            // The username just submitted on this site names
                            // the account in use no matter which way the user
                            // answers — remember it so the next fill ranks it
                            // first. The submitted values themselves are never
                            // logged or stored here; only domain + uuid.
                            val existingUuid =
                                (map["existing"] as? Map<*, *>)?.get("uuid") as? String
                            existingUuid
                                ?.takeIf {
                                    !isCardSave && !isIdentitySave &&
                                        it.isNotEmpty() && domain.isNotEmpty()
                                }
                                ?.let {
                                    AutofillRecencyStore.noteUsed(this, cleanDomain(domain), it)
                                }
                            if (!launchSaveConfirm(confirmation, callback)) {
                                savePendingCredential(captureArgs)
                                callback.onSuccess()
                            }
                        }
                        // Several folders, none starred: the bridge could not
                        // pick one, so the user chooses before anything is
                        // written.
                        map?.get("needsFolder") == true -> {
                            val folders = JSONArray()
                            @Suppress("UNCHECKED_CAST")
                            (map["folders"] as? List<Map<String, Any?>>)?.forEach { f ->
                                folders.put(
                                    JSONObject().apply {
                                        put("uuid", f["uuid"] ?: "")
                                        put("name", f["name"] ?: "")
                                    }
                                )
                            }
                            val capture = JSONObject().apply {
                                for ((key, value) in captureArgs) {
                                    if (value is String && value.isNotEmpty()) put(key, value)
                                    else if (value is Boolean && value) put(key, value)
                                    else if (value is Number) put(key, value)
                                }
                            }
                            if (!launchSaveFolder(folders, capture, callback)) {
                                savePendingCredential(captureArgs)
                                callback.onSuccess()
                            }
                        }
                        // The bridge could not persist it (vault locked again,
                        // engine not answering, …): queue the capture instead
                        // of silently dropping the user's credential.
                        map?.get("success") != true -> {
                            savePendingCredential(captureArgs)
                            callback.onSuccess()
                        }
                        else -> {
                            // Saved straight through: the bridge returns the
                            // stored record's uuid, and this login just named
                            // it the account in use on this domain.
                            (map?.get("uuid") as? String)
                                ?.takeIf {
                                    !isCardSave && !isIdentitySave &&
                                        it.isNotEmpty() && domain.isNotEmpty()
                                }
                                ?.let {
                                    AutofillRecencyStore.noteUsed(this, cleanDomain(domain), it)
                                }
                            callback.onSuccess()
                        }
                    }
                } else {
                    savePendingCredential(captureArgs)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        val sender = createSaveUnlockIntentSender()
                        if (sender != null) {
                            callback.onSuccess(sender)
                        } else {
                            // If we fail to create sender on P+, we can't reliably prompt without breaking flow
                            callback.onFailure("Failed to create save IntentSender")
                        }
                        return@run
                    }
                    launchSaveUnlockPrompt()
                    callback.onSuccess()
                }
            } catch (_: Exception) {
                callback.onSuccess()
            }
        }
    }

    private fun launchSaveUnlockPrompt() {
        try {
            val intent = Intent(this, AutofillAuthActivity::class.java).apply {
                action = ACTION_SAVE_AND_UNLOCK
                putExtra(AutofillLaunchGuard.EXTRA_TOKEN, AutofillLaunchGuard.issue())
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS)
            }
            startActivity(intent)
        } catch (_: Exception) {}
    }

    private fun createSaveUnlockIntentSender(): android.content.IntentSender? {
        return try {
            val token = AutofillLaunchGuard.issue()
            val intent = Intent(this, AutofillAuthActivity::class.java).apply {
                action = ACTION_SAVE_AND_UNLOCK
                putExtra(AutofillLaunchGuard.EXTRA_TOKEN, token)
            }
            PendingIntent.getActivity(
                this,
                token.hashCode(),
                intent,
                pendingIntentFlags()
            ).intentSender
        } catch (_: Exception) {
            null
        }
    }

    private fun pendingIntentFlags(): Int = authenticatingPendingIntentFlags()

    /**
     * Shows [SaveConfirmActivity] for one captured credential and answers
     * [callback].
     *
     * Returns false only when the launch itself failed — the callback is then
     * **not** answered here, so the caller can fall back to the pending queue.
     */
    private fun launchSaveConfirm(confirmation: JSONObject, callback: SaveReply): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val sender = createSaveConfirmIntentSender(confirmation)
            if (sender != null) {
                callback.onSuccess(sender)
                return true
            }
        }
        return try {
            // No window of our own: the confirmation has to open over the app
            // the user is currently in.
            val intent = SaveConfirmActivity
                .newIntent(this, JSONArray().put(confirmation))
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
                )
            startActivity(intent)
            callback.onSuccess()
            true
        } catch (e: Exception) {
            Log.e(TAG, "launchSaveConfirm failed: ${e.javaClass.simpleName}")
            false
        }
    }

    private fun createSaveConfirmIntentSender(
        confirmation: JSONObject
    ): android.content.IntentSender? {
        return try {
            val token = AutofillLaunchGuard.issue()
            val intent = SaveConfirmActivity.newIntent(
                this,
                JSONArray().put(confirmation),
                token
            )
            PendingIntent.getActivity(
                this,
                token.hashCode(),
                intent,
                pendingIntentFlags()
            ).intentSender
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Shows [SaveFolderActivity] for one captured credential with no default
     * folder and answers [callback].
     *
     * Returns false only when the launch itself failed — the callback is then
     * **not** answered here, so the caller can fall back to the pending queue.
     */
    private fun launchSaveFolder(
        folders: JSONArray,
        capture: JSONObject,
        callback: SaveReply
    ): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val sender = createSaveFolderIntentSender(folders, capture)
            if (sender != null) {
                callback.onSuccess(sender)
                return true
            }
        }
        return try {
            // No window of our own: the picker has to open over the app
            // the user is currently in.
            val intent = SaveFolderActivity
                .newIntent(this, folders, capture)
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
                )
            startActivity(intent)
            callback.onSuccess()
            true
        } catch (e: Exception) {
            Log.e(TAG, "launchSaveFolder failed: ${e.javaClass.simpleName}")
            false
        }
    }

    private fun createSaveFolderIntentSender(
        folders: JSONArray,
        capture: JSONObject
    ): android.content.IntentSender? {
        return try {
            val token = AutofillLaunchGuard.issue()
            val intent = SaveFolderActivity.newIntent(
                this,
                folders,
                capture,
                token
            )
            PendingIntent.getActivity(
                this,
                token.hashCode(),
                intent,
                pendingIntentFlags()
            ).intentSender
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Queue a capture that could not be written yet, so the user's entry
     * survives a locked vault or a bridge that is not answering.
     *
     * Takes the same map the bridge was called with, so a queued card keeps its
     * number, expiry and code and replays through the identical code path
     * rather than a login-shaped approximation of it.
     */
    private fun savePendingCredential(args: Map<String, Any?>) {
        val json = JSONObject().apply {
            for ((key, value) in args) {
                if (value is String && value.isNotEmpty()) put(key, value)
                else if (value is Boolean && value) put(key, value)
                else if (value is Number) put(key, value)
            }
            put("timestamp", System.currentTimeMillis())
        }
        // Use encrypted storage so plaintext passwords are not persisted to disk.
        EncryptedPrefsHelper.addPendingSave(this, json.toString())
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
            val flags = pendingIntentFlags()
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
