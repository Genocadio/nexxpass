package com.nexxserve.nexxpass.autofill

import androidx.appcompat.app.AlertDialog
import android.app.Activity
import android.app.assist.AssistStructure
import android.content.DialogInterface
import android.content.Intent
import android.hardware.biometrics.BiometricManager
import android.os.Build
import android.os.Bundle
import android.service.autofill.FillResponse
import android.text.InputType
import android.util.Log
import android.view.WindowManager
import android.view.ContextThemeWrapper
import android.view.autofill.AutofillManager
import android.view.inputmethod.InlineSuggestionsRequest
import android.widget.FrameLayout
import androidx.appcompat.widget.AppCompatEditText
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import com.nexxserve.nexxpass.R
import io.flutter.embedding.engine.FlutterEngine
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * In-place unlock for Autofill, matching Bitwarden / KeePassDX:
 * biometric prompt or master-password dialog, then return to the login field.
 * Never opens the full vault UI.
 */
class AutofillAuthActivity : FragmentActivity() {

    companion object {
        private const val TAG = "AutofillAuthActivity"
        private const val BIOMETRIC_ALIAS = "com.nexxserve.nexxpass.biometric_v1"
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val KEY_VALIDATED = "com.nexxserve.nexxpass.KEY_VALIDATED"
    }

    private val executor = Executors.newSingleThreadExecutor()
    private var passwordDialog: AlertDialog? = null

    /**
     * The engine, waited for patiently.
     *
     * Unlike a fill request — which can answer "locked" immediately and be
     * right — this flow cannot do anything at all without the bridge, and the
     * user is already looking at a dialog while it comes up.
     */
    private fun obtainEngine(): FlutterEngine? = NexxPassAutofillService.obtainEngine(
        this,
        NexxPassAutofillService.UNLOCK_ENGINE_READY_TIMEOUT_MS
    )

    /**
     * Whether this launch exists to persist a captured login rather than to
     * deliver credentials back to the field.
     *
     * The two flows have different copy and, more importantly, different exit
     * points: a save finishes with RESULT_OK once the credential is written,
     * whereas a fill must return an unlocked FillResponse to the framework.
     */
    private val isSaveAction: Boolean
        get() = intent?.action == NexxPassAutofillService.ACTION_SAVE_AND_UNLOCK

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        AutofillSession.active = true

