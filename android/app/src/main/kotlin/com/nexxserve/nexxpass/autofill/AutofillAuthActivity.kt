package com.nexxserve.nexxpass.autofill

import android.app.Activity
import android.app.assist.AssistStructure
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.service.autofill.FillResponse
import android.util.Log
import android.view.WindowManager
import android.view.autofill.AutofillManager
import android.view.inputmethod.InlineSuggestionsRequest
import androidx.fragment.app.FragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors

/**
 * In-place unlock for Autofill, matching Bitwarden / KeePassDX:
 * biometric prompt or master-password dialog, then return to the login field.
 * Never opens the full vault UI.
 */
class AutofillAuthActivity : FragmentActivity() {

    companion object {
        private const val TAG = "AutofillAuthActivity"
        private const val KEY_VALIDATED = "com.nexxserve.nexxpass.KEY_VALIDATED"
    }

    private val executor = Executors.newSingleThreadExecutor()

    private val unlockCascade = VaultUnlockCascade(
        activity = this,
        executor = executor,
        engineProvider = { obtainEngine() },
        bridgeTimeoutMs = NexxPassAutofillService.UNLOCK_TIMEOUT_MS,
    )

    /**
     * The engine, waited for patiently.
     *
     * Unlike a fill request — which can answer "locked" immediately and be
     * right — this flow cannot do anything at all without the bridge, and the
     * user is already looking at a dialog while it comes up.
     */
    private fun obtainEngine(): FlutterEngine? = NexxPassAutofillService.obtainEngine(
        this,
        NexxPassAutofillService.UNLOCK_ENGINE_READY_TIMEOUT_MS
    )

    /**
     * Whether this launch exists to persist a captured login rather than to
     * deliver credentials back to the field.
     *
     * The two flows have different copy and, more importantly, different exit
     * points: a save finishes with RESULT_OK once the credential is written,
     * whereas a fill must return an unlocked FillResponse to the framework.
     */
    private val isSaveAction: Boolean
        get() = intent?.action == NexxPassAutofillService.ACTION_SAVE_AND_UNLOCK

    private var sessionAcquired = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        AutofillSession.acquire()
        sessionAcquired = true

