package com.nexxserve.nexxpass.autofill

import android.app.Activity
import androidx.appcompat.app.AlertDialog
import android.view.ContextThemeWrapper
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.WindowManager
import org.json.JSONArray
import org.json.JSONObject
import com.nexxserve.nexxpass.R
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Capture-time folder picker for a vault with no default folder.
 *
 * When autofill captures a credential and the bridge cannot decide where to
 * file it — the vault holds several folders and none is starred — it answers
 * `needsFolder` with the folder list and an echo of the capture. This activity
 * is launched **over the app the user is currently in**, mirroring
 * [SaveConfirmActivity], and asks which folder the new record belongs in.
 *
 * Nothing touches the vault until a folder is chosen. Cancelling — or leaving
 * the dialog undecided — puts the capture back into the encrypted pending
 * queue, so the next vault visit can ask again instead of losing it.
 *
 * The launch is guarded by a one-time [AutofillLaunchGuard] token because the
 * activity is exported: its intent carries a captured password, and a forged
 * launch must be rejected before the dialog is shown.
 */
class SaveFolderActivity : Activity() {

    companion object {
        private const val TAG = "SaveFolderActivity"

        const val ACTION_SAVE_FOLDER = "com.nexxserve.nexxpass.SAVE_FOLDER"

        /** Extra carrying the JSON array of `{uuid, name}` folders. */
        const val EXTRA_FOLDERS = "com.nexxserve.nexxpass.EXTRA_SAVE_FOLDERS"

        /** Extra carrying the JSON echo of the capture (`title`, …). */
        const val EXTRA_CAPTURE = "com.nexxserve.nexxpass.EXTRA_SAVE_CAPTURE"

        /**
         * Intent for [capture], guarded by a launch token.
         *
         * Deliberately carries no launch flags: an activity-to-activity start
         * joins the current task as-is, while a service-context start adds
         * `NEW_TASK` itself (see `NexxPassAutofillService.launchSaveFolder`),
         * matching how the save-and-unlock prompt is launched.
         */
        private const val KEY_VALIDATED = "com.nexxserve.nexxpass.KEY_VALIDATED"
        private const val KEY_DECIDED = "com.nexxserve.nexxpass.KEY_DECIDED"

        /**
         * Intent to start [SaveFolderActivity].
         *
         * Deliberately carries no launch flags: an activity-to-activity start
         * joins the current task as-is, while a service-context start adds
         * `NEW_TASK` itself (see `NexxPassAutofillService.launchSaveFolder`),
         * matching how the save-and-unlock prompt is launched.
         */
        fun newIntent(
            context: Context,
            folders: JSONArray,
            capture: JSONObject,
            token: String = AutofillLaunchGuard.issue()
        ): Intent {
            SaveConfirmationStore.putFolderPayload(token, folders, capture)
            return Intent(context, SaveFolderActivity::class.java).apply {
                action = ACTION_SAVE_FOLDER
                putExtra(AutofillLaunchGuard.EXTRA_TOKEN, token)
            }
        }
    }

    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var dialog: AlertDialog? = null

    /** The capture echoed by the bridge; null when the launch was unreadable. */
    private var capture: JSONObject? = null

    /** True once a folder was chosen, so onDestroy does not requeue it. */
    private var decided = false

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

