package com.nexxserve.nexxpass

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.graphics.BitmapFactory
import android.hardware.biometrics.BiometricManager
import android.hardware.fingerprint.FingerprintManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.SystemClock
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Log
import android.view.WindowManager
import android.view.autofill.AutofillManager
import androidx.annotation.NonNull
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.credentials.CredentialManagerCallback
import androidx.credentials.providerevents.ProviderEventsManager
import androidx.credentials.providerevents.exception.ImportCredentialsCancellationException
import androidx.credentials.providerevents.exception.ImportCredentialsException
import androidx.credentials.providerevents.exception.ImportCredentialsNoExportOptionException
import androidx.credentials.providerevents.exception.RegisterExportException
import androidx.credentials.providerevents.transfer.CredentialTypes
import androidx.credentials.providerevents.transfer.ExportEntry
import androidx.credentials.providerevents.transfer.ImportCredentialsRequest
import androidx.credentials.providerevents.transfer.KnownExtensions
import androidx.credentials.providerevents.transfer.ProviderImportCredentialsResponse
import androidx.credentials.providerevents.transfer.RegisterExportRequest
import androidx.credentials.providerevents.transfer.RegisterExportResponse
import com.nexxserve.nexxpass.autofill.AutofillSession
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService
import com.nexxserve.nexxpass.passkey.NexxPassCredentialProviderService
import com.nexxserve.nexxpass.passkey.PasskeyCompletionManager
import com.nexxserve.nexxpass.passkey.PasskeyFlow
import com.nexxserve.nexxpass.passkey.PasskeyRequestStore
import com.nexxserve.nexxpass.passkey.PendingPasskeyRequest
import com.nexxserve.nexxpass.security.SecureStorageHelper
import com.nexxserve.nexxpass.transfer.ExportRegistry
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyFactory
import java.security.KeyStore
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Main NexxPass activity.
 *
 * Hosts two platform channels:
 *  - `com.nexxserve.nexxpass/platform`  (AGENTS2): FLAG_SECURE + sensitive clipboard
 *  - `com.nexxserve.nexxpass/biometric` (Task 3): Android Keystore-backed biometric
 *    secret seal/unseal. The Keystore key is non-exportable; it wraps the 32-byte
 *    biometric secret S produced by the Rust core. Dart only ever sees ciphertext
 *    (IV + GCM tag); S crosses the bridge once, enciphered, and is zeroized by the
 *    Rust core on the way back.
 *
 * Extends [FlutterFragmentActivity] because [BiometricPrompt] requires a
 * FragmentActivity (androidx.biometric).
 */
class MainActivity : FlutterFragmentActivity() {

    private var secureEnabled = true

    /**
     * Passkey (credential provider) plumbing.
     *
     * `passkeyChannel` is the Flutter-facing channel; `activePasskeyRequest`
     * is the ceremony in flight, stashed here so the Dart-side completion
     * callbacks (completeGetAssertion / completeCreate / …) know which
     * PendingIntent result they are filling in.
     */
    private var passkeyChannel: MethodChannel? = null
    private var activePasskeyRequest: PendingPasskeyRequest? = null
    private var deviceLockChannel: MethodChannel? = null
    private var screenOffReceiver: BroadcastReceiver? = null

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
    private val cryptoExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * Run [work] on [cryptoExecutor] and deliver the outcome back on the UI
     * thread. `MethodChannel.Result` MUST be completed on the platform thread,
     * so callers never resume the Dart future from the worker thread.
     */
    private fun <T> offMainThread(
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

    override fun onDestroy() {
        screenOffReceiver?.let { receiver ->
            try {
                unregisterReceiver(receiver)
            } catch (_: IllegalArgumentException) {}
        }
        screenOffReceiver = null
        deviceLockChannel = null
        cryptoExecutor.shutdownNow()
        super.onDestroy()
    }

    /**
     * Write [bytes] into the device's Downloads collection and return a
     * human-readable location, or null when nothing could be written.
     *
     * API 29+ goes through MediaStore (no storage permission needed and the
     * file lands in Downloads, where the user can find it). Older releases
     * fall back to the app's external files directory, which also needs no
     * permission on API 26-28.
     */
    private fun saveToDownloads(bytes: ByteArray, filename: String, mime: String): String? {
        val safeName = filename.replace('/', '_').replace('\\', '_').ifBlank { "attachment" }
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = android.content.ContentValues().apply {
                    put(android.provider.MediaStore.Downloads.DISPLAY_NAME, safeName)
                    put(android.provider.MediaStore.Downloads.MIME_TYPE, mime)
                    put(android.provider.MediaStore.Downloads.IS_PENDING, 1)
                }
                val resolver = contentResolver
                val uri = resolver.insert(
                    android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    values
                ) ?: return null
                resolver.openOutputStream(uri)?.use { it.write(bytes) } ?: return null
                values.clear()
                values.put(android.provider.MediaStore.Downloads.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                "Downloads/$safeName"
            } else {
                val dir = getExternalFilesDir(android.os.Environment.DIRECTORY_DOWNLOADS)
                    ?: filesDir
                val file = java.io.File(dir, safeName)
                file.writeBytes(bytes)
                file.absolutePath
            }
        } catch (e: Exception) {
            null
        }
    }

    // ── Credentials transfer (CXP/CXF) ───────────────────────────────────────

    /**
     * Credential types NexxPass both exports and imports through the
     * Credentials Transfer API — the v1 CXF surface implemented in
     * `rust/src/vault/cxf.rs`. Kept identical on both sides so our own
     * import→export round trip never asks a peer for a type we refuse to
     * receive (or vice versa).
     */
    private val transferCredentialTypes = setOf(
        CredentialTypes.CREDENTIAL_TYPE_BASIC_AUTH,
        CredentialTypes.CREDENTIAL_TYPE_PUBLIC_KEY,
        CredentialTypes.CREDENTIAL_TYPE_TOTP,
        CredentialTypes.CREDENTIAL_TYPE_NOTE,
        CredentialTypes.CREDENTIAL_TYPE_CREDIT_CARD,
        CredentialTypes.CREDENTIAL_TYPE_ADDRESS,
        CredentialTypes.CREDENTIAL_TYPE_PERSON_NAME,
        CredentialTypes.CREDENTIAL_TYPE_IDENTITY_DOCUMENT,
        CredentialTypes.CREDENTIAL_TYPE_PASSPORT,
        CredentialTypes.CREDENTIAL_TYPE_DRIVERS_LICENSE,
    )

