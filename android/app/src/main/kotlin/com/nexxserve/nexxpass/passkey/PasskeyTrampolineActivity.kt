package com.nexxserve.nexxpass.passkey

import android.content.DialogInterface
import android.content.Intent
import android.hardware.biometrics.BiometricManager
import android.os.Build
import android.os.Bundle
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.text.InputType
import android.util.Log
import android.view.ContextThemeWrapper
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.widget.AppCompatEditText
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.credentials.CreatePublicKeyCredentialRequest
import androidx.credentials.GetPublicKeyCredentialOption
import androidx.credentials.provider.PendingIntentHandler
import androidx.fragment.app.FragmentActivity
import com.nexxserve.nexxpass.R
import com.nexxserve.nexxpass.autofill.AutofillSession
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService
import io.flutter.embedding.engine.FlutterEngine
import java.security.KeyFactory
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * In-place translucent Activity for WebAuthn / Passkey ceremonies (`create`,
 * `get_assertion`, and `unlock_relay`).
 *
 * Runs directly on top of the calling browser or app — never launching
 * `MainActivity` or switching tasks — so:
 *  1. Android's Credential Manager `PendingIntent` result stays in the caller's
 *     task and is never prematurely cancelled by a cross-task activity launch.
 *  2. Unlocking the vault (via native [BiometricPrompt], device PIN/credential,
 *     or floating Master Password dialog) happens in a **single step** right
 *     over the calling app and satisfies WebAuthn user verification (`uv`)
 *     without prompting a second time.
 *  3. When the vault is already unlocked, user verification uses a single
 *     native [BiometricPrompt] (with device PIN or floating Master Password
 *     fallback) directly over the calling app, then returns the signed
 *     credential response immediately.
 */
class PasskeyTrampolineActivity : FragmentActivity() {

    companion object {
        private const val TAG = "NexxPassPasskey"
        private const val BIOMETRIC_ALIAS = "com.nexxserve.nexxpass.biometric_v1"
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
    }

    private val executor = Executors.newSingleThreadExecutor()
    private var activeDialog: AlertDialog? = null
    private var activeRequest: PendingPasskeyRequest? = null

