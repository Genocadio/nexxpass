package com.nexxserve.nexxpass

import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.fingerprint.FingerprintManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import androidx.biometric.BiometricPrompt
import androidx.fragment.app.FragmentActivity
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyFactory
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The `com.nexxserve.nexxpass/biometric` channel: an Android Keystore key
 * (StrongBox first) that seals and unseals the 32-byte biometric secret from
 * the Rust core behind a [BiometricPrompt], plus bare user verification for
 * the passkey ceremony. The key is non-exportable; Dart only sees ciphertext.
 */
internal class BiometricChannelHandler(
    private val activity: FragmentActivity,
    private val security: PlatformSecurityHelper,
) {
    private companion object {
        const val BIOMETRIC_ALIAS = "com.nexxserve.nexxpass.biometric_v1"
        const val KEYSTORE_PROVIDER = "AndroidKeyStore"
    }

    fun register(messenger: BinaryMessenger) {
            MethodChannel(
                messenger,
                "com.nexxserve.nexxpass/biometric"
            ).setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> result.success(isBiometricAvailable())
                    // Touches the Keystore (and lazily loads it on first call).
                    "isEnrolled" -> security.offMainThread(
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
                    "destroy" -> security.offMainThread(
                        work = { destroyKey() },
                        onSuccess = { result.success(null) },
                        onFailure = { result.success(null) }
                    )
                    else -> result.notImplemented()
                }
            }
    }

    private val keystore: KeyStore by lazy {
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    }

    /** True when the device has an enrolled Class 3 (BIOMETRIC_STRONG) authenticator. */
    private fun hasStrongBiometric(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val bm = activity.getSystemService(BiometricManager::class.java) ?: return false
            return bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
                BiometricManager.BIOMETRIC_SUCCESS
        }
        @Suppress("DEPRECATION")
        val fm = activity.getSystemService(Context.FINGERPRINT_SERVICE) as? FingerprintManager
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
            val bm = activity.getSystemService(BiometricManager::class.java) ?: return false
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
            activity.packageManager.hasSystemFeature("android.hardware.strongbox_keystore")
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
        security.offMainThread(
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
        security.offMainThread(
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
        val executor = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(
            activity,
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
            activity.getSystemService(BiometricManager::class.java)?.canAuthenticate(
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
        val executor = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(
            activity,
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