        // The payload carries a captured password — never allow screenshots.
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE
        )
        window.decorView.filterTouchesWhenObscured = true

        val payload = SaveConfirmationStore.getFolderPayload(token)
        val folders = payload?.first ?: try {
            JSONArray(intent.getStringExtra(EXTRA_FOLDERS) ?: "[]")
        } catch (e: Exception) {
            Log.w(TAG, "Unreadable folders: ${e.javaClass.simpleName}")
            JSONArray()
        }
        capture = payload?.second ?: try {
            JSONObject(intent.getStringExtra(EXTRA_CAPTURE) ?: "{}")
        } catch (e: Exception) {
            Log.w(TAG, "Unreadable capture: ${e.javaClass.simpleName}")
            null
        }

        decided = savedInstanceState?.getBoolean(KEY_DECIDED, false) ?: false

        if (capture == null || folders.length() == 0) {
            // Nothing to pick (or nothing to save): keep the capture for the
            // in-app drain, which can create a folder first.
            capture?.let { requeue(it) }
            val t = intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)
            SaveConfirmationStore.removeFolderPayload(t)
            finish()
            return
        }

        // optJSONObject (not getJSONObject): a non-object element in a
        // tampered payload must not throw on the main thread and kill the
        // process — it just reads as a blank row.
        val names = (0 until folders.length()).map {
            folders.optJSONObject(it)?.optString("name").orEmpty()
        }
        var pickedIndex = -1
        // Same Material 3 dialog as the unlock prompt.
        val dialogContext = ContextThemeWrapper(this, R.style.Theme_NexxPass_UnlockDialog)
        dialog = MaterialAlertDialogBuilder(dialogContext)
            .setTitle("Save to folder")
            .setCancelable(false)
            .setSingleChoiceItems(names.toTypedArray(), -1) { _, which ->
                pickedIndex = which
                dialog?.getButton(AlertDialog.BUTTON_POSITIVE)?.isEnabled = true
            }
            .setPositiveButton("Save") { _, _ ->
                val uuid = folders.optJSONObject(pickedIndex)?.optString("uuid")
                if (!uuid.isNullOrEmpty()) decide(uuid)
            }
            .setNegativeButton("Later") { _, _ ->
                // Undecided on purpose: finish so onDestroy requeues the
                // capture. A button tap dismisses the dialog but does not
                // end the activity, and a dismissed dialog with a live
                // activity is a blank screen the user cannot escape except
                // with Back.
                finish()
            }
            .create()
        // A tap outside must not dismiss a dialog the user has not decided on.
        dialog?.setCanceledOnTouchOutside(false)
        dialog?.show()
        dialog?.window?.decorView?.filterTouchesWhenObscured = true
        // Nothing picked yet: holding Save keeps "Save" from dismissing the
        // dialog into the same blank-screen state.
        dialog?.getButton(AlertDialog.BUTTON_POSITIVE)?.isEnabled = false
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(KEY_VALIDATED, true)
        outState.putBoolean(KEY_DECIDED, decided)
    }

    override fun onDestroy() {
        dialog?.dismiss()
        dialog = null
        if (isFinishing) {
            // Leaving before choosing must never drop a capture the user asked to
            // save: it goes back into the pending queue.
            if (!decided) capture?.let { requeue(it) }
            val token = intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)
            SaveConfirmationStore.removeFolderPayload(token)
        }
        // Graceful: an in-flight write finishes (and re-queues itself on
        // failure) instead of being interrupted mid-write.
        executor.shutdown()
        super.onDestroy()
    }

    private fun decide(folderUuid: String) {
        val item = capture ?: return
        // Record the decision *before* the async write so a torn-down
        // activity never re-queues something the user already chose for.
        decided = true
        val token = intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)
        SaveConfirmationStore.removeFolderPayload(token)
        executor.execute {
            if (!writeDecision(item, folderUuid)) {
                // Locked again, bridge gone, … — keep the capture.
                requeue(item)
            }
            mainHandler.post { if (!isFinishing && !isDestroyed) finish() }
        }
    }

    private fun writeDecision(item: JSONObject, folderUuid: String): Boolean = try {
        val engine = NexxPassAutofillService.obtainEngine(
            this,
            NexxPassAutofillService.UNLOCK_ENGINE_READY_TIMEOUT_MS
        ) ?: return false
        // Pass the echoed capture through verbatim (card number, expiry,
        // identity fields, …) so a queued card replays as the same card.
        val args = mutableMapOf<String, Any?>()
        val keys = item.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            when (val value = item.get(key)) {
                JSONObject.NULL -> continue
                is String -> if (value.isNotEmpty()) args[key] = value
                else -> args[key] = value
            }
        }
        args["folderUuid"] = folderUuid
        // No `action`: the bridge re-detects collisions on this retry. If a
        // record for the same site appeared while the picker was open, the
        // user gets the update/new choice instead of a silent duplicate.
        val result = NexxPassAutofillService.queryBridge(
            engine,
            "saveCredential",
            args,
            NexxPassAutofillService.PASSWORD_TIMEOUT_MS
        )
        val map = result as? Map<*, *>
        if (map?.get("needsConfirmation") == true) {
            val confirmation = SaveConfirmActivity.confirmationFor(
                args,
                map["existing"] as? Map<*, *>
            )
            mainHandler.post {
                try {
                    startActivity(
                        SaveConfirmActivity.newIntent(this, JSONArray().put(confirmation))
                    )
                } catch (_: Exception) {
                    requeue(item)
                }
            }
            return true
        }
        val ok = map?.get("success") == true
        Log.i(TAG, "writeDecision folder=$folderUuid ok=$ok")
        ok
    } catch (e: Exception) {
        Log.e(TAG, "writeDecision failed: ${e.javaClass.simpleName}")
        false
    }

    private fun requeue(item: JSONObject) {
        try {
            EncryptedPrefsHelper.addPendingSave(this, item.toString())
        } catch (e: Exception) {
            Log.e(TAG, "requeue failed: ${e.javaClass.simpleName}")
        }
    }
}
