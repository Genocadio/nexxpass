package com.nexxserve.nexxpass.passkey

import android.app.Activity
import android.content.Intent
import android.graphics.drawable.Icon
import androidx.credentials.CreatePublicKeyCredentialResponse
import androidx.credentials.GetCredentialResponse
import androidx.credentials.PublicKeyCredential
import androidx.credentials.exceptions.CreateCredentialCancellationException
import androidx.credentials.exceptions.CreateCredentialUnknownException
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialUnknownException
import androidx.credentials.exceptions.NoCredentialException
import androidx.credentials.provider.BeginGetCredentialResponse
import androidx.credentials.provider.PendingIntentHandler
import androidx.credentials.provider.PublicKeyCredentialEntry
import com.nexxserve.nexxpass.R

/**
 * Turns a finished passkey ceremony into the activity result the credential
 * framework is waiting on, then finishes [activity].
 *
 * Mirrors Bitwarden's `CredentialProviderCompletionManagerImpl`: every path
 * ends in `setResult(RESULT_OK, intent)` + `finish()`, with the payload stashed
 * on the Intent via `PendingIntentHandler`. The trampoline activity forwards
 * that result verbatim to the system.
 *
 * A cancellation is reported as a typed exception, never as a bare
 * `RESULT_CANCELED`: the RP waiting on the PendingIntent should see
 * "user cancelled", not an opaque failure.
 */
object PasskeyCompletionManager {

    /**
     * When the browser supplied a `clientDataHash`, it owns clientDataJSON and
     * substitutes its own; the provider must not return a synthetic one (its
     * challenge/origin would not match what the RP expects). Per the Android
     * credential-provider docs, a placeholder is returned instead.
     */
    private fun withPlaceholderClientData(responseJson: String, clientDataHash: ByteArray?): String {
        if (clientDataHash == null) return responseJson
        return try {
            val root = org.json.JSONObject(responseJson)
            root.optJSONObject("response")?.put("clientDataJSON", "e30") // base64url("{}")
            root.toString()
        } catch (_: Exception) {
            responseJson
        }
    }

    /** Registration finished: hand the RP its `PublicKeyCredential` JSON. */
    fun completeCreate(activity: Activity, responseJson: String, clientDataHash: ByteArray? = null) {
        val intent = Intent()
        PendingIntentHandler.setCreateCredentialResponse(
            intent,
            CreatePublicKeyCredentialResponse(withPlaceholderClientData(responseJson, clientDataHash)),
        )
        activity.setResult(Activity.RESULT_OK, intent)
        activity.finish()
    }

    fun completeCreateCancelled(activity: Activity) {
        val intent = Intent()
        PendingIntentHandler.setCreateCredentialException(
            intent,
            CreateCredentialCancellationException(),
        )
        activity.setResult(Activity.RESULT_OK, intent)
        activity.finish()
    }

    fun completeCreateError(activity: Activity, message: String) {
        val intent = Intent()
        PendingIntentHandler.setCreateCredentialException(
            intent,
            CreateCredentialUnknownException(message),
        )
        activity.setResult(Activity.RESULT_OK, intent)
        activity.finish()
    }

    /** Assertion finished: hand the RP its signed `PublicKeyCredential` JSON. */
    fun completeAssertion(activity: Activity, responseJson: String, clientDataHash: ByteArray? = null) {
        val intent = Intent()
        PendingIntentHandler.setGetCredentialResponse(
            intent,
            GetCredentialResponse(PublicKeyCredential(withPlaceholderClientData(responseJson, clientDataHash))),
        )
        activity.setResult(Activity.RESULT_OK, intent)
        activity.finish()
    }

    fun completeAssertionCancelled(activity: Activity) {
        val intent = Intent()
        PendingIntentHandler.setGetCredentialException(
            intent,
            GetCredentialCancellationException(),
        )
        activity.setResult(Activity.RESULT_OK, intent)
        activity.finish()
    }

    fun completeAssertionError(activity: Activity, message: String) {
        val intent = Intent()
        PendingIntentHandler.setGetCredentialException(
            intent,
            GetCredentialUnknownException(message),
        )
        activity.setResult(Activity.RESULT_OK, intent)
        activity.finish()
    }

    /**
     * Unlock-relay finished: answer the original begin-get with the credential
     * entries discovered after unlock. The system then shows its own picker,
     * and the user's choice fires the per-entry assertion PendingIntent.
     */
    fun completeGetEntries(activity: Activity, entries: List<PublicKeyCredentialEntry>) {
        val intent = Intent()
        PendingIntentHandler.setBeginGetCredentialResponse(
            intent,
            BeginGetCredentialResponse.Builder()
                .setCredentialEntries(entries)
                // NexxPass has a single vault; there is never a second account
                // to authenticate, so no authentication actions are offered.
                .setAuthenticationActions(emptyList())
                .build(),
        )
        activity.setResult(Activity.RESULT_OK, intent)
        activity.finish()
    }

    /**
     * Unlock-relay finished: build the credential entries from the descriptors
     * Flutter discovered after unlock, then answer the original begin-get.
     *
     * Flutter owns discovery (it holds the vault session) but not entry
     * construction: each [PublicKeyCredentialEntry] needs the framework's
     * original option and a PendingIntent only Kotlin can mint.
     */
    fun completeGetEntriesFromDescriptors(
        activity: Activity,
        request: PendingPasskeyRequest,
        descriptors: List<Map<String, Any?>>,
    ) {
        val option = request.beginGetOption
        if (option == null) {
            completeGetError(activity, "Missing credential option")
            return
        }
        val entries = descriptors.mapNotNull { d ->
            val credentialId = d["credentialId"] as? String ?: return@mapNotNull null
            val title = d["title"] as? String ?: request.rpId
            val username = (d["username"] as? String)
                ?: (d["userName"] as? String)
                ?: title
            PublicKeyCredentialEntry
                .Builder(
                    /* context = */ activity,
                    /* username = */ username,
                    /* pendingIntent = */ PasskeyPendingIntentManager.forGetAssertion(
                        context = activity,
                        credentialId = credentialId,
                        requestJson = request.requestJson,
                        origin = request.origin,
                        rpId = request.rpId,
                        callingPackage = request.callingPackage,
                        clientDataHash = option.clientDataHash,
                    ),
                    /* beginGetPublicKeyCredentialOption = */ option,
                )
                .setDisplayName(title)
                .setIcon(Icon.createWithResource(activity, R.mipmap.ic_launcher))
                .setAutoSelectAllowed(descriptors.size == 1)
                .build()
        }
        if (entries.isEmpty()) {
            // The unlock action has completed. Return a typed no-credential
            // result so Credential Manager dismisses NexxPass and gives the
            // calling app control again instead of leaving the user in its UI.
            val intent = Intent()
            PendingIntentHandler.setGetCredentialException(
                intent,
                NoCredentialException("No matching passkey is available in NexxPass."),
            )
            activity.setResult(Activity.RESULT_OK, intent)
            activity.finish()
            return
        }
        completeGetEntries(activity, entries)
    }

    fun completeGetCancelled(activity: Activity) {
        val intent = Intent()
        PendingIntentHandler.setGetCredentialException(
            intent,
            GetCredentialCancellationException(),
        )
        activity.setResult(Activity.RESULT_OK, intent)
        activity.finish()
    }

    fun completeGetError(activity: Activity, message: String) {
        val intent = Intent()
        PendingIntentHandler.setGetCredentialException(
            intent,
            GetCredentialUnknownException(message),
        )
        activity.setResult(Activity.RESULT_OK, intent)
        activity.finish()
    }
}
