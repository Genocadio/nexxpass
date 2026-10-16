package com.nexxserve.nexxpass.passkey

import android.content.Intent
import android.os.Bundle
import androidx.credentials.provider.BeginGetCredentialRequest
import androidx.credentials.provider.BeginGetPublicKeyCredentialOption
import java.util.concurrent.atomic.AtomicReference

/**
 * The kind of passkey flow a pending request represents. The trampoline
 * activity encodes this in the PendingIntent extras so MainActivity (and the
 * Flutter side it drives) knows what result shape the system is waiting for.
 */
sealed class PasskeyFlow {
    /** Assertion for one specific credential: produce a `GetCredentialResponse`. */
    data class GetAssertion(val credentialId: String) : PasskeyFlow()

    /** The vault was locked when the request arrived; after unlock, re-enter
     *  the begin-get flow and answer with a `BeginGetCredentialResponse` of
     *  credential entries (the system then shows its own picker). */
    data object GetUnlockRelay : PasskeyFlow()

    /** Registration: produce a `CreatePublicKeyCredentialResponse`. */
    data object Create : PasskeyFlow()

    /** Stable string key used across the Dart method channel. */
    val kind: String
        get() = when (this) {
            is GetAssertion -> "get_assertion"
            is GetUnlockRelay -> "unlock_relay"
            is Create -> "create"
        }
}

/**
 * One pending passkey request, encoded into the PendingIntent the provider
 * service hands the system and decoded again by the trampoline.
 *
 * Everything a ceremony needs — the WebAuthn options JSON, the caller-derived
 * origin, the RP id, the calling package — travels as plain String extras on
 * an **explicit, package-scoped** Intent (see [PasskeyPendingIntentManager]).
 * That is deliberate: the framework re-delivers a PendingIntent across process
 * and configuration boundaries, and an in-memory slot alone would lose the
 * request the moment the system killed a backgrounded process. The
 * [PasskeyRequestStore] below is only the trampoline → MainActivity hand-off
 * within one process lifetime.
 *
 * [beginGetRequestBundle] is carried for the unlock-relay flow only: once the
 * vault is unlocked, Kotlin must rebuild `PublicKeyCredentialEntry`s, and each
 * entry needs the original `BeginGetPublicKeyCredentialOption` the framework
 * gave us. The option itself is not Parcelable, so the whole request is
 * round-tripped through [BeginGetCredentialRequest.asBundle] /
 * [BeginGetCredentialRequest.fromBundle] — the same mechanism the framework
 * uses to hand the request to the service in the first place.
 */
data class PendingPasskeyRequest(
    val flow: PasskeyFlow,
    /** Origin for clientDataJSON: `android:apk-key-hash:…` or a web origin. */
    val origin: String,
    /** Relying-party id the request is scoped to (parsed from the options). */
    val rpId: String,
    /** The raw `PublicKeyCredential*Options` JSON from the system. */
    val requestJson: String,
    /** Package name of the app that initiated the request. */
    val callingPackage: String,
    /**
     * [BeginGetCredentialRequest.asBundle] of the original get request, kept so
     * the unlock relay can rebuild credential entries. `null` unless the flow
     * is [PasskeyFlow.GetUnlockRelay].
     */
    val beginGetRequestBundle: Bundle? = null,
    /**
     * Pre-computed SHA-256 hash of clientDataJSON provided by the browser or
     * framework (e.g. Chrome/Brave on Android Credential Manager).
     */
    val clientDataHash: ByteArray? = null,
) {
    /**
     * The option the framework supplied, reconstructed on demand. `null` when
     * this request did not carry one (every flow but the unlock relay) or when
     * the Bundle cannot be turned back into a request.
     */
    val beginGetOption: BeginGetPublicKeyCredentialOption?
        get() = beginGetRequestBundle?.let { bundle ->
            try {
                BeginGetCredentialRequest.fromBundle(bundle)
                    ?.beginGetCredentialOptions
                    ?.filterIsInstance<BeginGetPublicKeyCredentialOption>()
                    ?.firstOrNull()
            } catch (_: Exception) {
                null
            }
        }

    companion object {
        /** Rebuild a request from a PendingIntent-carried Intent, or null when
         *  the Intent is not a passkey request or is missing a required extra. */
        fun fromIntent(intent: Intent?): PendingPasskeyRequest? {
            if (intent == null) return null
            if (intent.action != PasskeyPendingIntentManager.ACTION_PASSKEY) return null
            val origin = intent.getStringExtra(PasskeyPendingIntentManager.EXTRA_ORIGIN) ?: return null
            val rpId = intent.getStringExtra(PasskeyPendingIntentManager.EXTRA_RP_ID) ?: return null
            val requestJson =
                intent.getStringExtra(PasskeyPendingIntentManager.EXTRA_REQUEST_JSON) ?: return null
            val callingPackage =
                intent.getStringExtra(PasskeyPendingIntentManager.EXTRA_CALLING_PACKAGE) ?: return null
            val flowKind =
                intent.getStringExtra(PasskeyPendingIntentManager.EXTRA_FLOW) ?: return null
            val flow: PasskeyFlow = when (flowKind) {
                PasskeyFlow.Create.kind -> PasskeyFlow.Create
                PasskeyFlow.GetUnlockRelay.kind -> PasskeyFlow.GetUnlockRelay
                PasskeyFlow.GetAssertion("").kind -> {
                    val credentialId =
                        intent.getStringExtra(PasskeyPendingIntentManager.EXTRA_CREDENTIAL_ID)
                            ?: return null
                    PasskeyFlow.GetAssertion(credentialId)
                }
                else -> return null
            }
            val requestBundle: Bundle? = if (flow is PasskeyFlow.GetUnlockRelay) {
                intent.getBundleExtra(PasskeyPendingIntentManager.EXTRA_BEGIN_GET_REQUEST)
            } else {
                null
            }
            val clientDataHash =
                intent.getByteArrayExtra(PasskeyPendingIntentManager.EXTRA_CLIENT_DATA_HASH)
            return PendingPasskeyRequest(
                flow = flow,
                origin = origin,
                rpId = rpId,
                requestJson = requestJson,
                callingPackage = callingPackage,
                beginGetRequestBundle = requestBundle,
                clientDataHash = clientDataHash,
            )
        }
    }
}

/**
 * Single-slot hand-off between the trampoline activity and [MainActivity].
 *
 * Uses an AtomicReference with getAndSet(null) so a request is processed
 * exactly once: a configuration change or a second `onNewIntent` cannot replay
 * a passkey ceremony. The slot is deliberately in-memory only — it must not
 * survive process death, because the system would then be waiting on a result
 * for a PendingIntent that was never re-sent. The durable copy of the request
 * lives in the PendingIntent extras themselves; this slot is only the
 * same-process relay.
 */
object PasskeyRequestStore {
    private val slot = AtomicReference<PendingPasskeyRequest?>(null)

    /** Stash a request for the next consumer. Replaces any unread request. */
    fun set(request: PendingPasskeyRequest) {
        slot.set(request)
    }

    /** Read-and-clear: returns the request exactly once, or null. */
    fun take(): PendingPasskeyRequest? = slot.getAndSet(null)

    /** Peek without consuming (used to decide whether to launch a flow). */
    fun peek(): PendingPasskeyRequest? = slot.get()

    /** Drop any unread request (called when a flow finishes or is cancelled). */
    fun clear() {
        slot.set(null)
    }
}