    private fun obtainEngine(): FlutterEngine? = NexxPassAutofillService.obtainEngine(
        this,
        NexxPassAutofillService.UNLOCK_ENGINE_READY_TIMEOUT_MS,
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AutofillSession.active = true
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE,
        )
        if (savedInstanceState == null) {
            handleLaunch(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunch(intent)
    }

    override fun onDestroy() {
        activeDialog?.dismiss()
        activeDialog = null
        AutofillSession.active = false
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun handleLaunch(intent: Intent?) {
        val baseRequest = PendingPasskeyRequest.fromIntent(intent)
        if (baseRequest == null) {
            setResult(RESULT_CANCELED)
            finish()
            return
        }

        val (enrichedRequest, systemBiometricSucceeded) = enrichFromFrameworkIntent(
            intent,
            baseRequest,
        )
        activeRequest = enrichedRequest
        PasskeyRequestStore.clear()
        startInPlaceCeremony(enrichedRequest, systemBiometricSucceeded)
    }

    /**
     * Reads the `Provider*CredentialRequest` attached to [intent] by the
     * Android 14+ Credential Manager framework so we pick up any framework-supplied
     * `clientDataHash`, fresh `CallingAppInfo` origin, or pre-verified
     * `BiometricPromptResult`.
     */
    private fun enrichFromFrameworkIntent(
        intent: Intent?,
        base: PendingPasskeyRequest,
    ): Pair<PendingPasskeyRequest, Boolean> {
        var origin = PasskeyOrigin.normalizeOrigin(base.origin)
        var clientDataHash = base.clientDataHash
        var requestJson = base.requestJson
        var biometricVerified = false

        if (intent != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                when (base.flow) {
                    is PasskeyFlow.Create -> {
                        val providerReq =
                            PendingIntentHandler.retrieveProviderCreateCredentialRequest(intent)
                        if (providerReq != null) {
                            if (providerReq.biometricPromptResult?.isSuccessful == true) {
                                biometricVerified = true
                            }
                            val createReq =
                                providerReq.callingRequest as? CreatePublicKeyCredentialRequest
                            if (createReq != null) {
                                if (createReq.requestJson.isNotEmpty()) {
                                    requestJson = createReq.requestJson
                                }
                                if (createReq.clientDataHash != null) {
                                    clientDataHash = createReq.clientDataHash
                                }
                            }
                            val derivedOrigin = PasskeyOrigin.compute(providerReq.callingAppInfo)
                            if (!derivedOrigin.isNullOrEmpty()) {
                                origin = PasskeyOrigin.normalizeOrigin(derivedOrigin)
                            }
                        }
                    }
                    is PasskeyFlow.GetAssertion -> {
                        val providerReq =
                            PendingIntentHandler.retrieveProviderGetCredentialRequest(intent)
                        if (providerReq != null) {
                            if (providerReq.biometricPromptResult?.isSuccessful == true) {
                                biometricVerified = true
                            }
                            val pubKeyOpt = providerReq.credentialOptions
                                .filterIsInstance<GetPublicKeyCredentialOption>()
                                .firstOrNull()
                            if (pubKeyOpt != null) {
                                if (pubKeyOpt.requestJson.isNotEmpty()) {
                                    requestJson = pubKeyOpt.requestJson
                                }
                                if (pubKeyOpt.clientDataHash != null) {
                                    clientDataHash = pubKeyOpt.clientDataHash
                                }
                            }
                            val derivedOrigin = PasskeyOrigin.compute(providerReq.callingAppInfo)
                            if (!derivedOrigin.isNullOrEmpty()) {
                                origin = PasskeyOrigin.normalizeOrigin(derivedOrigin)
                            }
                        }
                    }
                    is PasskeyFlow.GetUnlockRelay -> {
                        val beginReq =
                            PendingIntentHandler.retrieveBeginGetCredentialRequest(intent)
                        val derivedOrigin = beginReq?.callingAppInfo?.let {
                            PasskeyOrigin.compute(it)
                        }
                        if (!derivedOrigin.isNullOrEmpty()) {
                            origin = PasskeyOrigin.normalizeOrigin(derivedOrigin)
                        }
                    }
                }
            } catch (e: Throwable) {
                Log.w(TAG, "enrichFromFrameworkIntent: ${e.javaClass.simpleName}")
            }
        }

        return Pair(
            base.copy(
                origin = origin,
                requestJson = requestJson,
                clientDataHash = clientDataHash,
            ),
            biometricVerified,
        )
    }

    private fun startInPlaceCeremony(
        req: PendingPasskeyRequest,
        systemBiometricSucceeded: Boolean,
    ) {
        executor.execute {
            try {
                val engine = obtainEngine()
                if (engine == null) {
                    runOnUiThread {
                        showMasterPasswordDialog(
                            req = req,
                            rpDisplay = req.rpId,
                            userDisplay = null,
                            isUnlock = true,
                            userVerification = "preferred",
                            message = "Unlock NexxPass to continue.",
                        )
                    }
                    return@execute
                }

                val alreadyUnlocked = NexxPassAutofillService.queryBridge(
                    engine,
                    "isUnlocked",
                    null,
                ) as? Boolean ?: false

                var rpDisplay = req.rpId
                var userDisplay: String? = null
                var userVerification = "preferred"

                when (req.flow) {
                    is PasskeyFlow.Create -> {
                        val preflight = NexxPassAutofillService.queryBridge(
                            engine,
                            "passkeyPreflightCreate",
                            mapOf("requestJson" to req.requestJson),
                        ) as? Map<*, *>
                        if (preflight?.get("ok") != true) {
                            val err = preflight?.get("error") as? String
                                ?: "Malformed passkey creation request"
                            runOnUiThread {
                                PasskeyCompletionManager.completeCreateError(this, err)
                            }
                            return@execute
                        }
                        rpDisplay = (preflight["rpName"] as? String)
                            ?.takeIf { it.isNotEmpty() }
                            ?: req.rpId
                        userDisplay = (preflight["userDisplayName"] as? String)
                            ?.takeIf { it.isNotEmpty() }
                            ?: (preflight["userName"] as? String)?.takeIf { it.isNotEmpty() }
                        userVerification = (preflight["userVerification"] as? String)
                            ?.takeIf { it.isNotEmpty() }
                            ?: "preferred"
                    }
                    is PasskeyFlow.GetAssertion -> {
                        val preflight = NexxPassAutofillService.queryBridge(
                            engine,
                            "passkeyPreflightAssertion",
                            mapOf("requestJson" to req.requestJson),
                        ) as? Map<*, *>
                        if (preflight?.get("ok") != true) {
                            val err = preflight?.get("error") as? String
                                ?: "Malformed passkey assertion request"
                            runOnUiThread {
                                PasskeyCompletionManager.completeAssertionError(this, err)
                            }
                            return@execute
                        }
                        userVerification = (preflight["userVerification"] as? String)
                            ?.takeIf { it.isNotEmpty() }
                            ?: "preferred"
                    }
                    is PasskeyFlow.GetUnlockRelay -> {
                        userVerification = "discouraged"
                    }
                }

                if (!alreadyUnlocked) {
                    // Vault is locked: unlock in-place. Unlocking the vault
                    // satisfies user verification in a single step.
                    startInPlaceUnlock(req, engine, rpDisplay, userDisplay, userVerification)
                    return@execute
                }

                // Vault is already unlocked.
                if (req.flow is PasskeyFlow.GetUnlockRelay) {
                    completeCeremonyAfterAuth(req)
                    return@execute
                }

                val needsVerification = !systemBiometricSucceeded &&
                    userVerification != "discouraged"
                if (!needsVerification) {
                    completeCeremonyAfterAuth(req)
                    return@execute
                }

                runOnUiThread {
                    showUserVerificationPrompt(
                        req = req,
                        rpDisplay = rpDisplay,
                        userDisplay = userDisplay,
                        userVerification = userVerification,
                    )
                }
            } catch (e: Exception) {
                Log.e(TAG, "Ceremony start failed: ${e.javaClass.simpleName}", e)
                runOnUiThread { cancelCeremony(req) }
            }
        }
    }

    /**
     * Unlocks the vault in-place over the calling app using Keystore-backed
     * [BiometricPrompt] (or device credential if configured on the key),
     * falling back to the floating master-password dialog.
     */
    private fun startInPlaceUnlock(
        req: PendingPasskeyRequest,
        engine: FlutterEngine,
        rpDisplay: String,
        userDisplay: String?,
        userVerification: String,
    ) {
        try {
            val authInfoRaw = NexxPassAutofillService.queryBridge(
                engine,
                "getBiometricAuthInfo",
                null,
            )
            if (authInfoRaw !is Map<*, *>) {
                runOnUiThread {
                    showMasterPasswordDialog(
                        req, rpDisplay, userDisplay,
                        isUnlock = true,
                        userVerification = userVerification,
                        message = null,
                    )
                }
                return
            }

            val iv = extractByteArray(authInfoRaw["iv"])
            val wrappedSecret = extractByteArray(authInfoRaw["wrappedSecret"])
            val backing = authInfoRaw["backing"] as? String ?: ""
            if (iv == null || wrappedSecret == null) {
                runOnUiThread {
                    showMasterPasswordDialog(
                        req, rpDisplay, userDisplay,
                        isUnlock = true,
                        userVerification = userVerification,
                        message = null,
                    )
                }
                return
            }

            val keystore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
            if (!keystore.containsAlias(BIOMETRIC_ALIAS)) {
                runOnUiThread {
                    showMasterPasswordDialog(
                        req, rpDisplay, userDisplay,
                        isUnlock = true,
                        userVerification = userVerification,
                        message = null,
                    )
                }
                return
            }
            val key = keystore.getKey(BIOMETRIC_ALIAS, null) as? SecretKey
            if (key == null) {
                runOnUiThread {
                    showMasterPasswordDialog(
                        req, rpDisplay, userDisplay,
                        isUnlock = true,
                        userVerification = userVerification,
                        message = null,
                    )
                }
                return
            }

            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            val allowDeviceCredential = isDeviceCredentialAllowed(key, backing)
            runOnUiThread {
                showUnlockBiometricPrompt(
                    req = req,
                    rpDisplay = rpDisplay,
                    userDisplay = userDisplay,
                    userVerification = userVerification,
                    cipher = cipher,
                    wrappedSecret = wrappedSecret,
                    allowDeviceCredential = allowDeviceCredential,
                )
            }
        } catch (e: Exception) {
            Log.w(TAG, "Biometric init fell back to password: ${e.javaClass.simpleName}")
            runOnUiThread {
                showMasterPasswordDialog(
                    req, rpDisplay, userDisplay,
                    isUnlock = true,
                    userVerification = userVerification,
                    message = null,
                )
            }
        }
    }

    private fun isDeviceCredentialAllowed(key: SecretKey, backing: String): Boolean {
        if (backing == "device_credential") return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val factory = KeyFactory.getInstance(key.algorithm, KEYSTORE_PROVIDER)
                val info = factory.getKeySpec(key, KeyInfo::class.java)
                if ((info.userAuthenticationType and KeyProperties.AUTH_DEVICE_CREDENTIAL) != 0) {
                    return true
                }
            } catch (_: Exception) {}
        }
        return false
    }

    private fun showUnlockBiometricPrompt(
        req: PendingPasskeyRequest,
        rpDisplay: String,
        userDisplay: String?,
        userVerification: String,
        cipher: Cipher,
        wrappedSecret: ByteArray,
        allowDeviceCredential: Boolean,
    ) {
        if (isFinishing || isDestroyed) return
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
                        cancelCeremony(req)
                    } else {
                        // Negative button ("Use Master Password"), lockout, no biometrics,
                        // or hardware issue: seamlessly fall back to floating password dialog.
                        showMasterPasswordDialog(
                            req = req,
                            rpDisplay = rpDisplay,
                            userDisplay = userDisplay,
                            isUnlock = true,
                            userVerification = userVerification,
                            message = null,
                        )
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
                                    NexxPassAutofillService.UNLOCK_TIMEOUT_MS,
                                )
                            } == true
                            secret.fill(0)
                            if (unlocked) {
                                // Single-step: biometric unlock already verified the user!
                                completeCeremonyAfterAuth(req)
                            } else {
                                runOnUiThread {
                                    showMasterPasswordDialog(
                                        req = req,
                                        rpDisplay = rpDisplay,
                                        userDisplay = userDisplay,
                                        isUnlock = true,
                                        userVerification = userVerification,
                                        message = "Biometric unlock failed. Enter your master password.",
                                    )
                                }
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "Biometric unwrap failed: ${e.javaClass.simpleName}")
                            runOnUiThread {
                                showMasterPasswordDialog(
                                    req = req,
                                    rpDisplay = rpDisplay,
                                    userDisplay = userDisplay,
                                    isUnlock = true,
                                    userVerification = userVerification,
                                    message = "Biometric unlock failed. Enter your master password.",
                                )
                            }
                        }
                    }
                }
            },
        )

        val subtitle = when (req.flow) {
            is PasskeyFlow.Create ->
                if (!userDisplay.isNullOrEmpty()) {
                    "Create passkey for $userDisplay on $rpDisplay"
                } else {
                    "Unlock to create passkey for $rpDisplay"
                }
            is PasskeyFlow.GetAssertion -> "Unlock to sign in to $rpDisplay"
            is PasskeyFlow.GetUnlockRelay -> "Unlock to view passkeys for $rpDisplay"
        }

        val builder = BiometricPrompt.PromptInfo.Builder()
            .setTitle("NexxPass")
            .setSubtitle(subtitle)
            .setConfirmationRequired(false)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && allowDeviceCredential) {
            builder.setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            )
        } else {
            builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            builder.setNegativeButtonText("Use Master Password")
        }

        try {
            prompt.authenticate(builder.build(), BiometricPrompt.CryptoObject(cipher))
        } catch (e: Exception) {
            Log.w(TAG, "prompt.authenticate failed: ${e.javaClass.simpleName}")
            showMasterPasswordDialog(
                req = req,
                rpDisplay = rpDisplay,
                userDisplay = userDisplay,
                isUnlock = true,
                userVerification = userVerification,
                message = null,
            )
        }
    }

    /**
     * Single-step user verification over the calling app when the vault is
     * already unlocked.
     *
     * Supports fingerprint, face, or device PIN/credential natively in a single
     * prompt, falling back to the floating master-password dialog if biometric
     * hardware is unavailable or the user chooses master password.
     */
    private fun showUserVerificationPrompt(
        req: PendingPasskeyRequest,
        rpDisplay: String,
        userDisplay: String?,
        userVerification: String,
    ) {
        if (isFinishing || isDestroyed) return

        val bm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            getSystemService(BiometricManager::class.java)
        } else null

        val canUseDeviceCred = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            bm?.canAuthenticate(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.BIOMETRIC_WEAK or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            ) == BiometricManager.BIOMETRIC_SUCCESS

        val canUseBiometric = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            bm?.canAuthenticate(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.BIOMETRIC_WEAK,
            ) == BiometricManager.BIOMETRIC_SUCCESS

        if (!canUseDeviceCred && !canUseBiometric) {
            // No biometric or device PIN configured on device: verify via
            // floating master password dialog (or proceed directly if preferred).
            showMasterPasswordDialog(
                req = req,
                rpDisplay = rpDisplay,
                userDisplay = userDisplay,
                isUnlock = false,
                userVerification = userVerification,
                message = null,
            )
            return
        }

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
                        cancelCeremony(req)
                    } else {
                        showMasterPasswordDialog(
                            req = req,
                            rpDisplay = rpDisplay,
                            userDisplay = userDisplay,
                            isUnlock = false,
                            userVerification = userVerification,
                            message = null,
                        )
                    }
                }

                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    super.onAuthenticationSucceeded(result)
                    executor.execute { completeCeremonyAfterAuth(req) }
                }
            },
        )

        val subtitle = when (req.flow) {
            is PasskeyFlow.Create ->
                if (!userDisplay.isNullOrEmpty()) {
                    "Create passkey for $userDisplay on $rpDisplay"
                } else {
                    "Confirm to create passkey for $rpDisplay"
                }
            is PasskeyFlow.GetAssertion -> "Confirm to sign in to $rpDisplay"
            is PasskeyFlow.GetUnlockRelay -> "Confirm to continue with $rpDisplay"
        }

        val builder = BiometricPrompt.PromptInfo.Builder()
            .setTitle("NexxPass")
            .setSubtitle(subtitle)
            .setConfirmationRequired(false)

        if (canUseDeviceCred) {
            builder.setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.BIOMETRIC_WEAK or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            )
        } else {
            builder.setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.BIOMETRIC_WEAK,
            )
            builder.setNegativeButtonText("Use Master Password")
        }

        try {
            prompt.authenticate(builder.build())
        } catch (e: Exception) {
            Log.w(TAG, "UV prompt failed, falling back to password: ${e.javaClass.simpleName}")
            showMasterPasswordDialog(
                req = req,
                rpDisplay = rpDisplay,
                userDisplay = userDisplay,
                isUnlock = false,
                userVerification = userVerification,
                message = null,
            )
        }
    }

    /**
     * Floating master-password dialog shown right over the calling app when
     * biometrics are not set up, fail, or the user taps "Use Master Password".
     */
    private fun showMasterPasswordDialog(
        req: PendingPasskeyRequest,
        rpDisplay: String,
        userDisplay: String?,
        isUnlock: Boolean,
        userVerification: String,
        message: String?,
    ) {
        if (isFinishing || isDestroyed) return
        activeDialog?.dismiss()

        val dialogContext = ContextThemeWrapper(this, R.style.Theme_NexxPass_AutofillDialog)
        val pad = (24 * resources.displayMetrics.density).toInt()
        val input = AppCompatEditText(dialogContext).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            hint = "Master password"
        }
        val container = FrameLayout(dialogContext).apply {
            setPadding(pad, pad / 2, pad, 0)
            addView(input)
        }

        val defaultMessage = when (req.flow) {
            is PasskeyFlow.Create ->
                if (!userDisplay.isNullOrEmpty()) {
                    "Enter your master password to create a passkey for $userDisplay on $rpDisplay."
                } else {
                    "Enter your master password to create a passkey for $rpDisplay."
                }
            is PasskeyFlow.GetAssertion ->
                "Enter your master password to sign in to $rpDisplay."
            is PasskeyFlow.GetUnlockRelay ->
                "Enter your master password to view passkeys for $rpDisplay."
        }

        val positiveLabel = if (isUnlock) "Unlock" else "Verify"
        activeDialog = AlertDialog.Builder(dialogContext)
            .setTitle(if (isUnlock) "Unlock NexxPass" else "Verify NexxPass")
            .setMessage(message ?: defaultMessage)
            .setView(container)
            .setCancelable(true)
            .setNegativeButton("Cancel") { _, _ -> cancelCeremony(req) }
            .setPositiveButton(positiveLabel, null)
            .setOnCancelListener { cancelCeremony(req) }
            .create()

        activeDialog?.setOnShowListener {
            activeDialog?.getButton(DialogInterface.BUTTON_POSITIVE)?.setOnClickListener {
                val password = input.text?.toString().orEmpty()
                if (password.isEmpty()) {
                    input.error = "Required"
                    return@setOnClickListener
                }
                activeDialog?.getButton(DialogInterface.BUTTON_POSITIVE)?.isEnabled = false
                submitMasterPassword(
                    req = req,
                    rpDisplay = rpDisplay,
                    userDisplay = userDisplay,
                    isUnlock = isUnlock,
                    userVerification = userVerification,
                    password = password,
                )
                input.text?.clear()
            }
        }
        activeDialog?.show()
    }

    private fun submitMasterPassword(
        req: PendingPasskeyRequest,
        rpDisplay: String,
        userDisplay: String?,
        isUnlock: Boolean,
        userVerification: String,
        password: String,
    ) {
        executor.execute {
            try {
                val engine = obtainEngine()
                val method = if (isUnlock) "unlockWithPassword" else "verifyMasterPassword"
                val result = engine?.let {
                    NexxPassAutofillService.queryBridge(
                        it,
                        method,
                        mapOf("password" to password),
                        NexxPassAutofillService.UNLOCK_TIMEOUT_MS,
                    )
                }
                val ok = result == true || (result is Map<*, *> && result["success"] == true)
                if (ok) {
                    runOnUiThread {
                        activeDialog?.dismiss()
                        activeDialog = null
                    }
                    completeCeremonyAfterAuth(req)
                } else {
                    runOnUiThread {
                        showMasterPasswordDialog(
                            req = req,
                            rpDisplay = rpDisplay,
                            userDisplay = userDisplay,
                            isUnlock = isUnlock,
                            userVerification = userVerification,
                            message = "Incorrect password. Please try again.",
                        )
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Master password check failed: ${e.javaClass.simpleName}")
                runOnUiThread {
                    showMasterPasswordDialog(
                        req = req,
                        rpDisplay = rpDisplay,
                        userDisplay = userDisplay,
                        isUnlock = isUnlock,
                        userVerification = userVerification,
                        message = "Verification failed. Please try again.",
                    )
                }
            }
        }
    }

    /**
     * Runs the vault operation (`create`, `get_assertion`, or `unlock_relay`)
     * now that the vault is unlocked and the user has been verified.
     */
    private fun completeCeremonyAfterAuth(req: PendingPasskeyRequest) {
        try {
            val engine = obtainEngine()
            if (engine == null) {
                runOnUiThread { cancelCeremony(req) }
                return
            }

            when (val flow = req.flow) {
                is PasskeyFlow.Create -> {
                    val preflight = NexxPassAutofillService.queryBridge(
                        engine,
                        "passkeyPreflightCreate",
                        mapOf("requestJson" to req.requestJson),
                    ) as? Map<*, *>
                    val rpDisplay = (preflight?.get("rpName") as? String)
                        ?.takeIf { it.isNotEmpty() }
                        ?: req.rpId
                    val candidatesRaw = preflight?.get("candidateLogins") as? List<*>
                    val candidates = candidatesRaw?.mapNotNull { item ->
                        val m = item as? Map<*, *> ?: return@mapNotNull null
                        val uuid = m["uuid"] as? String ?: return@mapNotNull null
                        val title = m["title"] as? String ?: rpDisplay
                        val username = m["username"] as? String ?: ""
                        Triple(uuid, title, username)
                    }.orEmpty()

                    if (candidates.isNotEmpty()) {
                        runOnUiThread {
                            showAttachTargetDialog(req, rpDisplay, candidates)
                        }
                    } else {
                        executeCreate(req, attachToRecordUuid = null)
                    }
                }
                is PasskeyFlow.GetAssertion -> {
                    val args = mutableMapOf<String, Any?>(
                        "origin" to req.origin,
                        "requestJson" to req.requestJson,
                        "credentialId" to flow.credentialId,
                    )
                    if (req.clientDataHash != null) {
                        args["clientDataHash"] = req.clientDataHash
                    }
                    val res = NexxPassAutofillService.queryBridge(
                        engine,
                        "passkeyCompleteAssertion",
                        args,
                        NexxPassAutofillService.UNLOCK_TIMEOUT_MS,
                    ) as? Map<*, *>
                    val ok = res?.get("ok") == true
                    val responseJson = res?.get("assertionResponseJson") as? String
                    if (ok && !responseJson.isNullOrEmpty()) {
                        runOnUiThread {
                            PasskeyCompletionManager.completeAssertion(this, responseJson, req.clientDataHash)
                        }
                    } else {
                        val err = res?.get("error") as? String ?: "Passkey assertion failed"
                        Log.w(TAG, "passkeyCompleteAssertion failed: $err")
                        runOnUiThread {
                            PasskeyCompletionManager.completeAssertionError(this, err)
                        }
                    }
                }
                is PasskeyFlow.GetUnlockRelay -> {
                    val raw = NexxPassAutofillService.queryBridge(
                        engine,
                        "discoverPasskeysForRp",
                        mapOf(
                            "rpId" to req.rpId,
                            "requestJson" to req.requestJson,
                        ),
                        NexxPassAutofillService.UNLOCK_TIMEOUT_MS,
                    )
                    val descriptors = (raw as? List<*>)?.mapNotNull { item ->
                        @Suppress("UNCHECKED_CAST")
                        item as? Map<String, Any?>
                    }.orEmpty()
                    runOnUiThread {
                        PasskeyCompletionManager.completeGetEntriesFromDescriptors(
                            this,
                            req,
                            descriptors,
                        )
                    }
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "completeCeremonyAfterAuth failed: ${e.javaClass.simpleName}", e)
            runOnUiThread { cancelCeremony(req) }
        }
    }

    /**
     * Floating dialog shown over the calling app when the vault already holds
     * one or more logins for `rpId` that do not yet have a passkey.
     */
    private fun showAttachTargetDialog(
        req: PendingPasskeyRequest,
        rpDisplay: String,
        candidates: List<Triple<String, String, String>>,
    ) {
        if (isFinishing || isDestroyed) return
        activeDialog?.dismiss()

        val dialogContext = ContextThemeWrapper(this, R.style.Theme_NexxPass_AutofillDialog)
        val labels = buildList {
            for ((_, title, username) in candidates) {
                if (username.isNotEmpty()) {
                    add("$title ($username)")
                } else {
                    add(title)
                }
            }
            add("Save as new passkey entry")
        }.toTypedArray()

        activeDialog = AlertDialog.Builder(dialogContext)
            .setTitle("Save passkey for $rpDisplay")
            .setItems(labels) { dialog, which ->
                dialog.dismiss()
                activeDialog = null
                val chosenUuid = if (which in candidates.indices) {
                    candidates[which].first
                } else {
                    null
                }
                executor.execute {
                    executeCreate(req, attachToRecordUuid = chosenUuid)
                }
            }
            .setNegativeButton("Cancel") { _, _ -> cancelCeremony(req) }
            .setOnCancelListener { cancelCeremony(req) }
            .create()
        activeDialog?.show()
    }

    private fun executeCreate(
        req: PendingPasskeyRequest,
        attachToRecordUuid: String?,
    ) {
        try {
            val challengeInRequest = try {
                org.json.JSONObject(req.requestJson).optString("challenge")
            } catch (_: Exception) {
                "<unparseable>"
            }
            if (Log.isLoggable(TAG, Log.DEBUG)) {
                Log.d(
                    TAG,
                    "executeCreate: origin=${req.origin} rpId=${req.rpId} " +
                        "pkg=${req.callingPackage} challenge=$challengeInRequest " +
                        "clientDataHash=${req.clientDataHash?.joinToString("") { "%02x".format(it) } ?: "null"}",
                )
            }
            val engine = obtainEngine()
            if (engine == null) {
                runOnUiThread {
                    PasskeyCompletionManager.completeCreateError(this, "Vault engine unavailable")
                }
                return
            }
            val res = NexxPassAutofillService.queryBridge(
                engine,
                "passkeyCompleteCreate",
                mapOf(
                    "origin" to req.origin,
                    "requestJson" to req.requestJson,
                    "attachToRecordUuid" to (attachToRecordUuid ?: ""),
                ),
                NexxPassAutofillService.UNLOCK_TIMEOUT_MS,
            ) as? Map<*, *>
            val ok = res?.get("ok") == true
            val responseJson = res?.get("registrationResponseJson") as? String
            if (ok && !responseJson.isNullOrEmpty()) {
                runOnUiThread {
                    PasskeyCompletionManager.completeCreate(this, responseJson, req.clientDataHash)
                }
            } else {
                val err = res?.get("error") as? String ?: "Passkey creation failed"
                Log.w(TAG, "passkeyCompleteCreate failed: $err")
                runOnUiThread {
                    PasskeyCompletionManager.completeCreateError(this, err)
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "executeCreate failed: ${e.javaClass.simpleName}", e)
            runOnUiThread {
                PasskeyCompletionManager.completeCreateError(
                    this,
                    "Passkey creation failed",
                )
            }
        }
    }

    private fun cancelCeremony(req: PendingPasskeyRequest? = activeRequest) {
        activeDialog?.dismiss()
        activeDialog = null
        when (req?.flow) {
            is PasskeyFlow.Create ->
                PasskeyCompletionManager.completeCreateCancelled(this)
            is PasskeyFlow.GetAssertion ->
                PasskeyCompletionManager.completeAssertionCancelled(this)
            else ->
                PasskeyCompletionManager.completeGetCancelled(this)
        }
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
