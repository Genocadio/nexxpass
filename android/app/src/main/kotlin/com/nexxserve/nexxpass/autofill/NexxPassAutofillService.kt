package com.nexxserve.nexxpass.autofill

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Context
import android.content.Intent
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
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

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
         * Upper bound on credential datasets built for one fill request.
         *
         * Every dataset carries a decrypted password (the framework cannot
         * build them lazily), so the cap bounds both the plaintext held in
         * memory and the length of the dropdown. Bitwarden shows up to 5
         * inline suggestions and 20 dropdown rows; anything beyond the cap
         * here is reachable through the "Search NexxPass" row.
         */
        private const val MAX_RECORD_DATASETS = 8

        /**
         * Length of passwords offered by the "Generate password" row.
         *
         * A single shared value for both the bridge (Rust generator) and the
         * in-process fallback, so a suggested password looks the same however
         * it was produced.
         */
        private const val GENERATED_PASSWORD_LENGTH = 20

        const val PREF_FILE = "nexxpass_autofill"
        const val PREF_FILL_ENABLED = "fill_enabled"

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

        /** Timeout for a bridge call that decrypts and returns a password. */
        const val PASSWORD_TIMEOUT_MS = 4000L

        /** Argon2id master-password unlock can take several seconds. */
        const val UNLOCK_TIMEOUT_MS = 20000L

        @Volatile
        private var sharedBackgroundEngine: FlutterEngine? = null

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
                Log.d(TAG, "obtainEngine: cached main engine")
                return it
            }

            val engine = sharedBackgroundEngine
                ?: createAndCacheBackgroundEngine(context)
                ?: return null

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
            val latch = CountDownLatch(1)
            var result: Any? = null
            var error = false

            val handler = Handler(Looper.getMainLooper())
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

            val start = SystemClock.elapsedRealtime()
            try {
                if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) {
                    Log.w(TAG, "queryBridgeSync method=$method timed out after ${timeoutMs}ms")
                    return null
                }
            } catch (e: InterruptedException) {
                Log.w(TAG, "queryBridgeSync method=$method interrupted")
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

            val login = parseLogin(structure) ?: return null
            val distinctUsernames = login.usernameIds
            val distinctPasswords = login.passwordIds
            val fillableIds = (distinctUsernames + distinctPasswords).distinct()
            if (fillableIds.isEmpty()) return null

            val domain = login.domain.ifEmpty { extractDomain(structure) }
            // Web identity is the domain alone: a credential captured through
            // any app (browsers change) must still fill here, and an app's own
            // credential must only ever be offered when the request has no
            // domain. See [AutofillMatchTarget].
            val matchTarget = AutofillMatchTarget.packageFor(
                domain,
                packageName,
                AutofillMatchTarget.isBrowserPackage(context, packageName)
            )
            val raw = queryBridge(
                engine,
                "fillForPackage",
                mapOf<String, Any?>("domain" to domain, "package" to matchTarget)
            )

            // Rust returns best-match-first: exact host, then subdomain, then
            // registrable domain, then title/notes heuristics.
            val records = decodeRecords(raw).take(MAX_RECORD_DATASETS)
            Log.i(
                TAG,
                "buildFillResponseForStructure: pkg=$packageName, domain=$domain, " +
                    "records=${records.size}, compat=$isCompatMode"
            )

            val responseBuilder = FillResponse.Builder()

            // One inline suggestion spec per record, with the *last* spec
            // reserved for the vault-search row. When the IME offers fewer
            // specs than there are records, the surplus records still appear
            // in the dropdown — they just do not get a keyboard chip.
            val specs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                inlineRequest?.inlinePresentationSpecs
            } else null
            // Reserve the last spec for the search row, and the one before it
            // for the generate row when it is present; records take the rest.
            val reservedSpecs = 1 + if (records.isEmpty() && distinctPasswords.isNotEmpty()) 1 else 0
            val recordSpecCount = (specs?.size ?: 0) - reservedSpecs

            var specIndex = 0
            for (record in records) {
                val spec = if (specIndex < recordSpecCount) specs!![specIndex++] else null
                buildDataset(
                    context, spec, engine, record, distinctUsernames, distinctPasswords
                )?.let { responseBuilder.addDataset(it) }
            }

            val searchSpec = if (!specs.isNullOrEmpty()) specs.last() else null
            buildSearchDataset(context, searchSpec, domain, fillableIds)?.let {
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

            attachSaveInfo(responseBuilder, distinctUsernames, distinctPasswords, isCompatMode)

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
            passwordIds: List<AutofillId>
        ): Dataset? {
            val uuid = record["uuid"] as? String ?: return null
            val username = record["username"] as? String ?: ""
            val title = record["title"] as? String ?: ""
            val displayTitle = title.ifEmpty { "NexxPass" }
            val displaySubtitle = username.ifEmpty { "Saved login" }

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
                buildInlinePresentation(context, inlineSpec, displayTitle, username, attributionPendingIntent)
            } else null

            val builder = Dataset.Builder(presentation)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlinePresentation != null) {
                builder.setInlinePresentation(inlinePresentation)
            }

            // `inline=true` is what puts this record in the keyboard's suggestion
            // strip instead of the dropdown under the field.  Paired with Gboard's
            // own `InlineSuggestionRenderService: measuredSize=...` lines it proves
            // the chip was both offered and rendered.
            Log.i(TAG, "buildDataset: title=$displayTitle, inline=${inlinePresentation != null}")

            for (id in usernameIds) {
                builder.setValue(id, AutofillValue.forText(username))
            }

            if (passwordIds.isNotEmpty()) {
                val password = fetchPassword(engine, uuid)
                Log.i(TAG, "buildDataset: hasPw=${password.isNotEmpty()}, pwFieldsCount=${passwordIds.size}")
                if (password.isNotEmpty()) {
                    for (id in passwordIds) {
                        builder.setValue(id, AutofillValue.forText(password))
                    }
                }
            }

            return builder.build()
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
        fun buildSearchDataset(
            context: Context,
            inlineSpec: InlinePresentationSpec?,
            domain: String,
            fillableIds: List<AutofillId>
        ): Dataset? {
            if (fillableIds.isEmpty()) return null
            val subtitle = if (domain.isNotEmpty()) "Find a login for $domain" else "Find a saved login"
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
                searchIntent(context, dropdownToken, domain),
                authenticatingPendingIntentFlags()
            ).intentSender

            val builder = Dataset.Builder(presentation).setAuthentication(dropdownSender)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
                val inlineToken = AutofillLaunchGuard.issue()
                val inlineSender = PendingIntent.getActivity(
                    context,
                    inlineToken.hashCode() + 1,
                    searchIntent(context, inlineToken, domain),
                    authenticatingPendingIntentFlags()
                )
                // Deliberately shorter than the dropdown subtitle: a chip with
                // a long domain renders very wide, and the IME then requests
                // fewer suggestion slots — which would crowd the "Generate
                // password" row out of the keyboard strip.
                buildInlinePresentation(
                    context, inlineSpec, "Search NexxPass", "Find a saved login", inlineSender
                )?.let { builder.setInlinePresentation(it) }
            }

            // Placeholders keep the framework satisfied; they are replaced by
            // the dataset [AutofillSearchActivity] returns once the user has
            // picked a record, and never committed if the activity is
            // cancelled (the framework cancels the fill in that case).
            for (id in fillableIds) {
                builder.setValue(id, AutofillValue.forText(""), presentation)
            }
            return builder.build()
        }

        private fun searchIntent(context: Context, token: String, domain: String): Intent =
            Intent(context, AutofillSearchActivity::class.java).apply {
                action = ACTION_SEARCH_AND_FILL
                putExtra(AutofillLaunchGuard.EXTRA_TOKEN, token)
                putExtra(EXTRA_SEARCH_DOMAIN, domain)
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
                    builder.setValue(id, AutofillValue.forText(password))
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
            return when (raw) {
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
            // In browser compatibility mode password values in the structure
            // can be obfuscated: offering to save would persist a masked string
            // as the password. Bitwarden skips SaveInfo for exactly this
            // reason, and the compatibility flag is API 29+, so this is the
            // only place to catch it before onSaveRequest sees the values.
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
         * Parse a screen the way Bitwarden/KeePassDX do: only a login form
         * (password + paired username, or a focused identifier on step 1),
         * grouped so a page holding several forms fills exactly one of them.
         *
         * Each field keeps its own web domain (inherited down the tree), so a
         * cross-origin login widget is matched against its own site rather
         * than the page that embedded it.
         */
        fun parseLogin(structure: AssistStructure): ParsedLogin? {
            val snapshots = mutableListOf<LoginFormParser.FieldSnapshot>()
            val idsByKey = linkedMapOf<String, AutofillId>()
            for (i in 0 until structure.windowNodeCount) {
                collectSnapshots(
                    structure.getWindowNodeAt(i).rootViewNode,
                    snapshots,
                    idsByKey,
                    inheritedDomain = null,
                    path = listOf(i)
                )
            }
            val selection = LoginFormParser.selectForm(snapshots) ?: return null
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

        private fun collectSnapshots(
            node: AssistStructure.ViewNode,
            out: MutableList<LoginFormParser.FieldSnapshot>,
            idsByKey: MutableMap<String, AutofillId>,
            inheritedDomain: String?,
            path: List<Int>
        ) {
            val webDomain = node.webDomain
                ?.let { cleanDomain(it) }
                ?.takeIf { it.isNotEmpty() }
                ?: inheritedDomain
            if (node.visibility == android.view.View.VISIBLE) {
                val autofillId = node.autofillId
                if (autofillId != null && isTextEntry(node)) {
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
                            htmlType = htmlAttr("type"),
                            htmlName = htmlAttr("name"),
                            htmlId = htmlAttr("id"),
                            htmlAutocomplete = htmlAttr("autocomplete"),
                            isFocused = node.isFocused,
                            path = path,
                            webDomain = webDomain,
                        )
                    )
                }
            }
            for (i in 0 until node.childCount) {
                collectSnapshots(node.getChildAt(i), out, idsByKey, webDomain, path + i)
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
            onPassword: (String) -> Unit
        ) {
            val id = node.autofillId
            if (id != null && (id in usernameIds || id in passwordIds)) {
                val value = node.autofillValue?.textValue?.toString()
                    ?: node.text?.toString()
                if (!value.isNullOrBlank()) {
                    if (id in passwordIds) onPassword(value)
                    else onUsername(value)
                }
            }
            for (i in 0 until node.childCount) {
                collectValuesForIds(node.getChildAt(i), usernameIds, passwordIds, onUsername, onPassword)
            }
        }
    }

    private val executor: ExecutorService = Executors.newSingleThreadExecutor()

    private val prefs: SharedPreferences by lazy {
        getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
    }

    private val isFillEnabled: Boolean
        get() = prefs.getBoolean(PREF_FILL_ENABLED, true)


    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback
    ) {
        if (!isFillEnabled || cancellationSignal.isCanceled) {
            callback.onSuccess(null)
            return
        }

        val contexts = request.fillContexts
        if (contexts.isEmpty()) {
            callback.onSuccess(null)
            return
        }
        val structure = contexts.last().structure
        val packageName = structure.activityComponent?.packageName ?: ""
        if (packageName.isEmpty() || packageName == applicationContext.packageName) {
            callback.onSuccess(null)
            return
        }

        // The OS asking for the device credential is not a login.  Its PIN box is
        // a genuine textPassword field, so it would otherwise pass every check
        // and invite the user to type a vault password into the lock screen.
        if (AutofillSkipList.shouldSkip(packageName, structure.activityComponent?.className)) {
            Log.i(TAG, "onFillRequest: skipping device-credential screen " +
                "${structure.activityComponent?.className}")
            callback.onSuccess(null)
            return
        }

        val login = parseLogin(structure)
        if (login == null) {
            callback.onSuccess(null)
            return
        }
        val usernameIds = login.usernameIds
        val passwordIds = login.passwordIds

        val domain = extractDomain(structure)
        val hasInlineReq = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            request.inlineSuggestionsRequest != null
        } else false

        // Remembered for the post-unlock rebuild in AutofillAuthActivity.
        AutofillSession.isCompatMode = isCompatMode(request)

        Log.i(TAG, "onFillRequest: pkg=$packageName, domain=$domain, userFields=${usernameIds.size}, pwFields=${passwordIds.size}, inlineReq=$hasInlineReq, compat=${AutofillSession.isCompatMode}")

        executor.execute {
            if (cancellationSignal.isCanceled) return@execute
            try {
                handleFill(request, packageName, domain, usernameIds.distinct(), passwordIds.distinct(), callback)
            } catch (e: Exception) {
                Log.e(TAG, "handleFill uncaught exception: ${e.message}", e)
                callback.onSuccess(null)
            }
        }
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        val contexts = request.fillContexts
        if (contexts.isEmpty()) {
            callback.onSuccess()
            return
        }

        // No SaveInfo is ever attached to a skipped screen, so no save should
        // arrive from one; treat it defensively all the same.
        contexts.firstOrNull()?.structure?.let { first ->
            if (AutofillSkipList.shouldSkip(
                    first.activityComponent?.packageName ?: "",
                    first.activityComponent?.className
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

        // Scan all contexts (step-1 identifier + step-2 password).
        for (fillContext in contexts) {
            val structure = fillContext.structure
            if (packageName.isEmpty()) {
                packageName = structure.activityComponent?.packageName ?: ""
            }
            if (domain.isEmpty()) {
                domain = extractDomain(structure)
            }
            parseLogin(structure)?.let { parsed ->
                usernameIds.addAll(parsed.usernameIds)
                passwordIds.addAll(parsed.passwordIds)
            }
        }

        if (passwordIds.isEmpty()) {
            callback.onSuccess()
            return
        }

        for (fillContext in contexts) {
            val structure = fillContext.structure
            for (i in 0 until structure.windowNodeCount) {
                collectValuesForIds(
                    structure.getWindowNodeAt(i).rootViewNode,
                    usernameIds,
                    passwordIds,
                    onUsername = { u -> if (username.isEmpty() && u.isNotBlank()) username = u },
                    onPassword = { p -> if (p.isNotBlank()) password = p }
                )
            }
        }

        if (packageName.isEmpty() || packageName == applicationContext.packageName) {
            callback.onSuccess()
            return
        }

        if (password.isEmpty()) {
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

        Log.i(TAG, "onSaveRequest: pkg=$packageName, domain=$domain, hasPw=${password.isNotEmpty()}")

        executor.execute {
            try {
                val engine = obtainEngine(this)
                val unlocked = if (engine != null) {
                    queryBridge(engine, "isUnlocked", null) as? Boolean ?: false
                } else false

                if (unlocked && engine != null) {
                    val args = mapOf<String, Any?>(
                        "title" to title,
                        "username" to username,
                        "password" to password,
                        "url" to url,
                        "package" to captureTarget
                    )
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
                            if (!launchSaveConfirm(confirmation, callback)) {
                                savePendingCredential(
                                    title, username, password, url, captureTarget
                                )
                                callback.onSuccess()
                            }
                        }
                        // The bridge could not persist it (vault locked again,
                        // engine not answering, …): queue the capture instead
                        // of silently dropping the user's credential.
                        map?.get("success") != true -> {
                            savePendingCredential(
                                title, username, password, url, captureTarget
                            )
                            callback.onSuccess()
                        }
                        else -> callback.onSuccess()
                    }
                } else {
                    savePendingCredential(title, username, password, url, captureTarget)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        val sender = createSaveUnlockIntentSender()
                        if (sender != null) {
                            callback.onSuccess(sender)
                        } else {
                            // If we fail to create sender on P+, we can't reliably prompt without breaking flow
                            callback.onFailure("Failed to create save IntentSender")
                        }
                        return@execute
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
    private fun launchSaveConfirm(confirmation: JSONObject, callback: SaveCallback): Boolean {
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

    private fun savePendingCredential(
        title: String,
        username: String,
        pass: String,
        url: String,
        pkg: String
    ) {
        val json = JSONObject().apply {
            put("title", title)
            put("username", username)
            put("password", pass)
            put("url", url)
            put("package", pkg)
            put("timestamp", System.currentTimeMillis())
        }
        // Use encrypted storage so plaintext passwords are not persisted to disk.
        EncryptedPrefsHelper.addPendingSave(this, json.toString())
    }

    override fun onDestroy() {
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun handleFill(
        fillRequest: FillRequest,
        packageName: String,
        domain: String,
        usernameIds: List<AutofillId>,
        passwordIds: List<AutofillId>,
        callback: FillCallback
    ) {
        val engine = obtainEngine(this)
        if (engine == null) {
            // The bridge has not come up yet.  That only happens on a process
            // that was just created, which by construction cannot hold an
            // unlocked vault, so the unlock row is not a guess — it is the
            // answer.  The engine is cached and warming in the background, so
            // the unlock this row leads to finds it ready.
            Log.w(TAG, "handleFill: bridge not ready, responding with unlock prompt")
            respondUnlock(fillRequest, callback, usernameIds, passwordIds)
            return
        }

        val unlocked = queryBridge(engine, "isUnlocked", null) as? Boolean ?: false
        Log.i(TAG, "handleFill: engine ready, isUnlocked=$unlocked")
        if (!unlocked) {
            respondUnlock(fillRequest, callback, usernameIds, passwordIds)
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
     * Return a fill response with no credentials but an "Unlock NexxPass"
     * authentication row, plus SaveInfo so submitted credentials can still be
     * captured.
     *
     * The authentication row is offered for username-only screens too (a
     * "forgot password" email box is worth filling), but SaveInfo is not — see
     * [attachSaveInfo].
     */
    private fun respondUnlock(
        fillRequest: FillRequest,
        callback: FillCallback,
        usernameIds: List<AutofillId>,
        passwordIds: List<AutofillId>
    ) {
        try {
            val ids = (usernameIds + passwordIds).distinct().toTypedArray()
            if (ids.isEmpty()) {
                callback.onSuccess(null)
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

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val inlineRequest = fillRequest.inlineSuggestionsRequest
                val inlineSpec = inlineRequest?.inlinePresentationSpecs?.firstOrNull()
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
                        responseBuilder.setAuthentication(ids, sender, presentation)
                    }
                } else {
                    responseBuilder.setAuthentication(ids, sender, presentation)
                }
            } else {
                responseBuilder.setAuthentication(ids, sender, presentation)
            }

            attachSaveInfo(responseBuilder, usernameIds, passwordIds, AutofillSession.isCompatMode)

            // Locked state: exactly one "Unlock NexxPass" chip in the keyboard strip.
            Log.i(
                TAG,
                "respondUnlock: authIds=${ids.size}, inlineRequested=" +
                    "${fillRequest.inlineSuggestionsRequest != null}, inlineAttached=$inlineAttached"
            )

            callback.onSuccess(responseBuilder.build())
        } catch (e: Exception) {
            Log.e(TAG, "respondUnlock exception: ${e.message}", e)
            callback.onSuccess(null)
        }
    }
}