    /**
     * Registers NexxPass with the system as a credential-transfer *export*
     * source, so other password managers can offer us as a place to import
     * from. Best-effort: on OS tiers where the transfer framework is
     * unavailable, registration is refused and our entry simply never
     * appears — nothing else in the app depends on it. Re-running at app
     * start refreshes the metadata and overrides prior entries.
     */
    private fun registerCredentialExport() {
        val appContext = applicationContext
        val accountDisplayName = getString(R.string.cxp_account_display_name)
        val userDisplayName = getString(R.string.cxp_user_display_name)
        cryptoExecutor.execute {
            try {
                if (!ExportRegistry.isAvailable(appContext)) {
                    Log.w(TAG, "credential export registration skipped: no secure nonce storage")
                    return@execute
                }
                // Rotate the entry nonce on every registration; it is persisted
                // only once the system accepted the entry, so the stored value
                // and the value the selector holds always agree.
                val entryId = ExportRegistry.newEntryId()
                val icon = BitmapFactory.decodeResource(appContext.resources, R.mipmap.ic_launcher)
                val entry = ExportEntry(
                    entryId,
                    accountDisplayName,
                    userDisplayName,
                    icon,
                    transferCredentialTypes,
                )
                // `create()` bundles the default WASM matcher from library
                // assets, which intersects the peer's requested types with ours.
                val request = RegisterExportRequest.create(appContext, listOf(entry))
                ProviderEventsManager.create(appContext).registerExportAsync(
                    request,
                    cryptoExecutor,
                    object : CredentialManagerCallback<RegisterExportResponse, RegisterExportException> {
                        override fun onResult(result: RegisterExportResponse) {
                            val persisted =
                                ExportRegistry.persistEntryId(appContext, entryId)
                            Log.i(
                                TAG,
                                "credential export registered" +
                                    if (persisted) "" else " (nonce persist failed)",
                            )
                        }

                        override fun onError(e: RegisterExportException) {
                            // Typically RegisterExportProviderConfigurationException
                            // on OS tiers without the transfer framework. The old
                            // nonce stays persisted, matching what the system
                            // still holds from the previous registration.
                            Log.w(TAG, "export registration refused: ${e.javaClass.simpleName}")
                        }
                    },
                )
            } catch (e: Throwable) {
                Log.w(TAG, "credential export registration unavailable", e)
            }
        }
    }

    /**
     * Runs the system-mediated transfer *into* NexxPass: the selector lists
     * every installed provider with a registered export entry, and the
     * chosen one hands back a FIDO CXF document. Completes the Dart future
     * with the CXF JSON string, `null` when the user dismisses the
     * selector, or a coded error otherwise.
     */
    private fun startCredentialTransferImport(channelResult: MethodChannel.Result) {
        try {
            val manager = ProviderEventsManager.create(this)
            val request = ImportCredentialsRequest(
                transferCredentialTypes,
                setOf(KnownExtensions.KNOWN_EXTENSION_SHARED),
            )
            manager.importCredentialsAsync(
                this,
                request,
                null,
                cryptoExecutor,
                object :
                    CredentialManagerCallback<ProviderImportCredentialsResponse, ImportCredentialsException> {
                    override fun onResult(result: ProviderImportCredentialsResponse) {
                        // The response wraps the exporter's CXF document; the
                        // exporter's identity rides along for provenance but
                        // the Rust parser never trusts it (it reads
                        // `exporterRpId` from the document itself).
                        val cxf = result.response.responseJson
                        if (cxf.length > 50 * 1024 * 1024) {
                            mainHandler.post {
                                channelResult.error(
                                    "payload_too_large",
                                    "Transferred credential file exceeds 50 MB limit.",
                                    null,
                                )
                            }
                            return
                        }
                        mainHandler.post { channelResult.success(cxf) }
                    }

                    override fun onError(e: ImportCredentialsException) {
                        mainHandler.post {
                            when (e) {
                                // Dismissed selector — not an error.
                                is ImportCredentialsCancellationException ->
                                    channelResult.success(null)
                                is ImportCredentialsNoExportOptionException ->
                                    channelResult.error(
                                        "no_exporter",
                                        "No other password manager offered an export.",
                                        null,
                                    )
                                else -> channelResult.error(
                                    "import_failed",
                                    e.message ?: "Credential transfer failed.",
                                    e.javaClass.simpleName,
                                )
                            }
                        }
                    }
                },
            )
        } catch (e: Throwable) {
            Log.w(TAG, "credential transfer import unavailable", e)
            channelResult.error("import_unavailable", e.message, e.javaClass.simpleName)
        }
    }

