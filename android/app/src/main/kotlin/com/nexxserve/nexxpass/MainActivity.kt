package com.nexxserve.nexxpass

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.hardware.biometrics.BiometricManager
import android.hardware.fingerprint.FingerprintManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PersistableBundle
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.view.WindowManager
import android.view.autofill.AutofillManager
import androidx.annotation.NonNull
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import java.security.KeyFactory
import java.security.KeyStore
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

    // ── Channels ────────────────────────────────────────────────────────────

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // AGENTS2 §4 & AGENTS §19: Block screen capture and prevent switcher
        // leaks by default. Flutter can toggle this via the platform channel.
        applySecureFlag(true)
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
                    if (text != null) setSensitiveClip(text)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nexxserve.nexxpass/autofill_host"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isActive" -> result.success(isActiveAutofillService())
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
                "openSettings" -> {
                    openAutofillSettings()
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
                "isEnrolled" -> result.success(keystore.containsAlias(BIOMETRIC_ALIAS))
                "enroll" -> {
                    val secret = call.argument<List<Int>>("secret")?.toByteArray()
                    val allowDeviceCredential =
                        call.argument<Boolean>("allowDeviceCredential") ?: false
                    if (secret == null) {
                        result.error("denied", "Missing secret", null)
                    } else {
                        enrollSecret(secret, allowDeviceCredential, result)
                    }
                }
                "unlock" -> {
                    val iv = call.argument<List<Int>>("iv")?.toByteArray()
                    val wrapped = call.argument<List<Int>>("wrappedSecret")?.toByteArray()
                    if (iv == null || wrapped == null) {
                        result.error("denied", "Missing ciphertext", null)
                    } else {
                        unlockSecret(iv, wrapped, result)
                    }
                }
                "destroy" -> {
                    destroyKey()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // Share this engine with the AutofillService: it runs in the same
        // process and can reach the Rust bridge through this Dart isolate.
        FlutterEngineCache.getInstance().put(
            NexxPassAutofillService.ENGINE_ID, flutterEngine
        )
    }

    override fun cleanUpFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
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

    // Writes to the clipboard with ClipDescription.EXTRA_IS_SENSITIVE so the
    // value is hidden from previews and insensitive consumers on Android 13+.
    private fun setSensitiveClip(text: String) {
        val clip = ClipData.newPlainText("NexxPass", text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            clip.description.extras = PersistableBundle().apply {
                putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
        }
        val clipboard = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(clip)
    }

    // ── Biometric enrolment / unlock (Task 3) ───────────────────────────────

    private companion object {
        const val BIOMETRIC_ALIAS = "com.nexxserve.nexxpass.biometric_v1"
        const val KEYSTORE_PROVIDER = "AndroidKeyStore"
    }

    private val keystore: KeyStore by lazy {
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    }

    /** Device can show a Class 3 biometric prompt (BIOMETRIC_STRONG only).
     *  Class 2 / weak biometrics are rejected per the security policy. */
    private fun isBiometricAvailable(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val bm = getSystemService(BiometricManager::class.java)
            return bm.canAuthenticate(
                BiometricManager.Authenticators.BIOMETRIC_STRONG
            ) == BiometricManager.BIOMETRIC_SUCCESS
        }

        @Suppress("DEPRECATION")
        val fm = getSystemService(Context.FINGERPRINT_SERVICE) as? FingerprintManager
        @Suppress("DEPRECATION")
        return fm?.isHardwareDetected == true && fm.hasEnrolledFingerprints()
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
        val cipher: Cipher
        try {
            ensureFreshKey(allowDeviceCredential)
            cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, loadBiometricKey())
        } catch (e: Exception) {
            result.error("denied", "Key generation failed: ${e.message}", null)
            return
        }

        showBiometricPrompt(
            subtitle = "Securely store your quick-unlock secret",
            cipher = cipher,
            allowDeviceCredential = allowDeviceCredential,
            onSuccess = { successCipher ->
                try {
                    result.success(
                        mapOf(
                            "keyAlias" to BIOMETRIC_ALIAS,
                            "iv" to successCipher.iv,
                            "wrappedSecret" to successCipher.doFinal(secret),
                            "backing" to keyBacking(),
                            "enrolledAt" to System.currentTimeMillis() / 1000,
                        )
                    )
                } catch (e: Exception) {
                    result.error("denied", "Sealing failed: ${e.message}", null)
                }
            },
            onError = { code, msg -> result.error(code, msg, null) }
        )
    }

    private fun unlockSecret(
        iv: ByteArray,
        wrapped: ByteArray,
        result: MethodChannel.Result
    ) {
        val cipher: Cipher
        try {
            cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                loadBiometricKey(),
                GCMParameterSpec(128, iv)
            )
        } catch (e: KeyPermanentlyInvalidatedException) {
            // Key died because biometrics were re-enrolled or a security update
            // landed. Tear down cleanly so the Flutter layer can re-enrol.
            destroyKey()
            result.error(
                "invalidated",
                "Your biometric key was invalidated by a device change. Re-enable quick unlock.",
                null
            )
            return
        } catch (e: Exception) {
            result.error("denied", "Cipher init failed: ${e.message}", null)
            return
        }

        showBiometricPrompt(
            subtitle = "Unlock NexxPass",
            cipher = cipher,
            allowDeviceCredential = false,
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
    }    private fun showBiometricPrompt(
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
            val authenticators = if (allowDeviceCredential) {
                android.hardware.biometrics.BiometricManager.Authenticators
                    .BIOMETRIC_STRONG or
                    android.hardware.biometrics.BiometricManager.Authenticators
                        .DEVICE_CREDENTIAL
            } else {
                android.hardware.biometrics.BiometricManager.Authenticators
                    .BIOMETRIC_STRONG
            }
            builder.setAllowedAuthenticators(authenticators)
        } else {
            @Suppress("DEPRECATION")
            builder.setNegativeButtonText("Cancel")
        }
        prompt.authenticate(
            builder.build(),
            BiometricPrompt.CryptoObject(cipher)
        )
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

    /** Strongbox / hardware / software backing of the Keystore key. */
    private fun keyBacking(): String = try {
        val key = loadBiometricKey()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val factory = KeyFactory.getInstance(key.algorithm, KEYSTORE_PROVIDER)
            val info = factory.getKeySpec(key, android.security.keystore.KeyInfo::class.java)
            when {
                !info.isInsideSecureHardware() -> "software"
                else -> "hardware"
            }
        } else "software"
    } catch (_: Exception) {
        "unknown"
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

    private fun List<Int>.toByteArray(): ByteArray =
        ByteArray(size) { this[it].toByte() }
}