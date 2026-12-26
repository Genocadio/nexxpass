package com.nexxserve.nexxpass.passkey

import com.nexxserve.nexxpass.autofill.AutofillEngineManager
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.app.KeyguardManager
import android.util.Log
import android.view.ContextThemeWrapper
import android.view.WindowManager
import androidx.appcompat.app.AlertDialog
import androidx.credentials.CreatePublicKeyCredentialRequest
import androidx.credentials.GetPublicKeyCredentialOption
import androidx.credentials.provider.PendingIntentHandler
import androidx.fragment.app.FragmentActivity
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.nexxserve.nexxpass.R
import com.nexxserve.nexxpass.autofill.AutofillSession
import com.nexxserve.nexxpass.autofill.VaultUnlockCascade
import io.flutter.embedding.engine.FlutterEngine
import java.util.concurrent.Executors

/**
 * In-place translucent Activity for WebAuthn / Passkey ceremonies (`create`,
 * `get_assertion`, and `unlock_relay`).
 *
 * Runs directly on top of the calling browser or app — never launching
 * `MainActivity` or switching tasks — so:
 *  1. Android's Credential Manager `PendingIntent` result stays in the caller's
 *     task and is never prematurely cancelled by a cross-task activity launch.
 *  2. Unlocking the vault (via the shared [VaultUnlockCascade]: biometric,
 *     device PIN/credential, or Material master-password popup) happens in a
 *     **single step** right over the calling app and satisfies WebAuthn user
 *     verification (`uv`) without prompting a second time.
 *  3. When the vault is already unlocked, user verification uses the same
 *     cascade in verify-only mode directly over the calling app, then returns
 *     the signed credential response immediately.
 *  4. On a phone with no screen lock there is no biometric key, so every
 *     ceremony proves the user with the master password, and it always asks,
 *     even when the site sends `userVerification: "discouraged"`: an open
 *     vault on a phone anyone can pick up must not create or sign silently.
 */
class PasskeyTrampolineActivity : FragmentActivity() {

    companion object {
        private const val TAG = "NexxPassPasskey"

        /** The unlock a relay just did, for its own assertion (one prompt). */
        internal val ceremonySlot = PasskeyCeremonySlot(SystemClock::elapsedRealtime)
    }

    private fun ceremonyOf(req: PendingPasskeyRequest) = PasskeyCeremonySlot.ceremonyOf(
        callingPackage = req.callingPackage,
        rpId = req.rpId,
        origin = req.origin,
        requestJson = req.requestJson,
        clientDataHash = req.clientDataHash,
    )

    private val executor = Executors.newSingleThreadExecutor()
    private var activeDialog: AlertDialog? = null
    private var activeRequest: PendingPasskeyRequest? = null

    private val unlockCascade = VaultUnlockCascade(
        activity = this,
        executor = executor,
        engineProvider = { obtainEngine() },
        bridgeTimeoutMs = AutofillEngineManager.UNLOCK_TIMEOUT_MS,
    )

    private fun obtainEngine(): FlutterEngine? = AutofillEngineManager.obtainEngine(
        this,
        AutofillEngineManager.UNLOCK_ENGINE_READY_TIMEOUT_MS,
    )

    private fun queryLockEpoch(engine: FlutterEngine): Long {
        val raw = AutofillEngineManager.queryBridge(engine, "lockEpoch", null)
        return (raw as? Number)?.toLong() ?: -1L
    }

