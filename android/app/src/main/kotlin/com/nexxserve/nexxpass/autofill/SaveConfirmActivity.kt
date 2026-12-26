package com.nexxserve.nexxpass.autofill

import android.app.Activity
import androidx.appcompat.app.AlertDialog
import android.view.ContextThemeWrapper
import android.view.LayoutInflater
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.View
import android.view.WindowManager
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import com.nexxserve.nexxpass.R
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Capture-time confirmation for a login that already exists in the vault.
 *
 * When autofill captures a credential whose site + username is already saved,
 * the bridge (`saveCredential`) refuses to write and answers
 * `needsConfirmation` instead.  This activity is then launched **over the app
 * the user is currently in** — mirroring how [AutofillAuthActivity] is launched
 * for the locked-state save — and asks what to do:
 *
 *  - **Update**     — overwrite the existing record in place.
 *  - **Save as new** — keep both records.
 *  - **Discard**    — write nothing.
 *
 * Nothing touches the vault until one of those buttons is pressed.  Any
 * capture that leaves this activity undecided (or whose write fails, e.g.
 * because the vault locked again) is put back into the encrypted pending
 * queue so it can be confirmed later instead of being lost.
 *
 * The launch is guarded by a one-time [AutofillLaunchGuard] token because the
 * activity is exported: its intent carries a captured password, and a forged
 * launch must be rejected before the dialog is shown.
 */
class SaveConfirmActivity : Activity() {

    companion object {
        private const val TAG = "SaveConfirmActivity"

        const val ACTION_SAVE_CONFIRM = "com.nexxserve.nexxpass.SAVE_CONFIRM"

        /** Extra carrying a JSON array of confirmation payloads. */
        const val EXTRA_CONFIRMATIONS = "com.nexxserve.nexxpass.EXTRA_SAVE_CONFIRMATIONS"

        /**
         * Builds one confirmation payload from a `saveCredential` argument map
         * and the `existing` record the bridge reported as colliding.
         *
         * The capture's own keys are copied verbatim (card number, expiry,
         * identity fields, …) so an "update" decision replays the same shape
         * the user captured — not a login-shaped subset of it.
         *
         * Shared by [AutofillSaveCoordinator.handleSave] (direct capture)
         * and [AutofillAuthActivity.drainPendingSaves] (queued capture).
         */
        fun confirmationFor(args: Map<String, Any?>, existing: Map<*, *>?): JSONObject =
            JSONObject().apply {
                for ((key, value) in args) {
                    when (value) {
                        null -> continue
                        is String -> if (value.isNotEmpty()) put(key, value)
                        else -> put(key, value)
                    }
                }
                put("existingTitle", existing?.get("title") ?: "")
                put("existingUsername", existing?.get("username") ?: "")
                put("existingUuid", existing?.get("uuid") ?: "")
            }

        /**
         * Intent for [confirmations], guarded by a launch token.
         *
         * Deliberately carries no launch flags: an activity-to-activity start
         * joins the current task as-is, while a service-context start adds
         * `NEW_TASK` itself (see `AutofillSaveCoordinator.launchSaveConfirm`),
         * matching how the save-and-unlock prompt is launched.
         */
        private const val KEY_VALIDATED = "com.nexxserve.nexxpass.KEY_VALIDATED"
        private const val KEY_RESOLVED = "com.nexxserve.nexxpass.KEY_RESOLVED"

        fun newIntent(
            context: Context,
            confirmations: JSONArray,
            token: String = AutofillLaunchGuard.issue()
        ): Intent {
            SaveConfirmationStore.putConfirmations(token, confirmations)
            return Intent(context, SaveConfirmActivity::class.java).apply {
                action = ACTION_SAVE_CONFIRM
                putExtra(AutofillLaunchGuard.EXTRA_TOKEN, token)
            }
        }
    }

    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var dialog: AlertDialog? = null
    private var queue: List<JSONObject> = emptyList()

