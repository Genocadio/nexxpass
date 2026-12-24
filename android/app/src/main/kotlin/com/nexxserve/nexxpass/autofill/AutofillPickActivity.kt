package com.nexxserve.nexxpass.autofill

import android.app.Activity
import android.app.assist.AssistStructure
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.app.PendingIntent
import android.os.Build
import android.os.Bundle
import android.service.autofill.Dataset
import android.util.Log
import android.view.WindowManager
import android.view.autofill.AutofillManager
import android.widget.Toast
import androidx.annotation.RequiresApi
import androidx.fragment.app.FragmentActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * The step between tapping a suggestion and the fields filling.
 *
 * Every record row in a fill response is an *authentication dataset* whose
 * intent lands here ([pickSender]). The row shows the record's name; its
 * values are placeholders. Only once the person picks it does this activity:
 *
 *  1. decrypt that one record, building its dataset from the form's
 *     structure (the framework hands it over in the intent),
 *  2. note the use (UsageService, on this device only) and the recency
 *     that ranks it first on this site next time,
 *  3. copy its 2FA code when it has one and the setting is on,
 *  4. return the dataset, which the framework fills at once.
 *
 * Nothing shows in the normal case: the theme is translucent and the work
 * takes a few milliseconds on a warm engine. If the vault locked while the
 * suggestions were up, it asks to unlock first, the same way the locked row
 * does.
 *
 * This is how Bitwarden (`AutofillCallbackActivity`) and Keyguard
 * (`AutofillFakeAuthActivity`) learn which suggestion was used; Android's
 * fill API reports nothing else.
 */
@RequiresApi(Build.VERSION_CODES.O)
class AutofillPickActivity : FragmentActivity() {

    companion object {
        private const val TAG = "AutofillPickActivity"
        const val ACTION_PICK = "com.nexxserve.nexxpass.AUTOFILL_PICK"

        /** The authentication intent for one row, bound to [pick]. */
        fun pickSender(context: Context, pick: AutofillPickGuard.Pick): IntentSender {
            val token = AutofillPickGuard.issue(pick)
            val intent = Intent(context, AutofillPickActivity::class.java).apply {
                action = ACTION_PICK
                putExtra(AutofillPickGuard.EXTRA_TOKEN, token)
            }
            return PendingIntent.getActivity(
                context,
                token.hashCode(),
                intent,
                NexxPassAutofillService.authenticatingPendingIntentFlags(),
            ).intentSender
        }
    }

    private val executor = AutofillWorker.newExecutor("nexxpass-autofill-pick")
    private var sessionAcquired = false
    private var finished = false

    private val unlockCascade = VaultUnlockCascade(
        activity = this,
        executor = executor,
        engineProvider = { engine() },
        bridgeTimeoutMs = NexxPassAutofillService.UNLOCK_TIMEOUT_MS,
    )

    private fun engine(): FlutterEngine? = NexxPassAutofillService.obtainEngine(
        this,
        NexxPassAutofillService.UNLOCK_ENGINE_READY_TIMEOUT_MS,
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AutofillSession.acquire()
        sessionAcquired = true

        val pick = AutofillPickGuard.lookup(intent.getStringExtra(AutofillPickGuard.EXTRA_TOKEN))
        if (pick == null) {
            Log.w(TAG, "Rejected launch: unknown or expired pick token")
            finishCanceled()
            return
        }
        val structure = assistStructure()
        if (structure == null) {
            finishCanceled()
            return
        }
        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        window.decorView.filterTouchesWhenObscured = true

        executor.execute {
            try {
                val engine = engine()
                if (engine == null) {
                    finishCanceled()
                    return@execute
                }
                val unlocked = NexxPassAutofillService.queryBridge(engine, "isUnlocked", null) as? Boolean
                    ?: false
                if (unlocked) {
                    complete(engine, pick, structure)
                } else {
                    runOnUiThread { askToUnlock(pick, structure) }
                }
            } catch (e: Exception) {
                Log.e(TAG, "pick failed: ${e.javaClass.simpleName}")
                finishCanceled()
            }
        }
    }

