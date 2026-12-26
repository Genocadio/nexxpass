package com.nexxserve.nexxpass.passkey

import com.nexxserve.nexxpass.autofill.AutofillEngineManager
import com.nexxserve.nexxpass.autofill.AutofillWorker
import android.graphics.drawable.Icon
import android.os.Build
import android.os.CancellationSignal
import android.os.OutcomeReceiver
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.credentials.exceptions.ClearCredentialException
import androidx.credentials.exceptions.ClearCredentialUnsupportedException
import androidx.credentials.exceptions.CreateCredentialCancellationException
import androidx.credentials.exceptions.CreateCredentialException
import androidx.credentials.exceptions.CreateCredentialUnknownException
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.GetCredentialUnknownException
import androidx.credentials.provider.AuthenticationAction
import androidx.credentials.provider.BeginCreateCredentialRequest
import androidx.credentials.provider.BeginCreateCredentialResponse
import androidx.credentials.provider.BeginCreatePublicKeyCredentialRequest
import androidx.credentials.provider.BeginGetCredentialRequest
import androidx.credentials.provider.BeginGetCredentialResponse
import androidx.credentials.provider.BeginGetPublicKeyCredentialOption
import androidx.credentials.provider.CreateEntry
import androidx.credentials.provider.CredentialProviderService
import androidx.credentials.provider.ProviderClearCredentialStateRequest
import androidx.credentials.provider.PublicKeyCredentialEntry
import com.nexxserve.nexxpass.R
import org.json.JSONObject