    // ── Channels ────────────────────────────────────────────────────────────

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // AGENTS2 §4 & AGENTS §19: Block screen capture and prevent switcher
        // leaks by default. Flutter can toggle this via the platform channel.
        applySecureFlag(true)
        window.decorView.filterTouchesWhenObscured = true
        handlePasskeyIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handlePasskeyIntent(intent)
    }

    /**
     * Kick off a passkey ceremony when the credential-provider trampoline
     * launched us ([NexxPassCredentialProviderService.ACTION_PASSKEY_FLOW]).
     *
     * The request itself was decoded and stashed by
     * [com.nexxserve.nexxpass.passkey.PasskeyTrampolineActivity]; we hand it
     * to Flutter, which runs the ceremony (unlock / picker / biometric / Rust
     * core) and calls back into [passkeyChannel] to deliver the result to the
     * credential framework.
     */
    private fun handlePasskeyIntent(intent: Intent?) {
        if (intent?.action != NexxPassCredentialProviderService.ACTION_PASSKEY_FLOW) return
        // A null here means a replayed or stale intent (the store is drained
        // on read) — nothing to do, and nothing to leak.
        val request = PasskeyRequestStore.take() ?: return
        activePasskeyRequest = request
        invokePasskeyRequestOnDart(request, attempt = 0)
    }

    /**
     * Invoke `onPasskeyRequest` on the Dart side, retrying until the handler
     * answers.
     *
     * On a cold start the trampoline can hand us the request before the engine
     * has finished booting; the Dart handler registers only once Dart is up,
     * and an unanswered invoke would silently drop the ceremony and leave the
     * relying party waiting. Retrying is safe: the invoke is idempotent from
     * Dart's point of view (it re-reads the same request), and the attempt cap
     * turns a genuinely dead engine into a clean cancellation.
     */
    private fun invokePasskeyRequestOnDart(request: PendingPasskeyRequest, attempt: Int) {
        val channel = passkeyChannel
        if (channel == null) {
            // configureFlutterEngine has not run yet — retry shortly.
            if (attempt < MAX_PASSKEY_INVOKE_RETRIES) {
                mainHandler.postDelayed(
                    { invokePasskeyRequestOnDart(request, attempt + 1) },
                    PASSKEY_INVOKE_RETRY_DELAY_MS,
                )
            }
            return
        }
        val args = buildMap<String, Any?> {
            put("flow", request.flow.kind)
            put("requestJson", request.requestJson)
            put("origin", request.origin)
            put("rpId", request.rpId)
            put("callingPackage", request.callingPackage)
            if (request.clientDataHash != null) {
                put("clientDataHash", request.clientDataHash)
            }
            if (request.flow is PasskeyFlow.GetAssertion) {
                put("credentialId", (request.flow as PasskeyFlow.GetAssertion).credentialId)
            }
        }
        channel.invokeMethod("onPasskeyRequest", args, object : MethodChannel.Result {
            override fun success(result: Any?) {
                // Dart has taken ownership of the ceremony; the rest of the
                // flow arrives through the complete* callbacks below.
            }

            override fun error(code: String, message: String?, details: Any?) {
                retryPasskeyInvoke(request, attempt)
            }

            override fun notImplemented() {
                retryPasskeyInvoke(request, attempt)
            }
        })
    }

    private fun retryPasskeyInvoke(request: PendingPasskeyRequest, attempt: Int) {
        if (attempt >= MAX_PASSKEY_INVOKE_RETRIES) {
            // Give up: report a cancellation so the waiting relying party gets
            // a clean "user cancelled" instead of hanging until its timeout.
            val flow = activePasskeyRequest?.flow
            activePasskeyRequest = null
            when (flow) {
                is PasskeyFlow.Create ->
                    PasskeyCompletionManager.completeCreateError(this, "Passkey handler unavailable")
                else ->
                    PasskeyCompletionManager.completeGetError(this, "Passkey handler unavailable")
            }
            return
        }
        mainHandler.postDelayed(
            { invokePasskeyRequestOnDart(request, attempt + 1) },
            PASSKEY_INVOKE_RETRY_DELAY_MS,
        )
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        com.nexxserve.nexxpass.sync.BackgroundSync.attach(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
        deviceLockChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nexxserve.nexxpass/device_lock"
        )
        if (screenOffReceiver == null) {
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    if (intent?.action == Intent.ACTION_SCREEN_OFF) {
                        mainHandler.post {
                            try {
                                deviceLockChannel?.invokeMethod("onDeviceLocked", null)
                            } catch (_: Exception) {}
                        }
                    }
                }
            }
            screenOffReceiver = receiver
            ContextCompat.registerReceiver(
                this,
                receiver,
                IntentFilter(Intent.ACTION_SCREEN_OFF),
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nexxserve.nexxpass/platform"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecureFlag" -> {
                    secureEnabled = call.argument<Boolean>("enabled") ?: true
                    applySecureFlag(secureEnabled)
                    result.success(null)
                }
                "setSensitiveClip" -> {
                    val text = call.argument<String>("text")
                    val timeoutMs = call.argument<Number>("timeoutMs")?.toLong()
                    if (text != null) setSensitiveClip(text, timeoutMs)
                    result.success(null)
                }
                "clearSensitiveClip" -> {
                    clearSensitiveClip()
                    result.success(null)
                }
                // Export one decrypted attachment (already fetched through the
                // Rust bridge) into the user's Downloads collection. The
                // bytes are written in a background thread; the vault itself
                // stays encrypted at rest.
                "saveToDownloads" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val filename = call.argument<String>("filename") ?: "attachment"
                    val mime = call.argument<String>("mime")
                        ?: "application/octet-stream"
                    if (bytes == null) {
                        result.error("bad_args", "bytes are required", null)
                    } else {
                        offMainThread(
                            work = { saveToDownloads(bytes, filename, mime) },
                            onSuccess = { result.success(it) },
                            onFailure = {
                                result.error("save_failed", "Could not save the file", null)
                            }
                        )
                    }
                }
                // Credentials Transfer API (CXP/CXF): register NexxPass as an
                // export source other providers can pull from, or pull a CXF
                // document out of a peer provider via the system selector.
                // See docs/credential-transfer.md.
                "registerCredentialExport" -> {
                    registerCredentialExport()
                    result.success(null)
                }
                "importFromProvider" -> startCredentialTransferImport(result)
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nexxserve.nexxpass/secure_storage"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "writeSecure" -> {
                    val key = call.argument<String>("key")
                    val value = call.argument<String>("value")
                    if (key == null || value == null) {
                        result.error("bad_args", "key and value required", null)
                    } else {
                        offMainThread(
                            work = { SecureStorageHelper.putString(applicationContext, key, value) },
                            onSuccess = { result.success(it) },
                            onFailure = { result.error("write_failed", it.message, null) }
                        )
                    }
                }
                "readSecure" -> {
                    val key = call.argument<String>("key")
                    if (key == null) {
                        result.error("bad_args", "key required", null)
                    } else {
                        offMainThread(
                            work = { SecureStorageHelper.getString(applicationContext, key) },
                            onSuccess = { result.success(it) },
                            onFailure = { result.error("read_failed", it.message, null) }
                        )
                    }
                }
                "deleteSecure" -> {
                    val key = call.argument<String>("key")
                    if (key == null) {
                        result.error("bad_args", "key required", null)
                    } else {
                        offMainThread(
                            work = { SecureStorageHelper.remove(applicationContext, key) },
                            onSuccess = { result.success(it) },
                            onFailure = { result.error("delete_failed", it.message, null) }
                        )
                    }
                }
                "clearSecure" -> {
                    offMainThread(
                        work = { SecureStorageHelper.clear(applicationContext) },
                        onSuccess = { result.success(it) },
                        onFailure = { result.error("clear_failed", it.message, null) }
                    )
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nexxserve.nexxpass/autofill_host"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                // `hasEnabledAutofillServices()` is a binder call into the system
                // server — cheap, but no reason to hold the UI thread for it.
                "isActive" -> offMainThread(
                    work = { isActiveAutofillService() },
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("denied", "Autofill query failed", null) }
                )
                "isFillEnabled" -> result.success(autofillPrefs.getBoolean(
                    NexxPassAutofillService.PREF_FILL_ENABLED, true
                ))
                "setFillEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    autofillPrefs.edit()
                        .putBoolean(NexxPassAutofillService.PREF_FILL_ENABLED, enabled)
                        .apply()
                    result.success(null)
                }
                "isSaveOffersEnabled" -> result.success(autofillPrefs.getBoolean(
                    NexxPassAutofillService.PREF_SAVE_ENABLED, true
                ))
                "setSaveOffersEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    autofillPrefs.edit()
                        .putBoolean(NexxPassAutofillService.PREF_SAVE_ENABLED, enabled)
                        .apply()
                    result.success(null)
                }
                "isInlineSuggestions" -> result.success(autofillPrefs.getBoolean(
                    NexxPassAutofillService.PREF_INLINE_SUGGESTIONS, true
                ))
                "setInlineSuggestions" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    autofillPrefs.edit()
                        .putBoolean(NexxPassAutofillService.PREF_INLINE_SUGGESTIONS, enabled)
                        .apply()
                    result.success(null)
                }
                "getExcludedPackages" -> {
                    val list = NexxPassAutofillService.excludedPackages(this).sorted()
                    result.success(list)
                }
                "setExcludedPackages" -> {
                    val raw = call.argument<List<String>>("packages") ?: emptyList()
                    val normalized = raw
                        .mapNotNull {
                            com.nexxserve.nexxpass.autofill.AutofillSkipList.normalizePackageName(it)
                        }
                        .toSet()
                    autofillPrefs.edit()
                        .putStringSet(NexxPassAutofillService.PREF_EXCLUDED_PACKAGES, normalized)
                        .apply()
                    result.success(normalized.sorted())
                }
                "listInstalledApps" -> offMainThread(
                    work = {
                        val pm = packageManager
                        val launchIntent = Intent(Intent.ACTION_MAIN).apply {
                            addCategory(Intent.CATEGORY_LAUNCHER)
                        }
                        val selfPkg = applicationContext.packageName
                        pm.queryIntentActivities(launchIntent, 0)
                            .mapNotNull { info ->
                                val pkg = info.activityInfo?.packageName ?: return@mapNotNull null
                                if (pkg == selfPkg) return@mapNotNull null
                                val label = info.loadLabel(pm)?.toString()?.trim().orEmpty()
                                mapOf(
                                    "packageName" to pkg,
                                    "label" to if (label.isNotEmpty()) label else pkg,
                                )
                            }
                            .distinctBy { it["packageName"] }
                            .sortedBy { it["label"]?.lowercase() }
                    },
                    onSuccess = { result.success(it) },
                    onFailure = { result.success(emptyList<Map<String, String>>()) }
                )
                "openSettings" -> {
                    openAutofillSettings()
                    result.success(null)
                }
                // Content-provider queries into other apps: off the main thread.
                "browserAutofillStatus" -> offMainThread(
                    work = {
                        com.nexxserve.nexxpass.autofill.BrowserAutofillStatus.check(this).map {
                            mapOf(
                                "package" to it.browser.packageName,
                                "label" to it.browser.label,
                                "usesAutofillService" to it.usesAutofillService,
                            )
                        }
                    },
                    onSuccess = { result.success(it) },
                    onFailure = { result.success(emptyList<Map<String, Any>>()) }
                )
                "openBrowserAutofillSettings" -> {
                    val pkg = call.argument<String>("package").orEmpty()
                    result.success(
                        com.nexxserve.nexxpass.autofill.BrowserAutofillStatus.openSettings(this, pkg)
                    )
                }
                // Reading the queue decrypts with KeystorePrefs, which may
                // make its Keystore key (and migrate old data) on first use.
                "drainPendingSaves" -> offMainThread(
                    work = {
                        com.nexxserve.nexxpass.autofill.EncryptedPrefsHelper
                            .drainPendingSaves(this)
                    },
                    onSuccess = { result.success(it) },
                    onFailure = {
                        result.error("denied", "Pending save drain failed", null)
                    }
                )
                // Writing back has the same Keystore cost as draining — and is
                // how a capture that was drained but not confirmed (or could
                // not be written) is preserved for a later confirmation.
                "addPendingSave" -> {
                    val json = call.argument<String>("json")
                    if (json.isNullOrEmpty()) {
                        result.error("denied", "Missing pending save", null)
                    } else {
                        offMainThread(
                            work = {
                                com.nexxserve.nexxpass.autofill.EncryptedPrefsHelper
                                    .addPendingSave(this, json)
                            },
                            onSuccess = { result.success(null) },
                            onFailure = {
                                result.error("denied", "Pending save enqueue failed", null)
                            }
                        )
                    }
                }
                "isAutofillUnlock" -> {
                    result.success(AutofillSession.active)
                }
                "shouldSuppressAutoLock" -> {
                    // The auto-lock asks this, not `isAutofillUnlock`: an
                    // unlock activity in the foreground (active) *or* a live
                    // autofill flow (the window a fill request or cascade
                    // unlock opened) both mean "the vault is being used for
                    // a login right now — defer, then retry".
                    result.success(
                        AutofillSession.active || AutofillSession.isFlowWindowOpen()
                    )
                }
                "finishAutofillUnlock" -> {
                    setResult(RESULT_OK, Intent())
                    finish()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nexxserve.nexxpass/biometric"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isAvailable" -> result.success(isBiometricAvailable())
                // Touches the Keystore (and lazily loads it on first call).
                "isEnrolled" -> offMainThread(
                    work = { keystore.containsAlias(BIOMETRIC_ALIAS) },
                    onSuccess = { result.success(it) },
                    onFailure = {
                        result.error(
                            "denied",
                            "Keystore access failed: ${it.javaClass.simpleName}",
                            null
                        )
                    }
                )
                "enroll" -> {
                    val secret = extractByteArray(call, "secret")
                    val allowDeviceCredential =
                        call.argument<Boolean>("allowDeviceCredential") ?: false
                    if (secret == null) {
                        result.error("denied", "Missing secret", null)
                    } else {
                        enrollSecret(secret, allowDeviceCredential, result)
                    }
                }
                "unlock" -> {
                    val iv = extractByteArray(call, "iv")
                    val wrapped = extractByteArray(call, "wrappedSecret")
                    if (iv == null || wrapped == null) {
                        result.error("denied", "Missing ciphertext", null)
                    } else {
                        unlockSecret(iv, wrapped, result)
                    }
                }
                // Bare user verification for the passkey ceremony: a
                // biometric prompt with no crypto object, proving a human is
                // present. Touches no key material.
                "verify" -> verifyUser(result)
                "destroy" -> offMainThread(
                    work = { destroyKey() },
                    onSuccess = { result.success(null) },
                    onFailure = { result.success(null) }
                )
                else -> result.notImplemented()
            }
        }

        // Passkey (credential provider) channel.
        //
        // Flutter runs the ceremony end to end — unlock UI, credential picker,
        // biometric verification, Rust core — and calls back into these
        // handlers to deliver the result to the credential framework. Each
        // complete* handler stashes the response on the activity result the
        // trampoline promised, then finishes: from here the framework takes
        // over.
        passkeyChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nexxserve.nexxpass/passkey"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "completeGetEntries" -> {
                        val request = activePasskeyRequest
                        if (request == null) {
                            result.error("passkey", "No active passkey request", null)
                            return@setMethodCallHandler
                        }
                        val entries = call.argument<List<Map<String, Any?>>>("entries")
                        activePasskeyRequest = null
                        PasskeyCompletionManager.completeGetEntriesFromDescriptors(
                            this, request, entries ?: emptyList(),
                        )
                        result.success(null)
                    }
                    "completeGetAssertion" -> {
                        val responseJson = call.argument<String>("responseJson")
                        if (responseJson.isNullOrEmpty()) {
                            result.error("passkey", "Missing responseJson", null)
                            return@setMethodCallHandler
                        }
                        activePasskeyRequest = null
                        PasskeyCompletionManager.completeAssertion(this, responseJson)
                        result.success(null)
                    }
                    "completeCreate" -> {
                        val responseJson = call.argument<String>("responseJson")
                        if (responseJson.isNullOrEmpty()) {
                            result.error("passkey", "Missing responseJson", null)
                            return@setMethodCallHandler
                        }
                        activePasskeyRequest = null
                        PasskeyCompletionManager.completeCreate(this, responseJson)
                        result.success(null)
                    }
                    "cancelPasskey" -> {
                        val request = activePasskeyRequest
                        activePasskeyRequest = null
                        when (request?.flow) {
                            is PasskeyFlow.Create ->
                                PasskeyCompletionManager.completeCreateCancelled(this)
                            is PasskeyFlow.GetAssertion ->
                                PasskeyCompletionManager.completeAssertionCancelled(this)
                            else ->
                                PasskeyCompletionManager.completeGetCancelled(this)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // Share this engine with the AutofillService: it runs in the same
        // process and can reach the Rust bridge through this Dart isolate.
        FlutterEngineCache.getInstance().put(
            NexxPassAutofillService.ENGINE_ID, flutterEngine
        )
    }

    override fun cleanUpFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        com.nexxserve.nexxpass.sync.BackgroundSync.detach()
        FlutterEngineCache.getInstance().remove(NexxPassAutofillService.ENGINE_ID)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // ── Autofill (Task 4) ────────────────────────────────────────────────────

    private val autofillPrefs: SharedPreferences by lazy {
        getSharedPreferences(NexxPassAutofillService.PREF_FILE, Context.MODE_PRIVATE)
    }

    /** Whether NexxPass is the device's active autofill provider. */
    private fun isActiveAutofillService(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val manager = getSystemService(AutofillManager::class.java) ?: return false
        return manager.hasEnabledAutofillServices()
    }

    /** Open Android Settings > Autofill so the user can pick NexxPass. */
    private fun openAutofillSettings() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val intent = Intent(Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE).apply {
            data = Uri.parse("package:$packageName")
        }
        try {
            startActivity(intent)
        } catch (_: Exception) {
            // Fall back to the generic settings for the app.
            try {
                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$packageName")
                })
            } catch (_: Exception) {
                // Nothing else to do.
            }
        }
    }

    // ── FLAG_SECURE / clipboard (unchanged from AGENTS2) ───────────────────

    private fun applySecureFlag(enabled: Boolean) {
        runOnUiThread {
            val flags = WindowManager.LayoutParams.FLAG_SECURE
            if (enabled) {
                window.addFlags(flags)
            } else {
                window.clearFlags(flags)
            }
        }
    }

    private var clipboardClearRunnable: Runnable? = null

    // Writes to the clipboard with ClipDescription.EXTRA_IS_SENSITIVE so the
    // value is hidden from previews and insensitive consumers on Android 13+
    // (Google Pixel) and Samsung One UI (API 26+).
    // If [timeoutMs] is provided, schedules:
    // 1. In-process Handler callback for instant wipe while the app remains alive.
    // 2. AlarmManager exact wakeup alarm to ClipboardClearReceiver to ensure wipe
    //    even if the Android OS kills this process while backgrounded.
    private fun setSensitiveClip(text: String, timeoutMs: Long? = null) {
        cancelScheduledClipboardClear()

        val clip = ClipData.newPlainText("NexxPass", text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            clip.description.extras = PersistableBundle().apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                }
                putBoolean("android.content.extra.IS_SENSITIVE", true)
            }
        }
        val clipboard = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(clip)

        if (timeoutMs != null && timeoutMs > 0) {
            val r = Runnable {
                clearSensitiveClip()
            }
            clipboardClearRunnable = r
            mainHandler.postDelayed(r, timeoutMs)

            scheduleAlarmManagerClear(timeoutMs)
        }
    }

    private fun scheduleAlarmManagerClear(timeoutMs: Long) {
        val alarmManager = getSystemService(ALARM_SERVICE) as? AlarmManager ?: return
        val intent = Intent(this, ClipboardClearReceiver::class.java).apply {
            action = ClipboardClearReceiver.ACTION_CLEAR_CLIPBOARD
        }
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getBroadcast(
            this,
            ClipboardClearReceiver.ALARM_REQUEST_CODE,
            intent,
            flags
        )
        val triggerAt = SystemClock.elapsedRealtime() + timeoutMs

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (alarmManager.canScheduleExactAlarms()) {
                    alarmManager.setExactAndAllowWhileIdle(
                        AlarmManager.ELAPSED_REALTIME_WAKEUP,
                        triggerAt,
                        pendingIntent
                    )
                } else {
                    Log.w(TAG, "Cannot schedule exact alarm (permission not granted); falling back to setAndAllowWhileIdle")
                    alarmManager.setAndAllowWhileIdle(
                        AlarmManager.ELAPSED_REALTIME_WAKEUP,
                        triggerAt,
                        pendingIntent
                    )
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                alarmManager.setExactAndAllowWhileIdle(
                    AlarmManager.ELAPSED_REALTIME_WAKEUP,
                    triggerAt,
                    pendingIntent
                )
            } else {
                alarmManager.setExact(
                    AlarmManager.ELAPSED_REALTIME_WAKEUP,
                    triggerAt,
                    pendingIntent
                )
            }
        } catch (se: SecurityException) {
            Log.w(TAG, "SecurityException scheduling exact alarm; falling back to setAndAllowWhileIdle: ${se.message}")
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    alarmManager.setAndAllowWhileIdle(
                        AlarmManager.ELAPSED_REALTIME_WAKEUP,
                        triggerAt,
                        pendingIntent
                    )
                } else {
                    alarmManager.set(
                        AlarmManager.ELAPSED_REALTIME_WAKEUP,
                        triggerAt,
                        pendingIntent
                    )
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to schedule fallback clipboard clear alarm", e)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Unexpected error scheduling clipboard clear alarm", e)
        }
    }

    private fun cancelScheduledClipboardClear() {
        clipboardClearRunnable?.let { mainHandler.removeCallbacks(it) }
        clipboardClearRunnable = null

        try {
            val alarmManager = getSystemService(ALARM_SERVICE) as? AlarmManager ?: return
            val intent = Intent(this, ClipboardClearReceiver::class.java).apply {
                action = ClipboardClearReceiver.ACTION_CLEAR_CLIPBOARD
            }
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_NO_CREATE
            }
            val pendingIntent = PendingIntent.getBroadcast(
                this,
                ClipboardClearReceiver.ALARM_REQUEST_CODE,
                intent,
                flags
            )
            if (pendingIntent != null) {
                alarmManager.cancel(pendingIntent)
                pendingIntent.cancel()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to cancel clipboard clear alarm", e)
        }
    }

    // Clears the primary clip natively using clearPrimaryClip() (API 28+).
    // This removes the clip cleanly without leaving an empty string entry
    // in Samsung One UI clipboard history or triggering an empty preview on Pixel.
    private fun clearSensitiveClip() {
        cancelScheduledClipboardClear()

        try {
            val clipboard = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
            val desc = clipboard.primaryClipDescription
            if (desc?.label?.toString() == "NexxPass") {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    clipboard.clearPrimaryClip()
                } else {
                    clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
                }
            }
        } catch (_: Exception) {}
    }

    // ── Biometric enrolment / unlock (Task 3) ───────────────────────────────

    private companion object {
        const val TAG = "NexxPass.MainActivity"
        const val BIOMETRIC_ALIAS = "com.nexxserve.nexxpass.biometric_v1"
        const val KEYSTORE_PROVIDER = "AndroidKeyStore"

        /** How long to wait between `onPasskeyRequest` invoke retries. */
        const val PASSKEY_INVOKE_RETRY_DELAY_MS = 200L

        /**
         * Give up (and report a cancellation) after this many invoke attempts.
         * 25 × 200 ms = 5 s, comfortably longer than a cold engine boot.
         */
        const val MAX_PASSKEY_INVOKE_RETRIES = 25
    }

    private val keystore: KeyStore by lazy {
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    }

    /** True when the device has an enrolled Class 3 (BIOMETRIC_STRONG) authenticator. */
    private fun hasStrongBiometric(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val bm = getSystemService(BiometricManager::class.java) ?: return false
            return bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
                BiometricManager.BIOMETRIC_SUCCESS
        }
        @Suppress("DEPRECATION")
        val fm = getSystemService(Context.FINGERPRINT_SERVICE) as? FingerprintManager
        @Suppress("DEPRECATION")
        return fm?.isHardwareDetected == true && fm.hasEnrolledFingerprints()
    }

    /**
     * Device can authenticate a Keystore-backed quick-unlock key or user
     * verification prompt: Class 3 biometric (`BIOMETRIC_STRONG`), or on
     * API 30+ a device credential (`DEVICE_CREDENTIAL`). Class 2 / weak
     * biometrics alone are rejected because Android Keystore keys cannot be
     * unlocked by `BIOMETRIC_WEAK`.
     */
    private fun isBiometricAvailable(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        if (hasStrongBiometric()) return true

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bm = getSystemService(BiometricManager::class.java) ?: return false
            val cred = bm.canAuthenticate(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            )
            return cred == BiometricManager.BIOMETRIC_SUCCESS
        }

        return false
    }

    /** Delete any existing biometric key, then (re)generate one.
     *  Tries StrongBox first if the device supports it, falling back to
     *  TEE / software Keystore. */
    private fun ensureFreshKey(allowDeviceCredential: Boolean) {
        if (keystore.containsAlias(BIOMETRIC_ALIAS)) {
            keystore.deleteEntry(BIOMETRIC_ALIAS)
        }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
        val builder = KeyGenParameterSpec.Builder(
            BIOMETRIC_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setInvalidatedByBiometricEnrollment(true)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val authenticators = if (allowDeviceCredential) {
                KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL
            } else {
                KeyProperties.AUTH_BIOMETRIC_STRONG
            }
            builder.setUserAuthenticationParameters(0, authenticators)
        } else {
            builder.setUserAuthenticationRequired(true)
        }

        // Try StrongBox if available (hardware-backed secure element).
        val useStrongBox = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            packageManager.hasSystemFeature("android.hardware.strongbox_keystore")
        } else false

        if (useStrongBox) {
            try {
                builder.setIsStrongBoxBacked(true)
                gen.init(builder.build())
                gen.generateKey()
                return
            } catch (e: Exception) {
                // StrongBox unavailable — fall through to TEE.
                if (keystore.containsAlias(BIOMETRIC_ALIAS)) {
                    keystore.deleteEntry(BIOMETRIC_ALIAS)
                }
            }
        }

        gen.init(builder.build())
        gen.generateKey()
    }

    private fun loadBiometricKey(): SecretKey {
        if (!keystore.containsAlias(BIOMETRIC_ALIAS)) {
            throw KeyPermanentlyInvalidatedException("No biometric key stored")
        }
        @Suppress("deprecation")
        return keystore.getKey(BIOMETRIC_ALIAS, null) as SecretKey
    }

    private fun enrollSecret(
        secret: ByteArray,
        allowDeviceCredential: Boolean,
        result: MethodChannel.Result
    ) {
        // On a device with no Class 3 biometric (e.g. PIN/pattern only or
        // Class 2 biometric + PIN on API 30+), the Keystore key must permit
        // DEVICE_CREDENTIAL or it can never be unlocked.
        val effectiveAllowDeviceCredential = allowDeviceCredential ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && !hasStrongBiometric())
        // Key generation and cipher setup hit the Keystore; keep them off the
        // UI thread.  The prompt itself must be shown on the UI thread, which
        // `offMainThread` guarantees by delivering onSuccess there.
        offMainThread(
            work = {
                ensureFreshKey(effectiveAllowDeviceCredential)
                Cipher.getInstance("AES/GCM/NoPadding").apply {
                    init(Cipher.ENCRYPT_MODE, loadBiometricKey())
                }
            },
            onSuccess = { cipher ->
                showBiometricPrompt(
                    subtitle = "Securely store your quick-unlock secret",
                    cipher = cipher,
                    allowDeviceCredential = effectiveAllowDeviceCredential,
                    onSuccess = { successCipher ->
                        try {
                            result.success(
                                mapOf(
                                    "keyAlias" to BIOMETRIC_ALIAS,
                                    "iv" to successCipher.iv,
                                    "wrappedSecret" to successCipher.doFinal(secret),
                                    "backing" to keyBacking(effectiveAllowDeviceCredential),
                                    "enrolledAt" to System.currentTimeMillis() / 1000,
                                )
                            )
                        } catch (e: Exception) {
                            result.error("denied", "Sealing failed: ${e.message}", null)
                        }
                    },
                    onError = { code, msg -> result.error(code, msg, null) }
                )
            },
            onFailure = {
                result.error("denied", "Key generation failed: ${it.message}", null)
            }
        )
    }

    private fun unlockSecret(
        iv: ByteArray,
        wrapped: ByteArray,
        result: MethodChannel.Result
    ) {
        // Keystore key load + cipher init are hardware round-trips; keep them
        // off the UI thread.  The prompt is shown from onSuccess, which runs on
        // the UI thread.
        offMainThread(
            work = {
                try {
                    val key = loadBiometricKey()
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
                        init(
                            Cipher.DECRYPT_MODE,
                            key,
                            GCMParameterSpec(128, iv)
                        )
                    }
                    Pair(cipher, isKeyDeviceCredentialAllowed(key))
                } catch (e: KeyPermanentlyInvalidatedException) {
                    // Key died because biometrics were re-enrolled or a security
                    // update landed. Tear down cleanly so the Flutter layer can
                    // re-enrol, then surface a distinguishable error.
                    destroyKey()
                    throw e
                }
            },
            onSuccess = { (cipher, allowDeviceCredential) ->
                showBiometricPrompt(
                    subtitle = "Unlock NexxPass",
                    cipher = cipher,
                    allowDeviceCredential = allowDeviceCredential,
                    onSuccess = { successCipher ->
                        try {
                            // S is handed to the Rust core, which zeroizes it.
                            result.success(successCipher.doFinal(wrapped))
                        } catch (e: Exception) {
                            result.error("denied", "Unwrap failed: ${e.message}", null)
                        }
                    },
                    onError = { code, msg -> result.error(code, msg, null) }
                )
            },
            onFailure = { e ->
                if (e is KeyPermanentlyInvalidatedException) {
                    result.error(
                        "invalidated",
                        "Your biometric key was invalidated by a device change. Re-enable quick unlock.",
                        null
                    )
                } else {
                    result.error("denied", "Cipher init failed: ${e.message}", null)
                }
            }
        )
    }

    /**
     * Bare user verification for the passkey ceremony.
     *
     * Shows a [BiometricPrompt] with no crypto object: nothing is sealed or
     * unsealed, the prompt only proves a human is present (WebAuthn
     * `userVerification`). A user dismissal is reported as `false`, not an
     * error — the ceremony treats it as "verification not obtained".
     */
    private fun verifyUser(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            result.success(false)
            return
        }
        val executor = ContextCompat.getMainExecutor(this)
        val prompt = BiometricPrompt(
            this,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    super.onAuthenticationError(errorCode, errString)
                    when (errorCode) {
                        BiometricPrompt.ERROR_USER_CANCELED,
                        BiometricPrompt.ERROR_NEGATIVE_BUTTON,
                        BiometricPrompt.ERROR_CANCELED ->
                            result.success(false)
                        else ->
                            result.error(
                                mapPromptError(errorCode, errString.toString()),
                                errString.toString(),
                                null,
                            )
                    }
                }

                override fun onAuthenticationSucceeded(
                    authenticationResult: BiometricPrompt.AuthenticationResult
                ) {
                    super.onAuthenticationSucceeded(authenticationResult)
                    result.success(true)
                }
            }
        )
        val builder = BiometricPrompt.PromptInfo.Builder()
            .setTitle("Verify it's you")
            .setSubtitle("Confirm it's you to continue")
            .setConfirmationRequired(false)
        val canUseDeviceCredential = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            getSystemService(BiometricManager::class.java)?.canAuthenticate(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            ) == BiometricManager.BIOMETRIC_SUCCESS
        if (canUseDeviceCredential) {
            builder.setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            )
        } else {
            builder
                .setAllowedAuthenticators(
                    BiometricManager.Authenticators.BIOMETRIC_STRONG
                )
                .setNegativeButtonText("Cancel")
        }
        try {
            prompt.authenticate(builder.build())
        } catch (e: Exception) {
            result.error("denied", "Failed to launch biometric prompt: ${e.message}", null)
        }
    }

    private fun showBiometricPrompt(
        subtitle: String,
        cipher: Cipher,
        allowDeviceCredential: Boolean = false,
        onSuccess: (Cipher) -> Unit,
        onError: (String, String) -> Unit
    ) {
        val executor = ContextCompat.getMainExecutor(this)
        val prompt = BiometricPrompt(
            this,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    super.onAuthenticationError(errorCode, errString)
                    onError(mapPromptError(errorCode, errString.toString()), errString.toString())
                }

                override fun onAuthenticationSucceeded(
                    result: BiometricPrompt.AuthenticationResult
                ) {
                    super.onAuthenticationSucceeded(result)
                    val successCipher = result.cryptoObject?.cipher
                    if (successCipher == null) {
                        onError("denied", "Prompt succeeded without a cipher")
                        return
                    }
                    onSuccess(successCipher)
                }
            }
        )

        val builder = BiometricPrompt.PromptInfo.Builder()
            .setTitle("NexxPass")
            .setSubtitle(subtitle)
            .setConfirmationRequired(false)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            if (allowDeviceCredential) {
                // When DEVICE_CREDENTIAL is used, setNegativeButtonText MUST NOT be called.
                builder.setAllowedAuthenticators(
                    android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    android.hardware.biometrics.BiometricManager.Authenticators.DEVICE_CREDENTIAL
                )
            } else {
                // When DEVICE_CREDENTIAL is not used, setNegativeButtonText is REQUIRED.
                builder.setAllowedAuthenticators(
                    android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG
                )
                builder.setNegativeButtonText("Cancel")
            }
        } else {
            @Suppress("DEPRECATION")
            builder.setNegativeButtonText("Cancel")
        }

        try {
            prompt.authenticate(
                builder.build(),
                BiometricPrompt.CryptoObject(cipher)
            )
        } catch (e: Exception) {
            onError("denied", "Failed to launch biometric prompt: ${e.message}")
        }
    }

    private fun mapPromptError(code: Int, message: String): String = when (code) {
        BiometricPrompt.ERROR_LOCKOUT,
        BiometricPrompt.ERROR_LOCKOUT_PERMANENT,
        BiometricPrompt.ERROR_TIMEOUT -> "lockout"
        BiometricPrompt.ERROR_HW_NOT_PRESENT,
        BiometricPrompt.ERROR_HW_UNAVAILABLE,
        BiometricPrompt.ERROR_NO_BIOMETRICS,
        BiometricPrompt.ERROR_NO_DEVICE_CREDENTIAL -> "not_available"
        BiometricPrompt.ERROR_USER_CANCELED,
        BiometricPrompt.ERROR_NEGATIVE_BUTTON -> "cancelled"
        BiometricPrompt.ERROR_CANCELED -> "cancelled"
        BiometricPrompt.ERROR_SECURITY_UPDATE_REQUIRED -> "invalidated"
        else -> "denied"
    }

    private fun isKeyDeviceCredentialAllowed(key: SecretKey): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val factory = KeyFactory.getInstance(key.algorithm, KEYSTORE_PROVIDER)
                val info = factory.getKeySpec(key, android.security.keystore.KeyInfo::class.java)
                if ((info.userAuthenticationType and android.security.keystore.KeyProperties.AUTH_DEVICE_CREDENTIAL) != 0) {
                    return true
                }
            } catch (_: Exception) {}
        }
        return false
    }

    /** Strongbox / hardware / software / device_credential backing of the Keystore key. */
    private fun keyBacking(allowDeviceCredential: Boolean = false): String = try {
        val key = loadBiometricKey()
        if (allowDeviceCredential || isKeyDeviceCredentialAllowed(key)) {
            "device_credential"
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val factory = KeyFactory.getInstance(key.algorithm, KEYSTORE_PROVIDER)
            val info = factory.getKeySpec(key, android.security.keystore.KeyInfo::class.java)
            when {
                !info.isInsideSecureHardware() -> "software"
                else -> "hardware"
            }
        } else "software"
    } catch (_: Exception) {
        if (allowDeviceCredential) "device_credential" else "unknown"
    }

    private fun destroyKey() {
        try {
            if (keystore.containsAlias(BIOMETRIC_ALIAS)) {
                keystore.deleteEntry(BIOMETRIC_ALIAS)
            }
        } catch (_: Exception) {
            // Best effort — Rust clears biometric_meta regardless.
        }
    }

    private fun extractByteArray(call: MethodCall, key: String): ByteArray? {
        val raw = call.argument<Any>(key) ?: return null
        return when (raw) {
            is ByteArray -> raw
            is List<*> -> ByteArray(raw.size) { (raw[it] as Number).toByte() }
            else -> null
        }
    }

    private fun List<Int>.toByteArray(): ByteArray =
        ByteArray(size) { this[it].toByte() }
}