    private fun askToUnlock(pick: AutofillPickGuard.Pick, structure: AssistStructure) {
        unlockCascade.start(
            subtitle = "Unlock to autofill",
            defaultPasswordMessage = "Enter your master password, then you will return to the field.",
            verifyOnly = false,
            callback = object : VaultUnlockCascade.Callback {
                override fun onUnlocked() {
                    executor.execute {
                        val engine = engine()
                        if (engine == null) finishCanceled() else complete(engine, pick, structure)
                    }
                }

                override fun onCanceled() = finishCanceled()
            },
        )
    }

    /** Runs on [executor]: decrypt, note the use, reply. */
    private fun complete(engine: FlutterEngine, pick: AutofillPickGuard.Pick, structure: AssistStructure) {
        val dataset = try {
            buildDataset(engine, pick, structure)
        } catch (e: Exception) {
            Log.e(TAG, "dataset build failed: ${e.javaClass.simpleName}")
            null
        }
        if (dataset == null) {
            finishCanceled()
            return
        }

        var totp: String? = null
        var clearAfterMs = 0L
        try {
            val reply = NexxPassAutofillService.queryBridge(
                engine,
                "pickedRecord",
                mapOf(
                    "uuid" to pick.uuid,
                    "domain" to pick.domain,
                    "kind" to pick.kind,
                    // An app (not a site): the login is pinned to its
                    // certificate if it is not yet (see autofillPinAppUris).
                    "appPin" to appPinFor(pick),
                ),
            ) as? Map<*, *>
            totp = (reply?.get("totp") as? String)?.takeIf { it.isNotEmpty() }
            clearAfterMs = (reply?.get("clearAfterMs") as? Number)?.toLong() ?: 0L
        } catch (e: Exception) {
            // Usage and the code are extras: the fill goes ahead without them.
            Log.w(TAG, "pickedRecord failed: ${e.javaClass.simpleName}")
        }
        if (pick.kind == AutofillPickGuard.KIND_LOGIN) {
            AutofillRecencyStore.noteUsed(this, pick.domain, pick.uuid)
        }

        runOnUiThread {
            totp?.let { code ->
                AutofillClipboard.copySensitive(this, code, clearAfterMs)
                Toast.makeText(applicationContext, "2FA code copied", Toast.LENGTH_SHORT).show()
            }
            finished = true
            setResult(
                Activity.RESULT_OK,
                Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, dataset),
            )
            finish()
        }
    }

    /**
     * The real dataset for [pick], from the form on screen now. A form of a
     * different kind than the row was offered for (the page changed under
     * the dropdown) fills nothing.
     */
    private fun buildDataset(
        engine: FlutterEngine,
        pick: AutofillPickGuard.Pick,
        structure: AssistStructure,
    ): Dataset? {
        val form = NexxPassAutofillService.parseForm(structure) ?: return null
        val record = pick.record()
        return when {
            pick.kind == AutofillPickGuard.KIND_LOGIN && form is NexxPassAutofillService.Companion.ParsedForm.Login ->
                NexxPassAutofillService.buildDataset(
                    this, null, engine, record, form.parsed.usernameIds, form.parsed.passwordIds,
                )
            pick.kind == AutofillPickGuard.KIND_CARD && form is NexxPassAutofillService.Companion.ParsedForm.Card ->
                NexxPassAutofillService.buildCardDataset(this, null, engine, record, form.parsed)
            pick.kind == AutofillPickGuard.KIND_IDENTITY &&
                form is NexxPassAutofillService.Companion.ParsedForm.Identity ->
                NexxPassAutofillService.buildIdentityDataset(this, null, engine, record, form.parsed)
            else -> {
                Log.w(TAG, "form on screen is ${form.formKind}, row was ${pick.kind}: not filling")
                null
            }
        }
    }

    private fun assistStructure(): AssistStructure? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(AutofillManager.EXTRA_ASSIST_STRUCTURE, AssistStructure::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(AutofillManager.EXTRA_ASSIST_STRUCTURE)
        }

    private fun finishCanceled() {
        runOnUiThread {
            if (finished) return@runOnUiThread
            finished = true
            setResult(Activity.RESULT_CANCELED)
            finish()
        }
    }

    private fun appPinFor(pick: AutofillPickGuard.Pick): String {
        if (pick.kind != AutofillPickGuard.KIND_LOGIN || pick.domain.isNotEmpty()) return ""
        val app = AutofillMatchTarget.packageFor(
            "", pick.packageName, AutofillMatchTarget.isBrowserPackage(this, pick.packageName)
        )
        return AutofillMatchTarget.pinFacet(this, app)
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
}