        val launchToken = intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)
        val wasValidated = savedInstanceState?.getBoolean(KEY_VALIDATED, false) == true
        if (!wasValidated) {
            if (!AutofillLaunchGuard.consume(launchToken)) {
                Log.w(TAG, "Rejected launch: missing or invalid launch token")
                finishCanceled()
                return
            }
        }

        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        startUnlockFlow()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(KEY_VALIDATED, true)
    }

    override fun onDestroy() {
        passwordDialog?.dismiss()
        passwordDialog = null
        AutofillSession.active = false
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun startUnlockFlow() {
        executor.execute {
            try {
                val engine = obtainEngine()
                if (engine == null) {
                    runOnUiThread { showPasswordDialog("Unlock NexxPass to continue.") }
                    return@execute
                }

                val alreadyUnlocked = NexxPassAutofillService.queryBridge(engine, "isUnlocked", null) as? Boolean ?: false
                if (alreadyUnlocked) {
                    completeAfterUnlock()
                    return@execute
                }

                val authInfoRaw = NexxPassAutofillService.queryBridge(engine, "getBiometricAuthInfo", null)
                if (authInfoRaw !is Map<*, *>) {
                    runOnUiThread { showPasswordDialog(null) }
                    return@execute
                }

                val iv = extractByteArray(authInfoRaw["iv"])
                val wrappedSecret = extractByteArray(authInfoRaw["wrappedSecret"])
                val backing = authInfoRaw["backing"] as? String ?: ""
                if (iv == null || wrappedSecret == null) {
                    runOnUiThread { showPasswordDialog(null) }
                    return@execute
                }

                val keystore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
                if (!keystore.containsAlias(BIOMETRIC_ALIAS)) {
                    runOnUiThread { showPasswordDialog(null) }
                    return@execute
                }
                val key = keystore.getKey(BIOMETRIC_ALIAS, null) as? SecretKey
                if (key == null) {
                    runOnUiThread { showPasswordDialog(null) }
                    return@execute
                }

                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
                val allowDeviceCredential = isDeviceCredentialAllowed(key, backing)
                runOnUiThread {
                    showBiometricPrompt(cipher, wrappedSecret, allowDeviceCredential)
                }
            } catch (e: Exception) {
                Log.e(TAG, "Unlock flow init failed: ${e.javaClass.simpleName}")
                runOnUiThread { showPasswordDialog(null) }
            }
        }
    }

    private fun isDeviceCredentialAllowed(key: SecretKey, backing: String?): Boolean {
        if (backing == "device_credential") return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val factory = java.security.KeyFactory.getInstance(key.algorithm, KEYSTORE_PROVIDER)
                val info = factory.getKeySpec(key, android.security.keystore.KeyInfo::class.java)
                if ((info.userAuthenticationType and android.security.keystore.KeyProperties.AUTH_DEVICE_CREDENTIAL) != 0) {
                    return true
                }
            } catch (_: Exception) {}
        }
        return false
    }

    private fun showBiometricPrompt(
        cipher: Cipher,
        wrappedSecret: ByteArray,
        allowDeviceCredential: Boolean
    ) {
        val promptExecutor = ContextCompat.getMainExecutor(this)
        val prompt = BiometricPrompt(
            this,
            promptExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    super.onAuthenticationError(errorCode, errString)
                    if (errorCode == BiometricPrompt.ERROR_USER_CANCELED ||
                        errorCode == BiometricPrompt.ERROR_CANCELED
                    ) {
                        finishCanceled()
                    } else {
                        // Negative button ("Use Master Password"), lockout, timeout,
                        // or hardware unavailable: fall back to the floating master
                        // password dialog over the calling app.
                        showPasswordDialog(null)
                    }
                }

                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    super.onAuthenticationSucceeded(result)
                    val successCipher = result.cryptoObject?.cipher ?: cipher
                    executor.execute {
                        try {
                            val secret = successCipher.doFinal(wrappedSecret)
                            val engine = obtainEngine()
                            val unlocked = engine?.let {
                                NexxPassAutofillService.queryBridge(
                                    it,
                                    "unlockBiometric",
                                    mapOf("secret" to secret),
                                    NexxPassAutofillService.UNLOCK_TIMEOUT_MS
                                )
                            } == true
                            secret.fill(0)
                            if (unlocked) {
                                completeAfterUnlock()
                            } else {
                                runOnUiThread {
                                    showPasswordDialog(
                                        "Biometric unlock failed. Enter your master password."
                                    )
                                }
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "Biometric unwrap failed: ${e.javaClass.simpleName}")
                            runOnUiThread { showPasswordDialog("Biometric unlock failed. Enter your master password.") }
                        }
                    }
                }
            }
        )

        val builder = BiometricPrompt.PromptInfo.Builder()
            .setTitle("NexxPass")
            .setSubtitle(if (isSaveAction) "Unlock to save this login" else "Unlock to autofill")
            .setConfirmationRequired(false)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && allowDeviceCredential) {
            builder.setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            )
        } else {
            builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            builder.setNegativeButtonText("Use Master Password")
        }

        try {
            prompt.authenticate(builder.build(), BiometricPrompt.CryptoObject(cipher))
        } catch (e: Exception) {
            Log.e(TAG, "prompt.authenticate failed: ${e.javaClass.simpleName}")
            showPasswordDialog(null)
        }
    }

    private fun showPasswordDialog(message: String?) {
        if (isFinishing) return
        passwordDialog?.dismiss()

        // Every view here is created with the *dialog's* AppCompat DayNight
        // context: this activity runs under the legacy Theme.Translucent, so
        // a framework EditText built from `this` would keep rendering Holo
        // (the black-and-white prompt seen on device). With the themed
        // wrapper the unlock prompt matches the rest of the app — dark or
        // light per the system, indigo accent on buttons, cursor and
        // underline, exactly like the biometric prompt's negative button that
        // reaches it.
        val dialogContext = ContextThemeWrapper(this, R.style.Theme_NexxPass_AutofillDialog)

        val pad = (24 * resources.displayMetrics.density).toInt()
        val input = AppCompatEditText(dialogContext).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            importantForAutofill = android.view.View.IMPORTANT_FOR_AUTOFILL_NO
            hint = "Master password"
        }
        val container = FrameLayout(dialogContext).apply {
            setPadding(pad, pad / 2, pad, 0)
            addView(input)
        }

        val defaultMessage =
            if (isSaveAction) {
                "Enter your master password to save this login. You will stay in the app you were using."
            } else {
                "Enter your master password, then you will return to the login field."
            }

        passwordDialog = AlertDialog.Builder(dialogContext)
            .setTitle("Unlock NexxPass")
            .setMessage(message ?: defaultMessage)
            .setView(container)
            .setCancelable(true)
            .setNegativeButton("Cancel") { _, _ -> finishCanceled() }
            .setPositiveButton("Unlock", null)
            .setOnCancelListener { finishCanceled() }
            .create()

        passwordDialog?.setOnShowListener {
            passwordDialog?.getButton(DialogInterface.BUTTON_POSITIVE)?.setOnClickListener {
                val password = input.text?.toString().orEmpty()
                if (password.isEmpty()) {
                    input.error = "Required"
                    return@setOnClickListener
                }
                passwordDialog?.getButton(DialogInterface.BUTTON_POSITIVE)?.isEnabled = false
                unlockWithMasterPassword(password)
                input.text?.clear()
            }
        }
        passwordDialog?.show()
    }

    private fun unlockWithMasterPassword(password: String) {
        executor.execute {
            try {
                val engine = obtainEngine()
                val result = if (engine != null) {
                    NexxPassAutofillService.queryBridge(
                        engine,
                        "unlockWithPassword",
                        mapOf("password" to password),
                        NexxPassAutofillService.UNLOCK_TIMEOUT_MS
                    )
                } else null

                val ok = result == true || (result is Map<*, *> && result["success"] == true)
                if (ok) {
                    completeAfterUnlock()
                } else {
                    runOnUiThread {
                        showPasswordDialog("Incorrect password. Please try again.")
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Master password unlock failed: ${e.javaClass.simpleName}")
                runOnUiThread { showPasswordDialog("Unlock failed. Please try again.") }
            }
        }
    }

    private data class DrainOutcome(
        val conflicts: List<JSONObject>,
        val folderPrompts: List<Pair<JSONArray, JSONObject>>
    )

    private fun completeAfterUnlock() {
        AutofillLaunchGuard.consume(intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN))
        if (isSaveAction) {
            val outcome = drainPendingSaves()
            runOnUiThread {
                if (outcome.conflicts.isNotEmpty()) {
                    // A capture collides with an already-saved login: show the
                    // confirmation dialog before handing control back, so
                    // nothing is written without the user's say-so.
                    try {
                        startActivity(
                            SaveConfirmActivity.newIntent(this, JSONArray(outcome.conflicts))
                        )
                    } catch (e: Exception) {
                        Log.e(TAG, "save confirm launch failed: ${e.javaClass.simpleName}")
                        outcome.conflicts.forEach {
                            EncryptedPrefsHelper.addPendingSave(this, it.toString())
                        }
                    }
                }
                for ((folders, capture) in outcome.folderPrompts) {
                    try {
                        startActivity(
                            SaveFolderActivity.newIntent(this, folders, capture)
                        )
                    } catch (e: Exception) {
                        Log.e(TAG, "save folder launch failed: ${e.javaClass.simpleName}")
                        EncryptedPrefsHelper.addPendingSave(this, capture.toString())
                    }
                }
                setResult(Activity.RESULT_OK)
                finish()
            }
            return
        }

        val engine = obtainEngine()
        val structure: AssistStructure? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(AutofillManager.EXTRA_ASSIST_STRUCTURE, AssistStructure::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(AutofillManager.EXTRA_ASSIST_STRUCTURE)
        }

        var unlockedResponse: FillResponse? = null
        if (structure != null && engine != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val inlineRequest: InlineSuggestionsRequest? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(
                            AutofillManager.EXTRA_INLINE_SUGGESTIONS_REQUEST,
                            InlineSuggestionsRequest::class.java
                        )
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(AutofillManager.EXTRA_INLINE_SUGGESTIONS_REQUEST)
                    }
                } catch (_: Exception) {
                    null
                }
            } else null
            unlockedResponse = NexxPassAutofillService.buildFillResponseForStructure(
                this, structure, inlineRequest, engine, AutofillSession.isCompatMode
            )
        }

        val replyIntent = Intent()
        if (unlockedResponse != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            replyIntent.putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, unlockedResponse)
        }
        runOnUiThread {
            setResult(Activity.RESULT_OK, replyIntent)
            finish()
        }
    }

    /**
     * Write every credential captured while the vault was locked, now that it is
     * unlocked — in place, without the user visiting the app.
     *
     * Captures that collide with an already-saved login are **not** written
     * here: they are returned so the caller can present
     * [SaveConfirmActivity] and let the user choose between updating the
     * record in place, keeping both, or discarding.
     *
     * The queue is only cleared by [EncryptedPrefsHelper.drainPendingSaves], so
     * anything that cannot be written yet is put straight back.  Without that a
     * bridge that is slow to come up, or a single failed write, would destroy a
     * login the user had just explicitly asked to save.
     */
    private fun drainPendingSaves(): DrainOutcome {
        val conflicts = mutableListOf<JSONObject>()
        val folderPrompts = mutableListOf<Pair<JSONArray, JSONObject>>()
        try {
            val pending = EncryptedPrefsHelper.drainPendingSaves(this)
            if (pending.isEmpty()) return DrainOutcome(conflicts, folderPrompts)

            val engine = obtainEngine()
            if (engine == null) {
                Log.w(TAG, "drainPendingSaves: no engine, re-queueing ${pending.size} save(s)")
                pending.forEach { EncryptedPrefsHelper.addPendingSave(this, it) }
                return DrainOutcome(conflicts, folderPrompts)
            }

            var written = 0
            for (raw in pending) {
                // Pass the capture through verbatim (card number, expiry,
                // identity fields, …): a queued card replayed through a
                // login-shaped subset would be written as a broken login.
                val args = try {
                    val json = JSONObject(raw)
                    val map = mutableMapOf<String, Any?>()
                    val keys = json.keys()
                    while (keys.hasNext()) {
                        val key = keys.next()
                        when (val value = json.get(key)) {
                            JSONObject.NULL -> continue
                            is String -> if (value.isNotEmpty()) map[key] = value
                            else -> map[key] = value
                        }
                    }
                    map as Map<String, Any?>
                } catch (_: Exception) {
                    null
                }
                if (args == null) continue // unparseable entry: nothing to recover

                val result = try {
                    NexxPassAutofillService.queryBridge(
                        engine, "saveCredential", args,
                        NexxPassAutofillService.PASSWORD_TIMEOUT_MS
                    )
                } catch (_: Exception) {
                    null
                }

                val map = result as? Map<*, *>
                when {
                    map?.get("success") == true -> written++
                    map?.get("needsConfirmation") == true ->
                        conflicts.add(
                            SaveConfirmActivity.confirmationFor(
                                args,
                                map["existing"] as? Map<*, *>
                            )
                        )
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
                            for ((key, value) in args) {
                                if (value is String && value.isNotEmpty()) put(key, value)
                                else if (value is Boolean && value) put(key, value)
                                else if (value is Number) put(key, value)
                            }
                        }
                        folderPrompts.add(Pair(folders, capture))
                    }
                    else -> EncryptedPrefsHelper.addPendingSave(this, raw)
                }
            }
            Log.i(
                TAG,
                "drainPendingSaves: wrote $written of ${pending.size}, " +
                    "${conflicts.size} awaiting confirmation, ${folderPrompts.size} awaiting folder"
            )
        } catch (e: Exception) {
            Log.e(TAG, "drainPendingSaves failed: ${e.javaClass.simpleName}", e)
        }
        return DrainOutcome(conflicts, folderPrompts)
    }

    private fun finishCanceled() {
        intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)?.let {
            AutofillLaunchGuard.consume(it)
        }
        setResult(Activity.RESULT_CANCELED)
        finish()
    }

    private fun extractByteArray(raw: Any?): ByteArray? {
        return when (raw) {
            is ByteArray -> raw
            is List<*> -> {
                val bytes = ByteArray(raw.size)
                for (i in raw.indices) {
                    bytes[i] = (raw[i] as? Number)?.toByte() ?: 0
                }
                bytes
            }
            else -> null
        }
    }
}