/**
 * NexxPass credential provider (passkeys, Android 14+).
 *
 * A thin shell: the framework calls in on the **main thread**, so the begin-get
 * hands its vault work to [worker] (the bridge refuses to block the main
 * thread) and answers through the callback from there. We answer with
 * entries / an unlock action / a create entry, and the
 * user's eventual pick fires a PendingIntent back into this process (through
 * [PasskeyTrampolineActivity] → MainActivity → Flutter).
 *
 * ## Origin policy
 *
 * The origin that lands in `clientDataJSON` is computed here, once, from
 * [CallingAppInfo][androidx.credentials.provider.CallingAppInfo] via
 * [PasskeyOrigin], and then carried through the PendingIntent to Flutter and
 * into the Rust core. Kotlin owns origin validation; the Rust core never
 * derives one.
 *
 * ## Lock state
 *
 * The vault session (and therefore the Rust bridge) lives in the main Flutter
 * engine's isolate, shared process-wide. We reach it through the same
 * [AutofillEngineManager.obtainEngine] + bridge the autofill service uses.
 * When the vault is locked we do not unlock here — we hand back an
 * [AuthenticationAction] whose PendingIntent brings MainActivity up, lets
 * Flutter run its unlock UI, and answers the begin-get with credential
 * entries once the vault is open.
 */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class NexxPassCredentialProviderService : CredentialProviderService() {

    companion object {
        private const val TAG = "NexxPassPasskey"

        /** Bridge method Flutter implements on the autofill channel. */
        private const val METHOD_DISCOVER_PASSKEYS = "discoverPasskeysForRp"

        /** How long a begin-get waits for the Dart bridge to answer. */
        private const val BRIDGE_QUERY_TIMEOUT_MS = 3000L
    }

    /** Vault queries for begin-get run here, never on the main thread. */
    private val worker = AutofillWorker.newExecutor("nexxpass-passkey-begin")

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }

    // ── Begin create ─────────────────────────────────────────────────────────

    override fun onBeginCreateCredentialRequest(
        request: BeginCreateCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginCreateCredentialResponse, CreateCredentialException>,
    ) {
        if (request !is BeginCreatePublicKeyCredentialRequest) {
            // The provider declares only the public-key capability, so a
            // password-credential request is a framework bug or a spoof.
            Log.w(TAG, "onBeginCreateCredentialRequest: non-public-key request")
            callback.onError(CreateCredentialUnknownException("Only passkeys are supported"))
            return
        }

        // A phone with no screen lock is still offered as a save target: the
        // ceremony then proves user verification with the master password
        // (see PasskeyTrampolineActivity), never by the open vault alone.

        // The framework exposes the raw options JSON directly on the request
        // (no candidate-query bundle dance needed for the public-key type).
        val requestJson = request.requestJson
        if (requestJson.isEmpty()) {
            Log.w(TAG, "onBeginCreateCredentialRequest: missing request JSON")
            callback.onError(CreateCredentialUnknownException("Malformed request"))
            return
        }

        val callingApp = request.callingAppInfo
        if (callingApp == null) {
            Log.w(TAG, "onBeginCreateCredentialRequest: no calling app")
            callback.onError(CreateCredentialUnknownException("Cannot identify caller"))
            return
        }
        val origin = PasskeyOrigin.compute(callingApp, this)
        if (origin == null) {
            Log.w(TAG, "onBeginCreateCredentialRequest: cannot derive origin")
            callback.onError(CreateCredentialUnknownException("Cannot identify caller"))
            return
        }
        val rpId = parseRpId(requestJson, isCreation = true)
        if (rpId.isNullOrEmpty()) {
            callback.onError(CreateCredentialUnknownException("Malformed request"))
            return
        }
        // NexxPass creates ES256 keys only. When the site does not accept
        // them, NexxPass offers no entry and the system shows the other
        // providers instead of creating a credential the site would reject.
        if (!PasskeyAlgorithms.acceptsEs256(requestJson)) {
            Log.i(TAG, "onBeginCreateCredentialRequest: site does not accept ES256")
            callback.onResult(BeginCreateCredentialResponse.Builder().build())
            return
        }
        val callingPackage = callingApp.packageName
        val clientDataHash = (request as? BeginCreatePublicKeyCredentialRequest)?.clientDataHash

        // NexxPass is single-vault: one CreateEntry, auto-selected, so the
        // system shows the least possible ceremony before Flutter takes over.
        val pendingIntent = PasskeyPendingIntentManager.forCreate(
            context = this,
            requestJson = requestJson,
            origin = origin,
            rpId = rpId,
            callingPackage = callingPackage,
            clientDataHash = clientDataHash,
        )
        val entry = CreateEntry
            .Builder(
                /* accountName = */ getString(R.string.passkey_vault_name),
                /* pendingIntent = */ pendingIntent,
            )
            .setDescription(getString(R.string.passkey_create_description))
            .setAutoSelectAllowed(true)
            .build()

        Log.i(TAG, "onBeginCreateCredentialRequest: offering create entry")
        callback.onResult(
            BeginCreateCredentialResponse.Builder()
                .setCreateEntries(listOf(entry))
                .build(),
        )
    }

    // ── Begin get ────────────────────────────────────────────────────────────

    override fun onBeginGetCredentialRequest(
        request: BeginGetCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginGetCredentialResponse, GetCredentialException>,
    ) {
        val option = request.beginGetCredentialOptions
            .filterIsInstance<BeginGetPublicKeyCredentialOption>()
            .firstOrNull()
        if (option == null) {
            Log.w(TAG, "onBeginGetCredentialRequest: no public-key option")
            callback.onError(GetCredentialUnknownException("No public-key option"))
            return
        }

        // The framework exposes the raw options JSON directly on the option.
        val requestJson = option.requestJson
        if (requestJson.isEmpty()) {
            Log.w(TAG, "onBeginGetCredentialRequest: missing request JSON")
            callback.onError(GetCredentialUnknownException("Malformed request"))
            return
        }

        val callingApp = request.callingAppInfo
        if (callingApp == null) {
            Log.w(TAG, "onBeginGetCredentialRequest: no calling app")
            callback.onError(GetCredentialUnknownException("Cannot identify caller"))
            return
        }
        val origin = PasskeyOrigin.compute(callingApp, this)
        if (origin == null) {
            Log.w(TAG, "onBeginGetCredentialRequest: cannot derive origin")
            callback.onError(GetCredentialUnknownException("Cannot identify caller"))
            return
        }
        val rpId = parseRpId(requestJson, isCreation = false)
        if (rpId.isNullOrEmpty()) {
            callback.onError(GetCredentialUnknownException("Malformed request"))
            return
        }
        val callingPackage = callingApp.packageName
        val clientDataHash = option.clientDataHash

        try {
            worker.execute {
                if (cancellationSignal.isCanceled) return@execute
                try {
                    answerBeginGet(
                        request, option, requestJson, origin, rpId,
                        callingPackage, clientDataHash, callback,
                    )
                } catch (e: Exception) {
                    Log.e(TAG, "onBeginGetCredentialRequest failed: ${e.javaClass.simpleName}")
                    callback.onError(GetCredentialUnknownException("Vault did not answer"))
                }
            }
        } catch (e: java.util.concurrent.RejectedExecutionException) {
            callback.onError(GetCredentialUnknownException("NexxPass is shutting down"))
        }
    }

    /** The begin-get answer, off the main thread so the bridge can be asked. */
    private fun answerBeginGet(
        request: BeginGetCredentialRequest,
        option: BeginGetPublicKeyCredentialOption,
        requestJson: String,
        origin: String,
        rpId: String,
        callingPackage: String,
        clientDataHash: ByteArray?,
        callback: OutcomeReceiver<BeginGetCredentialResponse, GetCredentialException>,
    ) {
        // Reach the shared vault session. A null engine (bridge still coming up)
        // is treated as locked: the unlock row brings the app up either way.
        val unlocked = isVaultUnlocked()
        Log.i(TAG, "onBeginGetCredentialRequest: vaultUnlocked=$unlocked")
        if (!unlocked) {
            Log.i(TAG, "onBeginGetCredentialRequest: locked, offering unlock action")
            val unlockIntent = PasskeyPendingIntentManager.forUnlockRelay(
                context = this,
                requestJson = requestJson,
                origin = origin,
                rpId = rpId,
                callingPackage = callingPackage,
                beginGetRequest = request,
                clientDataHash = clientDataHash,
            )
            callback.onResult(
                BeginGetCredentialResponse(
                    authenticationActions = listOf(
                        AuthenticationAction(
                            title = getString(R.string.passkey_unlock_title),
                            pendingIntent = unlockIntent,
                        ),
                    ),
                ),
            )
            return
        }

        // Unlocked: discover matching passkeys and offer one entry each.
        val descriptors = discoverPasskeys(rpId, requestJson)
        if (descriptors == null) {
            callback.onError(GetCredentialUnknownException("Vault did not answer"))
            return
        }
        if (descriptors.isEmpty()) {
            // Nothing to offer: an empty answer, so the sheet shows the
            // other providers (or "no sign-in") instead of an error.
            Log.i(TAG, "onBeginGetCredentialRequest: no matching passkeys")
            callback.onResult(BeginGetCredentialResponse())
            return
        }
        Log.i(TAG, "onBeginGetCredentialRequest: offering ${descriptors.size} entries")

        val entries = descriptors.map { d ->
            PublicKeyCredentialEntry
                .Builder(
                    /* context = */ this,
                    /* username = */ d.userName ?: d.userDisplayName ?: d.title,
                    /* pendingIntent = */ PasskeyPendingIntentManager.forGetAssertion(
                        context = this,
                        credentialId = d.credentialId,
                        requestJson = requestJson,
                        origin = origin,
                        rpId = rpId,
                        callingPackage = callingPackage,
                        clientDataHash = clientDataHash,
                    ),
                    /* beginGetPublicKeyCredentialOption = */ option,
                )
                .setDisplayName(d.title)
                .setIcon(Icon.createWithResource(this, R.mipmap.ic_launcher))
                // The RP asked for exactly this rpId and (usually) an explicit
                // allowCredentials list, so the match list is already narrow;
                // auto-select only when there is a single candidate.
                .setAutoSelectAllowed(descriptors.size == 1)
                .build()
        }
        callback.onResult(BeginGetCredentialResponse(credentialEntries = entries))
    }

    override fun onClearCredentialStateRequest(
        request: ProviderClearCredentialStateRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<Void?, ClearCredentialException>,
    ) {
        // NexxPass holds no per-provider state to clear; the vault is the
        // single source of truth and is not touched by the framework.
        callback.onError(ClearCredentialUnsupportedException())
    }

    // ── Bridge helpers ───────────────────────────────────────────────────────

    /** Whether the shared vault session is unlocked, via the Dart bridge. */
    private fun isVaultUnlocked(): Boolean {
        val engine = AutofillEngineManager.obtainEngine(this) ?: return false
        val result = AutofillEngineManager.queryBridge(
            engine,
            "isUnlocked",
            null,
            BRIDGE_QUERY_TIMEOUT_MS,
        )
        return result == true
    }

    /**
     * The stored passkeys scoped to [rpId], projected for the picker (no
     * private keys). Null when the bridge did not answer.
     */
    private fun discoverPasskeys(
        rpId: String,
        requestJson: String? = null,
    ): List<PasskeyDescriptorView>? {
        val engine = AutofillEngineManager.obtainEngine(this) ?: return null
        val raw = AutofillEngineManager.queryBridge(
            engine,
            METHOD_DISCOVER_PASSKEYS,
            mapOf<String, Any?>(
                "rpId" to rpId,
                "requestJson" to requestJson,
            ),
            BRIDGE_QUERY_TIMEOUT_MS,
        )
        if (raw !is List<*>) return null
        return raw.mapNotNull { item ->
            val map = item as? Map<*, *> ?: return@mapNotNull null
            val credentialId = map["credentialId"] as? String ?: return@mapNotNull null
            val title = map["title"] as? String ?: return@mapNotNull null
            PasskeyDescriptorView(
                credentialId = credentialId,
                title = title,
                userName = map["userName"] as? String,
                userDisplayName = map["userDisplayName"] as? String,
            )
        }
    }

    /**
     * The rp id a request is scoped to. Creation options nest it under `rp`;
     * request options carry it at the top level.
     */
    private fun parseRpId(requestJson: String, isCreation: Boolean): String? = try {
        val obj = JSONObject(requestJson)
        if (isCreation) {
            obj.optJSONObject("rp")?.optString("id").orEmpty().ifEmpty { null }
        } else {
            obj.optString("rpId").orEmpty().ifEmpty { null }
        }
    } catch (e: Exception) {
        Log.w(TAG, "parseRpId: ${e.javaClass.simpleName}")
        null
    }
}

/** Picker projection of a stored passkey, as the bridge reports it. */
private data class PasskeyDescriptorView(
    val credentialId: String,
    val title: String,
    val userName: String?,
    val userDisplayName: String?,
)
