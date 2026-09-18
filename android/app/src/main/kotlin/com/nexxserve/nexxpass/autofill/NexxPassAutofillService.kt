package com.nexxserve.nexxpass.autofill

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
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
import android.service.autofill.SaveCallback
import android.service.autofill.SaveRequest
import android.text.InputType
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import com.nexxserve.nexxpass.MainActivity
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * NexxPass Autofill Service (Task 4).
 *
 * Fills credentials from the vault into other apps and browsers. Runs in the
 * same process as the main Flutter app and shares the Rust vault session.
 *
 * The Rust bridge lives in a Dart isolate. Filling therefore goes through a
 * Dart isolate that owns a flutter_rust_bridge binding:
 *
 *   target app → Android Framework → this service
 *     → FlutterEngine (cached main engine, else background `autofillMain`)
 *     → MethodChannel `com.nexxserve.nexxpass/autofill`
 *     → Rust bridge (session-gated) → decrypted values
 *     → FillResponse datasets
 *
 * Security properties:
 * - Filling requires an unlocked vault session (checked via `isUnlocked`).
 * - If the vault is locked (or the bridge is unreachable) only an
 *   "Unlock NexxPass" authentication response is returned — no credentials.
 * - Passwords never leave the Rust gate until a response that will actually
 *   present them is being built; they are zeroed from Kotlin afterwards.
 * - Domain matching is performed by the Rust core (case-insensitive,
 *   subdomain-aware) to prevent phishing match-ups.
 * - SaveRequest is rejected: NexxPass manages its own vault.
 * - No AssistStructure contents or credential values are ever logged.
 *
 * Requires Android API 26+ (AutofillFramework).
 */
@RequiresApi(Build.VERSION_CODES.O)
class NexxPassAutofillService : AutofillService() {

    companion object {
        const val BRIDGE_CHANNEL = "com.nexxserve.nexxpass/autofill"
        const val ENGINE_ID = "com.nexxserve.nexxpass.autofill_engine"
        const val ACTION_UNLOCK_FOR_AUTOFILL = "com.nexxserve.nexxpass.UNLOCK_FOR_AUTOFILL"

        const val PREF_FILE = "nexxpass_autofill"
        const val PREF_FILL_ENABLED = "fill_enabled"

        private const val ENGINE_READY_TIMEOUT_MS = 3500L
        private const val QUERY_TIMEOUT_MS = 2000L
        private const val PASSWORD_TIMEOUT_MS = 4000L
    }

    private val executor: ExecutorService = Executors.newSingleThreadExecutor()

    @Volatile
    private var backgroundEngine: FlutterEngine? = null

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

        // Classify fillable fields into username ids and password ids.
        val usernameIds = mutableListOf<AutofillId>()
        val passwordIds = mutableListOf<AutofillId>()
        for (i in 0 until structure.windowNodeCount) {
            collectFillableFields(structure.getWindowNodeAt(i).rootViewNode, usernameIds, passwordIds)
        }
        if (usernameIds.isEmpty() && passwordIds.isEmpty()) {
            callback.onSuccess(null)
            return
        }

        val domain = extractDomain(structure)

