package com.nexxserve.nexxpass.passkey

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.credentials.provider.BeginGetCredentialRequest
import kotlin.random.Random

/**
 * Builds the [PendingIntent]s the credential-provider framework launches when
 * the user picks a NexxPass entry (or the unlock action).
 *
 * Every PendingIntent targets [PasskeyTrampolineActivity], which is
 * `exported="false"` — only intents created here can reach it, because the
 * framework fires a PendingIntent *as its creator* (us). The full ceremony
 * context rides in the Intent extras (see [PendingPasskeyRequest.fromIntent])
 * so the request survives the framework re-delivering the PendingIntent across
 * process and configuration boundaries.
 *
 * The PendingIntents are **mutable** (FLAG_MUTABLE): the framework needs to
 * attach its own caller/origin data to the launch, and to read the result we
 * stash via `PendingIntentHandler`. An immutable PendingIntent would strip
 * that data and the RP would receive a result with no caller binding.
 */
object PasskeyPendingIntentManager {

    private const val TAG = "PasskeyPendingIntentManager"

    const val ACTION_PASSKEY = "com.nexxserve.nexxpass.passkey.ACTION_PASSKEY"
    const val EXTRA_FLOW = "com.nexxserve.nexxpass.passkey.EXTRA_FLOW"
    const val EXTRA_CREDENTIAL_ID = "com.nexxserve.nexxpass.passkey.EXTRA_CREDENTIAL_ID"
    const val EXTRA_REQUEST_JSON = "com.nexxserve.nexxpass.passkey.EXTRA_REQUEST_JSON"
    const val EXTRA_ORIGIN = "com.nexxserve.nexxpass.passkey.EXTRA_ORIGIN"
    const val EXTRA_RP_ID = "com.nexxserve.nexxpass.passkey.EXTRA_RP_ID"
    const val EXTRA_CALLING_PACKAGE = "com.nexxserve.nexxpass.passkey.EXTRA_CALLING_PACKAGE"
    const val EXTRA_BEGIN_GET_REQUEST = "com.nexxserve.nexxpass.passkey.EXTRA_BEGIN_GET_REQUEST"
    const val EXTRA_CLIENT_DATA_HASH = "com.nexxserve.nexxpass.passkey.EXTRA_CLIENT_DATA_HASH"

    /** Assertion for one specific credential (system picked an entry). */
    fun forGetAssertion(
        context: Context,
        credentialId: String,
        requestJson: String,
        origin: String,
        rpId: String,
        callingPackage: String,
        clientDataHash: ByteArray? = null,
    ): PendingIntent =
        pendingIntent(
            context,
            baseIntent(context).apply {
                putExtra(EXTRA_FLOW, PasskeyFlow.GetAssertion("").kind)
                putExtra(EXTRA_CREDENTIAL_ID, credentialId)
                putExtra(EXTRA_REQUEST_JSON, requestJson)
                putExtra(EXTRA_ORIGIN, origin)
                putExtra(EXTRA_RP_ID, rpId)
                putExtra(EXTRA_CALLING_PACKAGE, callingPackage)
                if (clientDataHash != null) {
                    putExtra(EXTRA_CLIENT_DATA_HASH, clientDataHash)
                    if (Log.isLoggable(TAG, Log.DEBUG)) {
                        Log.d(TAG, "get_assertion PendingIntent: clientDataHash=${clientDataHash.joinToString("") { "%02x".format(it) }}")
                    }
                }
            },
        )

    /**
     * The "unlock first" row. After the vault is unlocked, MainActivity
     * re-enters the begin-get flow and answers with credential entries, so this
     * Intent also carries the original request (as a Bundle — the option type
     * itself is not Parcelable) for entry reconstruction.
     */
    fun forUnlockRelay(
        context: Context,
        requestJson: String,
        origin: String,
        rpId: String,
        callingPackage: String,
        beginGetRequest: BeginGetCredentialRequest,
        clientDataHash: ByteArray? = null,
    ): PendingIntent =
        pendingIntent(
            context,
            baseIntent(context).apply {
                putExtra(EXTRA_FLOW, PasskeyFlow.GetUnlockRelay.kind)
                putExtra(EXTRA_REQUEST_JSON, requestJson)
                putExtra(EXTRA_ORIGIN, origin)
                putExtra(EXTRA_RP_ID, rpId)
                putExtra(EXTRA_CALLING_PACKAGE, callingPackage)
                putExtra(EXTRA_BEGIN_GET_REQUEST, BeginGetCredentialRequest.asBundle(beginGetRequest))
                if (clientDataHash != null) {
                    putExtra(EXTRA_CLIENT_DATA_HASH, clientDataHash)
                }
            },
        )

    /** Registration: the system picked NexxPass to create a passkey. */
    fun forCreate(
        context: Context,
        requestJson: String,
        origin: String,
        rpId: String,
        callingPackage: String,
        clientDataHash: ByteArray? = null,
    ): PendingIntent =
        pendingIntent(
            context,
            baseIntent(context).apply {
                putExtra(EXTRA_FLOW, PasskeyFlow.Create.kind)
                putExtra(EXTRA_REQUEST_JSON, requestJson)
                putExtra(EXTRA_ORIGIN, origin)
                putExtra(EXTRA_RP_ID, rpId)
                putExtra(EXTRA_CALLING_PACKAGE, callingPackage)
                if (clientDataHash != null) {
                    putExtra(EXTRA_CLIENT_DATA_HASH, clientDataHash)
                }
            },
        )

    /** Explicit, package-scoped Intent at the non-exported trampoline. */
    private fun baseIntent(context: Context): Intent =
        Intent(context, PasskeyTrampolineActivity::class.java).apply {
            action = ACTION_PASSKEY
            setPackage(context.packageName)
        }

    private fun pendingIntent(context: Context, intent: Intent): PendingIntent =
        PendingIntent.getActivity(
            context,
            // Unique request code per PendingIntent: equal codes with unequal
            // Intents would be conflated by the framework into one.
            Random.nextInt(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
        )
}