    /** Captures the user has already decided on (0-based count). */
    private var resolved = 0

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val token = intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)
        val wasValidated = savedInstanceState?.getBoolean(KEY_VALIDATED, false) == true
        if (!wasValidated) {
            if (!AutofillLaunchGuard.consume(token)) {
                Log.w(TAG, "Rejected launch: missing or invalid launch token")
                finish()
                return
            }
        }

        // Restore progress across activity recreation (e.g. device rotation).
        resolved = savedInstanceState?.getInt(KEY_RESOLVED, 0) ?: 0

        // The payload carries a captured password — never allow screenshots.
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE
        )
        window.decorView.filterTouchesWhenObscured = true

        val array = SaveConfirmationStore.getConfirmations(token)
            ?: try {
                val raw = intent.getStringExtra(EXTRA_CONFIRMATIONS) ?: "[]"
                JSONArray(raw)
            } catch (e: Exception) {
                Log.w(TAG, "Unreadable confirmations: ${e.javaClass.simpleName}")
                JSONArray()
            }
        queue = (0 until array.length()).map { array.getJSONObject(it) }
        if (queue.isEmpty() || resolved >= queue.size) {
            val t = intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)
            SaveConfirmationStore.removeConfirmations(t)
            finish()
            return
        }
        showNext()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(KEY_VALIDATED, true)
        outState.putInt(KEY_RESOLVED, resolved)
    }

    override fun onDestroy() {
        dialog?.dismiss()
        dialog = null
        if (isFinishing) {
            // Leaving before deciding must never drop a capture the user asked to
            // save: every undecided item goes back into the pending queue.
            for (i in resolved until queue.size) {
                requeue(queue[i])
            }
            val token = intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)
            SaveConfirmationStore.removeConfirmations(token)
        }
        // Graceful: an in-flight write finishes (and re-queues itself on
        // failure) instead of being interrupted mid-write.
        executor.shutdown()
        super.onDestroy()
    }

    private fun showNext() {
        if (isFinishing || isDestroyed) return
        val item = queue.getOrNull(resolved) ?: run {
            finish()
            return
        }

        val existingTitle = item.optString("existingTitle")
        val existingUsername = item.optString("existingUsername")
        val message =
            if (existingUsername.isNotEmpty()) {
                "\"$existingTitle\" ($existingUsername) is already saved."
            } else {
                "\"$existingTitle\" is already saved."
            }

        // The content leads with the app that captured the credential: a
        // conflict that names only the site cannot tell a browser apart from
        // the app it opened, and "which app is this about?" is the question
        // the user is actually answering before Update / Save as new.
        // Same Material 3 dialog as the unlock prompt, so every popup over
        // another app reads as one product.
        val dialogContext = ContextThemeWrapper(this, R.style.Theme_NexxPass_UnlockDialog)
        val content = LayoutInflater.from(dialogContext)
            .inflate(R.layout.autofill_save_confirm_content, null)
        content.findViewById<TextView>(R.id.autofill_confirm_message).text = message
        if (AutofillSitePolicy.isInsecureUrl(item.optString("url"))) {
            content.findViewById<View>(R.id.autofill_confirm_insecure).visibility = View.VISIBLE
        }
        content.findViewById<View>(R.id.autofill_app_identity).bindAppIdentity(
            AppIdentity.resolve(this, item.optString(AppIdentity.ARG_SOURCE_PACKAGE))
        )

        dialog = MaterialAlertDialogBuilder(dialogContext)
            .setTitle("Update password?")
            .setView(content)
            .setCancelable(false)
            .setNegativeButton("Discard") { _, _ -> decide(item, "discard") }
            .setNeutralButton("Save as new") { _, _ -> decide(item, "new") }
            .setPositiveButton("Update") { _, _ -> decide(item, "update") }
            .create()
        dialog?.show()
        dialog?.window?.decorView?.filterTouchesWhenObscured = true
    }

    private fun decide(item: JSONObject, action: String) {
        // Record the decision *before* the async write so a torn-down
        // activity never re-queues something the user already chose for.
        resolved++
        if (action == "discard") {
            // Post so the dismissed dialog finishes tearing down first.
            mainHandler.post { advance() }
            return
        }
        executor.execute {
            if (!writeDecision(item, action)) {
                // Locked again, bridge gone, … — keep the capture.
                requeue(item)
            }
            mainHandler.post { advance() }
        }
    }

    private fun writeDecision(item: JSONObject, action: String): Boolean = try {
        val engine = AutofillEngineManager.obtainEngine(
            this,
            AutofillEngineManager.UNLOCK_ENGINE_READY_TIMEOUT_MS
        ) ?: return false
        // Pass the echoed capture through verbatim (card number, expiry,
        // identity fields, …) so an "update" decision merges what the user
        // actually captured, not a login-shaped subset of it. The existing*
        // keys are display metadata for the dialog, never bridge arguments.
        val args = mutableMapOf<String, Any?>()
        val keys = item.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            if (key.startsWith("existing")) continue
            when (val value = item.get(key)) {
                JSONObject.NULL -> continue
                is String -> if (value.isNotEmpty()) args[key] = value
                else -> args[key] = value
            }
        }
        args["action"] = action
        val result = AutofillEngineManager.queryBridge(
            engine,
            "saveCredential",
            args,
            AutofillEngineManager.PASSWORD_TIMEOUT_MS
        )
        val map = result as? Map<*, *>
        if (map?.get("needsFolder") == true) {
            val folders = JSONArray()
            @Suppress("UNCHECKED_CAST")
            (map["folders"] as? List<Map<String, Any?>>)?.forEach { f ->
                folders.put(
                    JSONObject().apply {
                        put("uuid", f["uuid"] ?: "")
                        put("name", f["name"] ?: "")
                    }
                )
            }
            val capture = JSONObject().apply {
                for ((key, value) in args) {
                    if (value is String && value.isNotEmpty()) put(key, value)
                    else if (value is Boolean && value) put(key, value)
                    else if (value is Number) put(key, value)
                }
            }
            mainHandler.post {
                try {
                    startActivity(SaveFolderActivity.newIntent(this, folders, capture))
                } catch (_: Exception) {
                    requeue(item)
                }
            }
            return true
        }
        val ok = map?.get("success") == true
        Log.i(TAG, "writeDecision action=$action ok=$ok")
        ok
    } catch (e: Exception) {
        Log.e(TAG, "writeDecision failed: ${e.javaClass.simpleName}")
        false
    }

    private fun advance() {
        if (isFinishing || isDestroyed) return
        if (resolved >= queue.size) {
            val token = intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)
            SaveConfirmationStore.removeConfirmations(token)
            finish()
            return
        }
        showNext()
    }

    private fun requeue(item: JSONObject) {
        try {
            EncryptedPrefsHelper.addPendingSave(this, item.toString())
        } catch (e: Exception) {
            Log.e(TAG, "requeue failed: ${e.javaClass.simpleName}")
        }
    }
}