        // The Rust bridge querying is async; run the whole pipeline off the
        // main thread so we never block the framework's binder thread.
        executor.execute {
            if (cancellationSignal.isCanceled) return@execute
            try {
                handleFill(packageName, domain, usernameIds, passwordIds, callback)
            } catch (e: Exception) {
                // Do not leak exception details that could contain field values.
                callback.onFailure("Autofill request failed")
            }
        }
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        // NexxPass manages its own vault and does not accept externally-proposed
        // credentials via autofill. Reject the save request.
        callback.onFailure("NexxPass manages its own vault. Credentials are not saved from autofill.")
    }

    override fun onDestroy() {
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun handleFill(
        packageName: String,
        domain: String,
        usernameIds: List<AutofillId>,
        passwordIds: List<AutofillId>,
        callback: FillCallback
    ) {
        val engine = obtainEngine()
        if (engine == null) {
            respondUnlock(callback, usernameIds, passwordIds)
            return
        }

        val unlocked = queryBridge(engine, "isUnlocked", null) as? Boolean ?: false
        if (!unlocked) {
            respondUnlock(callback, usernameIds, passwordIds)
            return
        }

        val raw = queryBridge(
            engine,
            "fillForPackage",
            mapOf<String, Any?>("domain" to domain, "package" to packageName)
        ) ?: run {
            respondUnlock(callback, usernameIds, passwordIds)
            return
        }

        val records = decodeRecords(raw)
        if (records.isEmpty()) {
            callback.onSuccess(null)
            return
        }

        val responseBuilder = FillResponse.Builder()
        var added = false
        for (record in records) {
            val dataset = buildDataset(engine, record, usernameIds, passwordIds)
            if (dataset != null) {
                responseBuilder.addDataset(dataset)
                added = true
            }
        }
        callback.onSuccess(if (added) responseBuilder.build() else null)
    }

    /**
     * Return a fill response with no credentials but an "Unlock NexxPass"
     * authentication row. The Android framework launches NexxPass; after the
     * user unlocks, the fill request is re-issued.
     */
    private fun respondUnlock(
        callback: FillCallback,
        usernameIds: List<AutofillId>,
        passwordIds: List<AutofillId>
    ) {
        try {
            val ids = (usernameIds + passwordIds).toTypedArray()
            val presentation =
                RemoteViews(packageName, android.R.layout.simple_list_item_1).apply {
                    setTextViewText(android.R.id.text1, "Unlock NexxPass and fill")
                }
            val intent = Intent(this, MainActivity::class.java).apply {
                action = ACTION_UNLOCK_FOR_AUTOFILL
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }
            val sender = PendingIntent.getActivity(
                this, 0, intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            ).intentSender
            val response = FillResponse.Builder()
                .setAuthentication(ids, sender, presentation)
                .build()
            callback.onSuccess(response)
        } catch (e: Exception) {
            callback.onFailure("Autofill unavailable")
        }
    }

    /**
     * Build a single dataset (username + password values) for a record.
     * The password is fetched per-record, gated on the unlocked session, and
     * zeroed from the Kotlin copy after the value is read.
     */
    private fun buildDataset(
        engine: FlutterEngine,
        record: Map<String, Any?>,
        usernameIds: List<AutofillId>,
        passwordIds: List<AutofillId>
    ): Dataset? {
        val uuid = record["uuid"] as? String ?: return null
        val username = record["username"] as? String ?: ""
        val title = record["title"] as? String ?: ""

        val label = when {
            username.isNotEmpty() && title.isNotEmpty() -> "$username — $title"
            username.isNotEmpty() -> username
            else -> title.ifEmpty { "NexxPass" }
        }
        val header = RemoteViews(packageName, android.R.layout.simple_list_item_1).apply {
            setTextViewText(android.R.id.text1, label)
        }
        val builder = Dataset.Builder(header)

        for (id in usernameIds) {
            builder.setValue(
                id,
                AutofillValue.forText(username),
                textView(username, android.R.id.text1)
            )
        }

        if (passwordIds.isNotEmpty()) {
            val raw = queryBridge(
                engine, "fillPassword", mapOf<String, Any?>("uuid" to uuid), PASSWORD_TIMEOUT_MS
            ) as? List<*> ?: return null
            if (raw.isEmpty()) return null
            val password = buildString { for (b in raw) append((b as Int).toChar()) }
            zeroList(raw)
            val pwView = textView("••••••••••", android.R.id.text1)
            for (id in passwordIds) {
                builder.setValue(id, AutofillValue.forText(password), pwView)
            }
        }

        return builder.build()
    }

    private fun textView(text: String, textId: Int): RemoteViews =
        RemoteViews(packageName, android.R.layout.simple_list_item_1).apply {
            setTextViewText(textId, text)
        }

    /**
     * Best-effort zeroing of the platform copy of a password byte list.
     * The Rust core already zeroizes its own copy.
     */
    @Suppress("UNCHECKED_CAST")
    private fun zeroList(list: List<*>) {
        try {
            if (list is MutableList<*>) {
                (list as MutableList<Any?>).fill(0)
            }
        } catch (_: Exception) {
            // Immutable platform list — best effort only.
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun decodeRecords(raw: Any?): List<Map<String, Any?>> {
        if (raw !is Map<*, *>) return emptyList()
        val records = raw["records"] as? List<*> ?: return emptyList()
        return records.filterIsInstance<Map<*, *>>().map { it as Map<String, Any?> }
    }

    // ── Flutter driver ───────────────────────────────────────────────────────

    /** Prefer the running main engine; else spawn and warm a background engine. */
    private fun obtainEngine(): FlutterEngine? {
        FlutterEngineCache.getInstance()[ENGINE_ID]?.let { return it }
        backgroundEngine?.let { return it }

        val latch = CountDownLatch(1)
        var created: FlutterEngine? = null
        val createTask = Runnable {
            try {
                created = createBackgroundEngine()
            } catch (_: Exception) {
                // Fall through to the unlock flow.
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
        latch.await(ENGINE_READY_TIMEOUT_MS, TimeUnit.MILLISECONDS)

        val engine = created ?: return null
        if (!awaitBridgeReady(engine)) return null
        synchronized(this) {
            if (backgroundEngine == null) backgroundEngine = engine
        }
        return engine
    }

    private fun createBackgroundEngine(): FlutterEngine {
        val loader = FlutterInjector.instance().flutterLoader()
        if (!loader.initialized()) {
            loader.startInitialization(this)
            loader.ensureInitializationComplete(this, arrayOfNulls(0))
        }
        val entrypoint = DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "autofillMain")
        val engine = FlutterEngine(this)
        // Register plugins (e.g. path_provider) before the entrypoint runs.
        GeneratedPluginRegistrant.registerWith(engine)
        engine.dartExecutor.executeDartEntrypoint(entrypoint)
        return engine
    }

    /** Poll `isUnlocked` until the Dart bridge handler is registered. */
    private fun awaitBridgeReady(engine: FlutterEngine): Boolean {
        val messenger = engine.dartExecutor.binaryMessenger ?: return false
        val channel = MethodChannel(messenger, BRIDGE_CHANNEL)
        val deadline = SystemClock.elapsedRealtime() + ENGINE_READY_TIMEOUT_MS
        while (SystemClock.elapsedRealtime() < deadline) {
            val ok = queryBridgeSync(channel, "isUnlocked", null, 250)
            if (ok is Boolean) return true
            try {
                Thread.sleep(120)
            } catch (_: InterruptedException) {
                return false
            }
        }
        return false
    }

    private fun queryBridge(
        engine: FlutterEngine,
        method: String,
        args: Map<String, Any?>?,
        timeoutMs: Long = QUERY_TIMEOUT_MS
    ): Any? {
        val messenger = engine.dartExecutor.binaryMessenger ?: return null
        return queryBridgeSync(MethodChannel(messenger, BRIDGE_CHANNEL), method, args, timeoutMs)
    }

    private fun queryBridgeSync(
        channel: MethodChannel,
        method: String,
        args: Any?,
        timeoutMs: Long
    ): Any? {
        val latch = CountDownLatch(1)
        var result: Any? = null
        var error = false
        channel.invokeMethod(method, args, object : MethodChannel.Result {
            override fun success(o: Any?) {
                result = o
                latch.countDown()
            }

            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                error = true
                latch.countDown()
            }

            override fun notImplemented() {
                error = true
                latch.countDown()
            }
        })
        if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) return null
        return if (error) null else result
    }

    // ── Structure parsing ────────────────────────────────────────────────────

    /**
     * Recursively classify fillable fields into username and password IDs.
     */
    @RequiresApi(Build.VERSION_CODES.O)
    private fun collectFillableFields(
        node: AssistStructure.ViewNode,
        usernameOut: MutableList<AutofillId>,
        passwordOut: MutableList<AutofillId>
    ) {
        val autofillId = node.autofillId
        // AutofillType.TEXT == 1 (int constants were removed for the enum).
        if (autofillId != null && node.autofillType == 1 && isFillable(node)) {
            if (isPasswordField(node)) passwordOut.add(autofillId)
            else usernameOut.add(autofillId)
        }
        for (i in 0 until node.childCount) {
            collectFillableFields(node.getChildAt(i), usernameOut, passwordOut)
        }
    }

    /**
     * Classify a view node as fillable (username or password field).
     */
    @RequiresApi(Build.VERSION_CODES.O)
    private fun isFillable(node: AssistStructure.ViewNode): Boolean {
        val hints = node.autofillHints
        if (hints != null) {
            for (hint in hints) {
                if (hint.contains("username") || hint.contains("email") ||
                    hint.contains("password") || hint.contains("login") ||
                    hint.contains("name")
                ) {
                    return true
                }
            }
        }

        val inputType = node.inputType?.toInt() ?: 0
        if (isPasswordInputType(inputType) ||
            inputType and InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS != 0 ||
            inputType and InputType.TYPE_TEXT_VARIATION_PERSON_NAME != 0
        ) {
            return true
        }

        val idEntry = node.idEntry?.lowercase() ?: return false
        return idEntry.contains("password") || idEntry.contains("passwd") ||
            idEntry.contains("pass") || idEntry.contains("username") ||
            idEntry.contains("user") || idEntry.contains("email") ||
            idEntry.contains("login")
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun isPasswordField(node: AssistStructure.ViewNode): Boolean {
        val inputType = node.inputType?.toInt() ?: 0
        if (isPasswordInputType(inputType)) return true
        val hints = node.autofillHints
        if (hints != null) {
            for (hint in hints) {
                if (hint.contains("password")) return true
            }
        }
        val idEntry = node.idEntry?.lowercase() ?: return false
        return idEntry.contains("password") || idEntry.contains("passwd") ||
            idEntry.contains("pass") || idEntry.contains("secret")
    }

    private fun isPasswordInputType(inputType: Int): Boolean =
        inputType and InputType.TYPE_TEXT_VARIATION_PASSWORD != 0 ||
            inputType and InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD != 0 ||
            inputType and InputType.TYPE_NUMBER_VARIATION_PASSWORD != 0 ||
            inputType and InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD != 0

    /**
     * Extract the web domain from the AssistStructure context, or "" when there
     * is none (a native app). Empty means "cannot match by domain" — the caller
     * falls back per the Task 4 spec.
     */
    @RequiresApi(Build.VERSION_CODES.O)
    private fun extractDomain(structure: AssistStructure): String {
        for (i in 0 until structure.windowNodeCount) {
            findWebDomain(structure.getWindowNodeAt(i).rootViewNode)?.let { return it }
        }

        for (i in 0 until structure.windowNodeCount) {
            val title = structure.getWindowNodeAt(i).title?.toString() ?: continue
            if (title.startsWith("http://") || title.startsWith("https://")) {
                try {
                    val host = android.net.Uri.parse(title).host ?: continue
                    return host.trim()
                } catch (_: Exception) {
                    // Fall through.
                }
            }
        }
        return ""
    }

    /** Depth-first search for the focused node's web domain (browser pages). */
    @RequiresApi(Build.VERSION_CODES.O)
    private fun findWebDomain(node: AssistStructure.ViewNode): String? {
        node.webDomain?.let { raw ->
            val trimmed = raw.trim().trimEnd('/', '\\')
            if (trimmed.isNotEmpty()) return trimmed
        }
        for (i in 0 until node.childCount) {
            findWebDomain(node.getChildAt(i))?.let { return it }
        }
        return null
    }
}