package com.nexxserve.nexxpass.passkey

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import com.nexxserve.nexxpass.MainActivity

/**
 * Transparent trampoline between the credential framework and MainActivity.
 *
 * The framework fires the PendingIntents the provider service handed out (one
 * per credential entry, per unlock action, per create entry). Those PendingIntents
 * resolve here — this activity is `exported="false"`, so *only* intents created
 * by [PasskeyPendingIntentManager] can ever reach it: the framework fires a
 * PendingIntent under the creator's identity, and no other app can name this
 * component.
 *
 * The activity hosts no UI. It:
 *  1. Decodes the ceremony request from the Intent ([PendingPasskeyRequest.fromIntent]).
 *  2. Stashes it in [PasskeyRequestStore] (single-slot, process-local hand-off).
 *  3. Launches [MainActivity] for a result.
 *  4. Forwards that result — which MainActivity filled in via
 *     [PasskeyCompletionManager] — back to the framework.
 *
 * This preserves the single-Activity architecture: all passkey UI lives in the
 * Flutter layer hosted by MainActivity, while the framework still receives its
 * `GetCredentialResponse` / `CreateCredentialResponse` through the activity
 * result the PendingIntent promised.
 *
 * A plain [Activity] (not ComponentActivity): the only androidx.activity API
 * this class would use is `registerForActivityResult`, and the deprecated
 * `startActivityForResult` / `onActivityResult` pair is both sufficient and
 * avoids tying the trampoline to a lifecycle library version.
 */
class PasskeyTrampolineActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            handleLaunch(intent)
        }
        // On restoration after process death the framework re-delivers the
        // result through onActivityResult; nothing to re-launch.
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunch(intent)
    }

    private fun handleLaunch(intent: Intent?) {
        val request = PendingPasskeyRequest.fromIntent(intent)
        if (request == null) {
            // Not a request we understand (or a forged launch): refuse before
            // touching the vault or bringing up any UI.
            setResult(RESULT_CANCELED)
            finish()
            return
        }
        PasskeyRequestStore.set(request)
        launchMainActivityForResult()
    }

    private fun launchMainActivityForResult() {
        val mainIntent = Intent(this, MainActivity::class.java).apply {
            action = NexxPassCredentialProviderService.ACTION_PASSKEY_FLOW
            // Bring an existing MainActivity forward instead of stacking a
            // second one; it picks the stashed request up in onNewIntent.
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        @Suppress("DEPRECATION")
        startActivityForResult(mainIntent, REQUEST_MAIN)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_MAIN) {
            // Forward verbatim: MainActivity already stashed the response (or
            // a typed cancellation exception) on `data` via PendingIntentHandler.
            setResult(resultCode, data)
            finish()
        }
    }

    private companion object {
        const val REQUEST_MAIN = 0x9A55
    }
}