        val launchToken = intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)
        val wasValidated = savedInstanceState?.getBoolean(KEY_VALIDATED, false) == true
        if (!wasValidated) {
            if (!AutofillLaunchGuard.consume(launchToken)) {
                Log.w(TAG, "Rejected launch: missing or invalid launch token")
                finishCanceled()
                return
            }
        }

        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        window.decorView.filterTouchesWhenObscured = true
        startUnlockFlow()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(KEY_VALIDATED, true)
    }

    override fun onDestroy() {
        unlockCascade.dismiss()
        if (sessionAcquired) {
            AutofillSession.release()
            sessionAcquired = false
        }
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun startUnlockFlow() {
        val defaultPasswordMessage =
            if (isSaveAction) {
                "Enter your master password to save this login. You will stay in the app you were using."
            } else {
                "Enter your master password, then you will return to the login field."
            }

        unlockCascade.start(
            subtitle = if (isSaveAction) "Unlock to save this login" else "Unlock to autofill",
            defaultPasswordMessage = defaultPasswordMessage,
            verifyOnly = false,
            callback = object : VaultUnlockCascade.Callback {
                override fun onUnlocked() = completeAfterUnlock()
                override fun onCanceled() = finishCanceled()
            },
        )
    }

    private data class DrainOutcome(
        val conflicts: List<JSONObject>,
        val folderPrompts: List<Pair<JSONArray, JSONObject>>
    )

    private fun completeAfterUnlock() {
        AutofillLaunchGuard.consume(intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN))
        if (isSaveAction) {
            val outcome = drainPendingSaves()
            runOnUiThread {
                if (outcome.conflicts.isNotEmpty()) {
                    // A capture collides with an already-saved login: show the
                    // confirmation dialog before handing control back, so
                    // nothing is written without the user's say-so.
                    try {
                        startActivity(
                            SaveConfirmActivity.newIntent(this, JSONArray(outcome.conflicts))
                        )
                    } catch (e: Exception) {
                        Log.e(TAG, "save confirm launch failed: ${e.javaClass.simpleName}")
                        outcome.conflicts.forEach {
                            EncryptedPrefsHelper.addPendingSave(this, it.toString())
                        }
                    }
                }
                for ((folders, capture) in outcome.folderPrompts) {
                    try {
                        startActivity(
                            SaveFolderActivity.newIntent(this, folders, capture)
                        )
                    } catch (e: Exception) {
                        Log.e(TAG, "save folder launch failed: ${e.javaClass.simpleName}")
                        EncryptedPrefsHelper.addPendingSave(this, capture.toString())
                    }
                }
                setResult(Activity.RESULT_OK)
                finish()
            }
            return
        }

        val engine = obtainEngine()
        val structure: AssistStructure? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(AutofillManager.EXTRA_ASSIST_STRUCTURE, AssistStructure::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(AutofillManager.EXTRA_ASSIST_STRUCTURE)
        }

        var unlockedResponse: FillResponse? = null
        if (structure != null && engine != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val inlineRequest: InlineSuggestionsRequest? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(
                            AutofillManager.EXTRA_INLINE_SUGGESTIONS_REQUEST,
                            InlineSuggestionsRequest::class.java
                        )
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(AutofillManager.EXTRA_INLINE_SUGGESTIONS_REQUEST)
                    }
                } catch (_: Exception) {
                    null
                }
            } else null
            unlockedResponse = NexxPassAutofillService.buildFillResponseForStructure(
                this, structure, inlineRequest, engine, AutofillSession.isCompatMode
            )
        }

        val replyIntent = Intent()
        if (unlockedResponse != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            replyIntent.putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, unlockedResponse)
        }
        runOnUiThread {
            setResult(Activity.RESULT_OK, replyIntent)
            finish()
        }
    }

    /**
     * Write every credential captured while the vault was locked, now that it is
     * unlocked — in place, without the user visiting the app.
     *
     * Captures that collide with an already-saved login are **not** written
     * here: they are returned so the caller can present
     * [SaveConfirmActivity] and let the user choose between updating the
     * record in place, keeping both, or discarding.
     *
     * The queue is only cleared by [EncryptedPrefsHelper.drainPendingSaves], so
     * anything that cannot be written yet is put straight back.  Without that a
     * bridge that is slow to come up, or a single failed write, would destroy a
     * login the user had just explicitly asked to save.
     */
    private fun drainPendingSaves(): DrainOutcome {
        val conflicts = mutableListOf<JSONObject>()
        val folderPrompts = mutableListOf<Pair<JSONArray, JSONObject>>()
        try {
            val pending = EncryptedPrefsHelper.drainPendingSaves(this)
            if (pending.isEmpty()) return DrainOutcome(conflicts, folderPrompts)

            val engine = obtainEngine()
            if (engine == null) {
                Log.w(TAG, "drainPendingSaves: no engine, re-queueing ${pending.size} save(s)")
                pending.forEach { EncryptedPrefsHelper.addPendingSave(this, it) }
                return DrainOutcome(conflicts, folderPrompts)
            }

            var written = 0
            for (raw in pending) {
                // Pass the capture through verbatim (card number, expiry,
                // identity fields, …): a queued card replayed through a
                // login-shaped subset would be written as a broken login.
                val args = try {
                    val json = JSONObject(raw)
                    val map = mutableMapOf<String, Any?>()
                    val keys = json.keys()
                    while (keys.hasNext()) {
                        val key = keys.next()
                        when (val value = json.get(key)) {
                            JSONObject.NULL -> continue
                            is String -> if (value.isNotEmpty()) map[key] = value
                            else -> map[key] = value
                        }
                    }
                    map as Map<String, Any?>
                } catch (_: Exception) {
                    null
                }
                if (args == null) continue // unparseable entry: nothing to recover

                val result = try {
                    NexxPassAutofillService.queryBridge(
                        engine, "saveCredential", args,
                        NexxPassAutofillService.PASSWORD_TIMEOUT_MS
                    )
                } catch (_: Exception) {
                    null
                }

                val map = result as? Map<*, *>
                when {
                    map?.get("success") == true -> {
                        written++
                        noteLoginRecency(args, map["uuid"] as? String)
                    }
                    map?.get("needsConfirmation") == true -> {
                        val existing = map["existing"] as? Map<*, *>
                        // The submitted username names the account in use on
                        // this site whatever the user picks next — update,
                        // keep both, discard — so the next fill ranks it first.
                        noteLoginRecency(args, existing?.get("uuid") as? String)
                        conflicts.add(
                            SaveConfirmActivity.confirmationFor(args, existing)
                        )
                    }
                    map?.get("needsFolder") == true -> {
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
                        folderPrompts.add(Pair(folders, capture))
                    }
                    else -> EncryptedPrefsHelper.addPendingSave(this, raw)
                }
            }
            Log.i(
                TAG,
                "drainPendingSaves: wrote $written of ${pending.size}, " +
                    "${conflicts.size} awaiting confirmation, ${folderPrompts.size} awaiting folder"
            )
        } catch (e: Exception) {
            Log.e(TAG, "drainPendingSaves failed: ${e.javaClass.simpleName}", e)
        }
        return DrainOutcome(conflicts, folderPrompts)
    }

    /**
     * Remember which record a drained save just named for its domain: the
     * login submitted here is the account in use, so the next fill ranks it
     * first — the same store the fill path writes on structure inference and
     * search picks ([AutofillRecencyStore]).
     *
     * Card and identity captures carry no login record, and a capture with no
     * domain (a native app) never touches the store. Only domain + uuid are
     * written; the captured values themselves never leave this call.
     */
    private fun noteLoginRecency(args: Map<String, Any?>, uuid: String?) {
        if (args["card"] == true || args["identity"] == true) return
        val domain = (args["domain"] as? String)?.takeIf { it.isNotEmpty() } ?: return
        val id = uuid?.takeIf { it.isNotEmpty() } ?: return
        AutofillRecencyStore.noteUsed(this, NexxPassAutofillService.cleanDomain(domain), id)
    }

    private fun finishCanceled() {
        intent.getStringExtra(AutofillLaunchGuard.EXTRA_TOKEN)?.let {
            AutofillLaunchGuard.consume(it)
        }
        setResult(Activity.RESULT_CANCELED)
        finish()
    }
}