    private var sessionAcquired = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AutofillSession.acquire()
        AutofillSession.noteAutofillActivity()
        sessionAcquired = true
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE,
        )
        window.decorView.filterTouchesWhenObscured = true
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
        unlockCascade.dismiss()
        if (sessionAcquired) {
            AutofillSession.release()
            sessionAcquired = false
        }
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

        val enrichedRequest = enrichFromFrameworkIntent(intent, baseRequest)
        activeRequest = enrichedRequest
        startInPlaceCeremony(enrichedRequest)
    }

    /**
     * Reads the `Provider*CredentialRequest` attached to [intent] by the
     * Android 14+ Credential Manager framework so we pick up any framework-supplied
     * `clientDataHash` or fresh `CallingAppInfo` origin.
     *
     * Deliberately ignores `providerReq.biometricPromptResult`: our provider
     * entries do not attach a Keystore-backed `BiometricPromptData`, and the
     * extras arrive on a `FLAG_MUTABLE` PendingIntent, so user verification is
     * always proven by [VaultUnlockCascade] in-process.
     */
    private fun enrichFromFrameworkIntent(
        intent: Intent?,
        base: PendingPasskeyRequest,
    ): PendingPasskeyRequest {
        var origin = PasskeyOrigin.normalizeOrigin(base.origin)
        var clientDataHash = base.clientDataHash
        var requestJson = base.requestJson

        if (intent != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                when (base.flow) {
                    is PasskeyFlow.Create -> {
                        val providerReq =
                            PendingIntentHandler.retrieveProviderCreateCredentialRequest(intent)
                        if (providerReq != null) {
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
                            val derivedOrigin = PasskeyOrigin.compute(providerReq.callingAppInfo, this)
                            if (!derivedOrigin.isNullOrEmpty()) {
                                origin = PasskeyOrigin.normalizeOrigin(derivedOrigin)
                            }
                        }
                    }
                    is PasskeyFlow.GetAssertion -> {
                        val providerReq =
                            PendingIntentHandler.retrieveProviderGetCredentialRequest(intent)
                        if (providerReq != null) {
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
                            val derivedOrigin = PasskeyOrigin.compute(providerReq.callingAppInfo, this)
                            if (!derivedOrigin.isNullOrEmpty()) {
                                origin = PasskeyOrigin.normalizeOrigin(derivedOrigin)
                            }
                        }
                    }
                    is PasskeyFlow.GetUnlockRelay -> {
                        val beginReq =
                            PendingIntentHandler.retrieveBeginGetCredentialRequest(intent)
                        val derivedOrigin = beginReq?.callingAppInfo?.let {
                            PasskeyOrigin.compute(it, this)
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

        return base.copy(
            origin = origin,
            requestJson = requestJson,
            clientDataHash = clientDataHash,
        )
    }

    private fun startInPlaceCeremony(req: PendingPasskeyRequest) {
        executor.execute {
            try {
                val engine = obtainEngine()
                if (engine == null) {
                    ceremonySlot.clear()
                    runOnUiThread {
                        unlockCascade.start(
                            subtitle = ceremonySubtitle(req, req.rpId, null, unlock = true),
                            defaultPasswordMessage = "Unlock NexxPass to continue.",
                            verifyOnly = false,
                            callback = object : VaultUnlockCascade.Callback {
                                override fun onUnlocked() {
                                    executor.execute {
                                        completeCeremonyAfterAuth(req, userVerified = true)
                                    }
                                }
                                override fun onCanceled() = cancelCeremony(req)
                            },
                        )
                    }
                    return@execute
                }

                val alreadyUnlocked = AutofillEngineManager.queryBridge(
                    engine,
                    "isUnlocked",
                    null,
                ) as? Boolean ?: false

                var rpDisplay = req.rpId
                var userDisplay: String? = null
                var userVerification = "preferred"

                when (req.flow) {
                    is PasskeyFlow.Create -> {
                        val preflight = AutofillEngineManager.queryBridge(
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
                        val preflight = AutofillEngineManager.queryBridge(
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
                    // satisfies user verification in a single step. Any
                    // earlier unlock recorded for a relay no longer stands.
                    ceremonySlot.clear()
                    runOnUiThread {
                        unlockCascade.start(
                            subtitle = ceremonySubtitle(req, rpDisplay, userDisplay, unlock = true),
                            defaultPasswordMessage = defaultPasswordMessage(req, rpDisplay, userDisplay),
                            verifyOnly = false,
                            callback = object : VaultUnlockCascade.Callback {
                                override fun onUnlocked() {
                                    executor.execute {
                                        completeCeremonyAfterAuth(req, userVerified = true)
                                    }
                                }
                                override fun onCanceled() = cancelCeremony(req)
                            },
                        )
                    }
                    return@execute
                }

                // Vault is already unlocked.
                if (req.flow is PasskeyFlow.GetUnlockRelay) {
                    completeCeremonyAfterAuth(req, userVerified = false)
                    return@execute
                }

                // Without a screen lock the phone itself guards nothing, so the
                // master password is asked for every create and sign-in, even
                // when the site would skip verification.
                val needsVerification =
                    userVerification != "discouraged" || !deviceCanVerifyUser()
                if (!needsVerification) {
                    completeCeremonyAfterAuth(req, userVerified = false)
                    return@execute
                }

                // The vault was unlocked moments ago by this same request's
                // relay (same app, site, origin, challenge, and Rust lock
                // epoch): that unlock was the user verification, so do not ask
                // twice. Any lock in between bumps lockEpoch and rejects reuse.
                val ceremony = ceremonyOf(req)
                if (req.flow is PasskeyFlow.GetAssertion && ceremony != null) {
                    val currentEpoch = queryLockEpoch(engine)
                    if (currentEpoch > 0L && ceremonySlot.consume(ceremony, currentEpoch)) {
                        Log.i(TAG, "Assertion reuses the relay's unlock (one prompt)")
                        completeCeremonyAfterAuth(req, userVerified = true)
                        return@execute
                    }
                }

                runOnUiThread {
                    unlockCascade.start(
                        subtitle = ceremonySubtitle(req, rpDisplay, userDisplay, unlock = false),
                        defaultPasswordMessage = defaultPasswordMessage(req, rpDisplay, userDisplay),
                        verifyOnly = true,
                        callback = object : VaultUnlockCascade.Callback {
                            override fun onUnlocked() {
                                executor.execute {
                                    completeCeremonyAfterAuth(req, userVerified = true)
                                }
                            }
                            override fun onCanceled() = cancelCeremony(req)
                        },
                    )
                }
            } catch (e: Exception) {
                Log.e(TAG, "Ceremony start failed: ${e.javaClass.simpleName}", e)
                runOnUiThread { cancelCeremony(req) }
            }
        }
    }

    /** True when the phone has a screen lock (PIN, pattern, password). */
    private fun deviceCanVerifyUser(): Boolean =
        getSystemService(KeyguardManager::class.java)?.isDeviceSecure == true

    /** Subtitle shown on the biometric / verification prompt. */
    private fun ceremonySubtitle(
        req: PendingPasskeyRequest,
        rpDisplay: String,
        userDisplay: String?,
        unlock: Boolean,
    ): String {
        val action = if (unlock) "Unlock to" else "Confirm to"
        return when (req.flow) {
            is PasskeyFlow.Create ->
                if (!userDisplay.isNullOrEmpty()) {
                    "Create passkey for $userDisplay on $rpDisplay"
                } else {
                    "$action create passkey for $rpDisplay"
                }
            is PasskeyFlow.GetAssertion -> "$action sign in to $rpDisplay"
            is PasskeyFlow.GetUnlockRelay -> "$action view passkeys for $rpDisplay"
        }
    }

    /** Default body copy for the master-password dialog of a ceremony. */
    private fun defaultPasswordMessage(
        req: PendingPasskeyRequest,
        rpDisplay: String,
        userDisplay: String?,
    ): String = when (req.flow) {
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

    /**
     * Runs the vault operation (`create`, `get_assertion`, or `unlock_relay`)
     * now that the vault is unlocked and user verification has been settled.
     */
    private fun completeCeremonyAfterAuth(
        req: PendingPasskeyRequest,
        userVerified: Boolean,
    ) {
        try {
            val engine = obtainEngine()
            if (engine == null) {
                runOnUiThread { cancelCeremony(req) }
                return
            }

            when (val flow = req.flow) {
                is PasskeyFlow.Create -> {
                    val preflight = AutofillEngineManager.queryBridge(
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
                            showAttachTargetDialog(req, rpDisplay, candidates, userVerified)
                        }
                    } else {
                        executeCreate(req, attachToRecordUuid = null, userVerified = userVerified)
                    }
                }
                is PasskeyFlow.GetAssertion -> {
                    val enrichedRequestJson = try {
                        val obj = org.json.JSONObject(req.requestJson)
                        obj.put("userVerified", userVerified)
                        obj.optJSONObject("publicKey")?.put("userVerified", userVerified)
                        obj.toString()
                    } catch (_: Throwable) {
                        req.requestJson
                    }
                    val args = mutableMapOf<String, Any?>(
                        "origin" to req.origin,
                        "requestJson" to enrichedRequestJson,
                        "credentialId" to flow.credentialId,
                        "userVerified" to userVerified,
                    )
                    if (req.clientDataHash != null) {
                        args["clientDataHash"] = req.clientDataHash
                    }
                    val res = AutofillEngineManager.queryBridge(
                        engine,
                        "passkeyCompleteAssertion",
                        args,
                        AutofillEngineManager.UNLOCK_TIMEOUT_MS,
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
                    val raw = AutofillEngineManager.queryBridge(
                        engine,
                        "discoverPasskeysForRp",
                        mapOf(
                            "rpId" to req.rpId,
                            "requestJson" to req.requestJson,
                        ),
                        AutofillEngineManager.UNLOCK_TIMEOUT_MS,
                    )
                    val descriptors = (raw as? List<*>)?.mapNotNull { item ->
                        @Suppress("UNCHECKED_CAST")
                        item as? Map<String, Any?>
                    }.orEmpty()
                    // Only a real unlock (not an already-open vault) that
                    // found passkeys may stand in for the assertion's prompt,
                    // bound to Rust's current monotonic lockEpoch.
                    if (userVerified && descriptors.isNotEmpty()) {
                        AutofillSession.noteAutofillActivity()
                        val epoch = queryLockEpoch(engine)
                        val ceremony = ceremonyOf(req)
                        if (epoch > 0L && ceremony != null) {
                            ceremonySlot.record(ceremony, epoch)
                            Log.i(TAG, "Relay unlock recorded for its assertion")
                        } else {
                            ceremonySlot.clear()
                        }
                    } else {
                        ceremonySlot.clear()
                    }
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
        userVerified: Boolean,
    ) {
        if (isFinishing || isDestroyed) return
        activeDialog?.dismiss()

        // Same Material popup theme as the unlock dialog: this chooser also
        // floats over the calling app during a passkey save.
        val dialogContext = ContextThemeWrapper(this, R.style.Theme_NexxPass_UnlockDialog)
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

        activeDialog = MaterialAlertDialogBuilder(dialogContext)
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
                    executeCreate(req, attachToRecordUuid = chosenUuid, userVerified = userVerified)
                }
            }
            .setNegativeButton("Cancel") { _, _ -> cancelCeremony(req) }
            .setOnCancelListener { cancelCeremony(req) }
            .create()
        activeDialog?.show()
        activeDialog?.window?.decorView?.filterTouchesWhenObscured = true
    }

    private fun executeCreate(
        req: PendingPasskeyRequest,
        attachToRecordUuid: String?,
        userVerified: Boolean,
    ) {
        try {
            if (Log.isLoggable(TAG, Log.DEBUG)) {
                Log.d(TAG, "executeCreate: starting passkey creation")
            }
            val engine = obtainEngine()
            if (engine == null) {
                runOnUiThread {
                    PasskeyCompletionManager.completeCreateError(this, "Vault engine unavailable")
                }
                return
            }
            val enrichedRequestJson = try {
                val obj = org.json.JSONObject(req.requestJson)
                obj.put("userVerified", userVerified)
                obj.optJSONObject("publicKey")?.put("userVerified", userVerified)
                obj.toString()
            } catch (_: Throwable) {
                req.requestJson
            }
            val res = AutofillEngineManager.queryBridge(
                engine,
                "passkeyCompleteCreate",
                mapOf(
                    "origin" to req.origin,
                    "requestJson" to enrichedRequestJson,
                    "attachToRecordUuid" to (attachToRecordUuid ?: ""),
                    "userVerified" to userVerified,
                ),
                AutofillEngineManager.UNLOCK_TIMEOUT_MS,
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
        ceremonySlot.clear()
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
}
