package com.nexxserve.nexxpass.autofill

import android.app.Activity
import android.hardware.biometrics.BiometricManager
import android.os.Build
import android.security.keystore.KeyProperties
import android.util.Log
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import java.security.KeyFactory
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The unlock cascade shared by every "another app pulled NexxPass up" surface:
 * autofill fill, autofill save, and passkey ceremony.
 *
 * It follows the pattern both Bitwarden and KeePassDX use for their
 * in-other-app unlock:
 *
 *  1. **Biometric prompt** (with a Keystore crypto object so a fingerprint
 *     actually unwraps the vault key). When the Keystore key itself permits a
 *     device credential, the system prompt also offers the phone's own
 *     PIN/pattern/face as an in-prompt alternative — that is the
 *     "switch to phone PIN" step, handled natively.
 *  2. **Material master-password popup** — shown immediately when no biometric
 *     is enrolled/available (the "pops if no biometrics or phone pin enabled"
 *     case), and after any biometric failure the prompt cannot route to a
 *     device credential. It is Material-styled ([UnlockUi]) to match the app.
 *
 * The caller supplies the bits that differ between surfaces (what "unlock"
 * means on success, and the copy); everything else lives here so the two
 * activities cannot drift apart again.
 */
internal class VaultUnlockCascade(
    private val activity: FragmentActivity,
    private val executor: java.util.concurrent.Executor,
    private val engineProvider: () -> FlutterEngine?,
    private val bridgeTimeoutMs: Long,
) {
    companion object {
        private const val TAG = "VaultUnlockCascade"
        private const val BIOMETRIC_ALIAS = "com.nexxserve.nexxpass.biometric_v1"
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
    }

    /** What a successful unlock should do. */
    interface Callback {
        /** The vault is now unlocked (or the user was verified). */
        fun onUnlocked()

        /** The user backed out entirely (cancelled prompt / dismissed dialog). */
        fun onCanceled()
    }

    /**
     * The Keystore-backed material needed to run the biometric step, or null
     * when there is none (never enrolled, alias missing, or the key is not
     * decrypt-capable here) — in which case the cascade goes straight to the
     * password popup.
     */
    private data class BiometricMaterial(
        val cipher: Cipher,
        val wrappedSecret: ByteArray,
        val backing: String,
        val allowDeviceCredential: Boolean,
    )

    private var passwordDialog: UnlockUi.PasswordDialog? = null

    /**
     * Start the cascade.
     *
     * @param subtitle Shown on the biometric prompt ("Unlock to autofill",
     *   "Create passkey for X on Y", …).
     * @param defaultPasswordMessage Body of the password popup when there is
     *   no more specific error to show.
     * @param verifyOnly When true the user only needs to prove they are human
     *   (the vault is already unlocked, e.g. a passkey ceremony); the password
     *   popup calls `verifyMasterPassword` instead of unlocking.
     */
    fun start(
        subtitle: String,
        defaultPasswordMessage: String?,
        verifyOnly: Boolean,
        callback: Callback,
    ) {
        // Every success is funnelled through here: an autofill unlock or a
        // passkey-ceremony verification is credential activity, so it opens
        // the same flow window a fill request does (see [AutofillSession]) —
        // the flow that just unlocked the vault must be able to finish
        // without the auto-lock re-prompting halfway through it.
        val wrapped = object : Callback {
            override fun onUnlocked() {
                AutofillSession.noteAutofillActivity()
                callback.onUnlocked()
            }

            override fun onCanceled() = callback.onCanceled()
        }
        val promptExecutor = ContextCompat.getMainExecutor(activity)
        executor.execute {
            val engine = engineProvider()
            if (engine == null) {
                activity.runOnUiThread { showPassword(defaultPasswordMessage, verifyOnly, wrapped) }
                return@execute
            }

            if (!verifyOnly) {
                val unlocked = NexxPassAutofillService.queryBridge(engine, "isUnlocked", null) as? Boolean ?: false
                if (unlocked) {
                    wrapped.onUnlocked()
                    return@execute
                }
            }

            val material = loadBiometricMaterial(engine)
            if (material == null) {
                // No biometric / phone-PIN-backed key: the password popup is
                // the first and only step.
                activity.runOnUiThread { showPassword(defaultPasswordMessage, verifyOnly, wrapped) }
                return@execute
            }

            activity.runOnUiThread {
                showBiometricPrompt(promptExecutor, subtitle, material, verifyOnly, wrapped)
            }
        }
    }

    /** Dismiss any popup this cascade owns (call from onDestroy). */
    fun dismiss() {
        passwordDialog?.dismiss()
        passwordDialog = null
    }

    // ── Biometric step ────────────────────────────────────────────────────────

    private fun showBiometricPrompt(
        promptExecutor: java.util.concurrent.Executor,
        subtitle: String,
        material: BiometricMaterial,
        verifyOnly: Boolean,
        callback: Callback,
    ) {
        if (activity.isFinishing || activity.isDestroyed) return

        val prompt = BiometricPrompt(
            activity,
            promptExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    if (errorCode == BiometricPrompt.ERROR_USER_CANCELED ||
                        errorCode == BiometricPrompt.ERROR_CANCELED
                    ) {
                        callback.onCanceled()
                        return
                    }
                    // Negative button ("Use Master Password"), lockout, timeout,
                    // or hardware unavailable: the Material password popup is the
                    // next and final step.
                    activity.runOnUiThread {
                        showPassword(null, verifyOnly, callback)
                    }
                }

                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    val successCipher = result.cryptoObject?.cipher ?: material.cipher
                    executor.execute {
                        try {
                            if (verifyOnly) {
                                // The vault is already open; the prompt itself
                                // was the user verification.
                                activity.runOnUiThread { callback.onUnlocked() }
                                return@execute
                            }
                            val secret = successCipher.doFinal(material.wrappedSecret)
                            val unlocked = engineProvider()?.let {
                                NexxPassAutofillService.queryBridge(
                                    it,
                                    "unlockBiometric",
                                    mapOf("secret" to secret),
                                    bridgeTimeoutMs,
                                )
                            } == true
                            secret.fill(0)
                            if (unlocked) {
                                callback.onUnlocked()
                            } else {
                                activity.runOnUiThread {
                                    showPassword("Biometric unlock failed. Enter your master password.", verifyOnly, callback)
                                }
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "Biometric unwrap failed: ${e.javaClass.simpleName}")
                            activity.runOnUiThread {
                                showPassword("Biometric unlock failed. Enter your master password.", verifyOnly, callback)
                            }
                        }
                    }
                }
            },
        )

        val builder = BiometricPrompt.PromptInfo.Builder()
            .setTitle("NexxPass")
            .setSubtitle(subtitle)
            .setConfirmationRequired(false)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && material.allowDeviceCredential) {
            // The key permits a device credential: the system prompt itself
            // offers "use phone PIN/pattern instead" after a biometric miss.
            builder.setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            )
        } else {
            builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            builder.setNegativeButtonText("Use Master Password")
        }

        try {
            prompt.authenticate(builder.build(), BiometricPrompt.CryptoObject(material.cipher))
        } catch (e: Exception) {
            Log.w(TAG, "prompt.authenticate failed: ${e.javaClass.simpleName}")
            activity.runOnUiThread { showPassword(null, verifyOnly, callback) }
        }
    }

    // ── Material master-password step ─────────────────────────────────────────

    private fun showPassword(
        message: String?,
        verifyOnly: Boolean,
        callback: Callback,
    ) {
        if (activity.isFinishing || activity.isDestroyed) return
        passwordDialog?.dismiss()

        passwordDialog = UnlockUi.buildPasswordDialog(
            activity = activity,
            title = if (verifyOnly) "Verify NexxPass" else "Unlock NexxPass",
            positiveLabel = if (verifyOnly) "Verify" else "Unlock",
            message = message,
            onSubmit = { password ->
                submitPassword(password, verifyOnly, callback)
            },
            onCancel = { callback.onCanceled() },
        )
        passwordDialog?.show()
    }

    /**
     * Retry path after a failed submission: keep the same dialog (frozen
     * spinner removed, typed password preserved) rather than rebuilding a
     * fresh empty one under the user. Falls back to a rebuild only when the
     * dialog is gone (e.g. dismissed by the activity tearing down).
     */
    private fun showRetryError(
        message: String,
        verifyOnly: Boolean,
        callback: Callback,
    ) {
        val handle = passwordDialog
        if (handle != null && handle.isShowing()) {
            handle.showError(message)
        } else {
            showPassword(message, verifyOnly, callback)
        }
    }

    private fun submitPassword(
        password: String,
        verifyOnly: Boolean,
        callback: Callback,
    ) {
        // By the time we get here the dialog has already frozen itself into
        // its pending state (spinner, disabled field) — it leaves only via
        // dismiss (unlocked) or showError (retry), never by wiping the field.
        executor.execute {
            try {
                val engine = engineProvider()
                val result = if (engine != null) {
                    NexxPassAutofillService.queryBridge(
                        engine,
                        if (verifyOnly) "verifyMasterPassword" else "unlockWithPassword",
                        mapOf("password" to password),
                        bridgeTimeoutMs,
                    )
                } else null

                when (result) {
                    true -> {
                        activity.runOnUiThread {
                            passwordDialog?.dismiss()
                            passwordDialog = null
                        }
                        callback.onUnlocked()
                    }
                    false -> activity.runOnUiThread {
                        showRetryError("Incorrect password. Please try again.", verifyOnly, callback)
                    }
                    // null: the bridge never answered (engine unavailable or
                    // timeout) — not a wrong password, so don't say it is.
                    else -> activity.runOnUiThread {
                        showRetryError("Unlock failed. Please try again.", verifyOnly, callback)
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Master password unlock failed: ${e.javaClass.simpleName}")
                activity.runOnUiThread {
                    showRetryError("Unlock failed. Please try again.", verifyOnly, callback)
                }
            }
        }
    }

    // ── Keystore material ─────────────────────────────────────────────────────

    private fun loadBiometricMaterial(engine: FlutterEngine): BiometricMaterial? {
        return try {
            val authInfoRaw = NexxPassAutofillService.queryBridge(engine, "getBiometricAuthInfo", null)
            if (authInfoRaw !is Map<*, *>) return null

            val iv = extractByteArray(authInfoRaw["iv"]) ?: return null
            val wrappedSecret = extractByteArray(authInfoRaw["wrappedSecret"]) ?: return null
            val backing = authInfoRaw["backing"] as? String ?: ""

            val keystore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
            if (!keystore.containsAlias(BIOMETRIC_ALIAS)) return null
            val key = keystore.getKey(BIOMETRIC_ALIAS, null) as? SecretKey ?: return null

            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            BiometricMaterial(cipher, wrappedSecret, backing, isDeviceCredentialAllowed(key, backing))
        } catch (e: Exception) {
            Log.w(TAG, "Biometric material unavailable: ${e.javaClass.simpleName}")
            null
        }
    }

    private fun isDeviceCredentialAllowed(key: SecretKey, backing: String): Boolean {
        if (backing == "device_credential") return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val factory = KeyFactory.getInstance(key.algorithm, KEYSTORE_PROVIDER)
                val info = factory.getKeySpec(key, android.security.keystore.KeyInfo::class.java)
                if ((info.userAuthenticationType and KeyProperties.AUTH_DEVICE_CREDENTIAL) != 0) {
                    return true
                }
            } catch (_: Exception) {}
        }
        return false
    }

    private fun extractByteArray(value: Any?): ByteArray? {
        return when (value) {
            is ByteArray -> value
            is List<*> -> {
                val out = ByteArray(value.size)
                for (i in value.indices) {
                    val b = value[i] as? Number ?: return null
                    out[i] = b.toByte()
                }
                out
            }
            else -> null
        }
    }
}
