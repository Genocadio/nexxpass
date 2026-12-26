package com.nexxserve.nexxpass

import com.nexxserve.nexxpass.autofill.AutofillEngineManager
import com.nexxserve.nexxpass.autofill.AutofillPrefs
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.autofill.AutofillManager
import androidx.annotation.NonNull
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import com.nexxserve.nexxpass.autofill.AutofillSession
import com.nexxserve.nexxpass.security.SecureStorageHelper
import com.nexxserve.nexxpass.transfer.CredentialTransferBridge
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

/**
 * Main NexxPass activity: hosts the Flutter engine and wires its platform
 * channels to focused helpers.
 *
 *  - `com.nexxserve.nexxpass/platform`: FLAG_SECURE ([PlatformSecurityHelper]),
 *    sensitive clipboard ([ClipboardChannelHandler]), attachment export and
 *    credential transfer ([CredentialTransferBridge]).
 *  - `com.nexxserve.nexxpass/biometric`: Keystore-backed biometric secret
 *    seal/unseal ([BiometricChannelHandler]).
 *  - `secure_storage`, `autofill_host` and `device_lock` channels, handled
 *    inline here. Passkeys never come through here: the credential provider's
 *    [com.nexxserve.nexxpass.passkey.PasskeyTrampolineActivity] runs them.
 *
 * Extends [FlutterFragmentActivity] because [BiometricPrompt] requires a
 * FragmentActivity (androidx.biometric).
 */
class MainActivity : FlutterFragmentActivity() {

    private var secureEnabled = true

    private var deviceLockChannel: MethodChannel? = null
    private var screenOffReceiver: BroadcastReceiver? = null

    private val security = PlatformSecurityHelper(this)
    private val clipboard = ClipboardChannelHandler(this, security.mainHandler)
    private val biometric = BiometricChannelHandler(this, security)
    private val credentialTransfer = CredentialTransferBridge(this, security)

    override fun onDestroy() {
        screenOffReceiver?.let { receiver ->
            try {
                unregisterReceiver(receiver)
            } catch (_: IllegalArgumentException) {}
        }
        screenOffReceiver = null
        deviceLockChannel = null
        security.shutdown()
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

    // ── Channels ────────────────────────────────────────────────────────────

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // AGENTS2 §4 & AGENTS §19: Block screen capture and prevent switcher
        // leaks by default. Flutter can toggle this via the platform channel.
        security.applySecureFlag(true)
        window.decorView.filterTouchesWhenObscured = true
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        com.nexxserve.nexxpass.security.DeviceKeyChannel.register(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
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
                        security.mainHandler.post {
                            try {
                                val ch = deviceLockChannel
                                if (ch != null) {
                                    ch.invokeMethod("onDeviceLocked", null)
                                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                    com.nexxserve.nexxpass.autofill.AutofillEngineManager
                                        .notifyDeviceLocked()
                                }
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
                    security.applySecureFlag(secureEnabled)
                    result.success(null)
                }
                "setSensitiveClip" -> {
                    val text = call.argument<String>("text")
                    val timeoutMs = call.argument<Number>("timeoutMs")?.toLong()
                    if (text != null) clipboard.setSensitiveClip(text, timeoutMs)
                    result.success(null)
                }
                "clearSensitiveClip" -> {
                    clipboard.clearSensitiveClip()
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
                        security.offMainThread(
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
                    credentialTransfer.registerCredentialExport()
                    result.success(null)
                }
                "importFromProvider" -> credentialTransfer.startCredentialTransferImport(result)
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
                        security.offMainThread(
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
                        security.offMainThread(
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
                        security.offMainThread(
                            work = { SecureStorageHelper.remove(applicationContext, key) },
                            onSuccess = { result.success(it) },
                            onFailure = { result.error("delete_failed", it.message, null) }
                        )
                    }
                }
                "clearSecure" -> {
                    security.offMainThread(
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
                "isActive" -> security.offMainThread(
                    work = { isActiveAutofillService() },
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("denied", "Autofill query failed", null) }
                )
                "isFillEnabled" -> result.success(autofillPrefs.getBoolean(
                    AutofillPrefs.PREF_FILL_ENABLED, true
                ))
                "setFillEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    autofillPrefs.edit()
                        .putBoolean(AutofillPrefs.PREF_FILL_ENABLED, enabled)
                        .apply()
                    result.success(null)
                }
                "isSaveOffersEnabled" -> result.success(autofillPrefs.getBoolean(
                    AutofillPrefs.PREF_SAVE_ENABLED, true
                ))
                "setSaveOffersEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    autofillPrefs.edit()
                        .putBoolean(AutofillPrefs.PREF_SAVE_ENABLED, enabled)
                        .apply()
                    result.success(null)
                }
                "isInlineSuggestions" -> result.success(autofillPrefs.getBoolean(
                    AutofillPrefs.PREF_INLINE_SUGGESTIONS, true
                ))
                "setInlineSuggestions" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    autofillPrefs.edit()
                        .putBoolean(AutofillPrefs.PREF_INLINE_SUGGESTIONS, enabled)
                        .apply()
                    result.success(null)
                }
                "getExcludedPackages" -> {
                    val list = AutofillPrefs.legacyExcludedPackages(this).sorted()
                    result.success(list)
                }
                "setBlockedSites" -> {
                    val sites = call.argument<List<String>>("sites") ?: emptyList()
                    com.nexxserve.nexxpass.autofill.AutofillPrefs.setBlockedSites(this, sites)
                    result.success(null)
                }
                "setExcludedPackages" -> {
                    val raw = call.argument<List<String>>("packages") ?: emptyList()
                    val normalized = raw
                        .mapNotNull {
                            com.nexxserve.nexxpass.autofill.AutofillSkipList.normalizePackageName(it)
                        }
                        .toSet()
                    autofillPrefs.edit()
                        .putStringSet(AutofillPrefs.PREF_EXCLUDED_PACKAGES, normalized)
                        .apply()
                    result.success(normalized.sorted())
                }
                "listInstalledApps" -> security.offMainThread(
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
                "browserAutofillStatus" -> security.offMainThread(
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
                "drainPendingSaves" -> security.offMainThread(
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
                        security.offMainThread(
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

        biometric.register(flutterEngine.dartExecutor.binaryMessenger)

        // Share this engine with the AutofillService: it runs in the same
        // process and can reach the Rust bridge through this Dart isolate.
        FlutterEngineCache.getInstance().put(
            AutofillEngineManager.ENGINE_ID, flutterEngine
        )
    }

    override fun cleanUpFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        com.nexxserve.nexxpass.sync.BackgroundSync.detach()
        FlutterEngineCache.getInstance().remove(AutofillEngineManager.ENGINE_ID)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // ── Autofill (Task 4) ────────────────────────────────────────────────────

    private val autofillPrefs: SharedPreferences by lazy {
        getSharedPreferences(AutofillPrefs.PREF_FILE, Context.MODE_PRIVATE)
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

    private companion object {
        const val TAG = "NexxPass.MainActivity"

    }
}
