package com.nexxserve.nexxpass.transfer

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.util.Log
import android.view.ContextThemeWrapper
import android.view.WindowManager
import androidx.appcompat.app.AlertDialog
import androidx.credentials.providerevents.IntentHandler
import androidx.credentials.providerevents.exception.ImportCredentialsNoExportOptionException
import androidx.credentials.providerevents.transfer.ImportCredentialsResponse
import androidx.credentials.providerevents.transfer.ProviderImportCredentialsRequest
import androidx.fragment.app.FragmentActivity
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.nexxserve.nexxpass.R
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService
import com.nexxserve.nexxpass.autofill.VaultUnlockCascade
import io.flutter.embedding.engine.FlutterEngine
import java.util.concurrent.Executors

/**
 * Exporter side of the Credentials Transfer API (CXP): launched by the
 * system selector when the user picks NexxPass as the *source* of a
 * same-device transfer into another credential provider.
 *
 * Defense in depth, in the order the request passes through it:
 *
 *  1. The incoming `credId` must equal the nonce [ExportRegistry] handed the
 *     system at registration. Third-party apps cannot guess it, so a match
 *     proves the launch came from a real selector round-trip rather than a
 *     spoofed intent.
 *  2. A confirmation dialog names the destination package
 *     (`callingAppInfo`); anything but an explicit confirm cancels the
 *     transfer, and the importer sees a plain cancellation.
 *  3. The vault is unlocked in place via [VaultUnlockCascade] — the same
 *     biometric → device-credential → master-password cascade the passkey
 *     ceremonies use — so no credentials can leave a locked vault.
 *
 * The CXF document itself is produced by the Rust core through the shared
 * bridge isolate (`buildCxfExport`), and the framework moves it through its
 * own FileProvider cache URI — vaults can exceed the 1 MB binder limit, so
 * bytes never travel in the intent.
 */
class CredentialExportActivity : FragmentActivity() {

    companion object {
        private const val TAG = "NexxPassCxpExport"
    }

    private val executor = Executors.newSingleThreadExecutor()
    private var activeDialog: AlertDialog? = null

    private val unlockCascade = VaultUnlockCascade(
        activity = this,
        executor = executor,
        engineProvider = { obtainEngine() },
        bridgeTimeoutMs = NexxPassAutofillService.UNLOCK_TIMEOUT_MS,
    )

    private fun obtainEngine(): FlutterEngine? = NexxPassAutofillService.obtainEngine(
        this,
        NexxPassAutofillService.UNLOCK_ENGINE_READY_TIMEOUT_MS,
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The screens this activity draws sit above another app; keep them
        // out of screenshots and recents like the passkey trampoline does.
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
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun handleLaunch(intent: Intent?) {
        val request = intent?.let { IntentHandler.retrieveProviderImportCredentialsRequest(it) }
        if (request == null) {
            // Not a framework transfer request at all — nothing to answer.
            setResult(RESULT_CANCELED)
            finish()
            return
        }
        if (!ExportRegistry.matches(this, request.credId)) {
            Log.w(TAG, "rejecting export request: credId is not our registered nonce")
            reject("Unauthorized request")
            return
        }
        confirmDestination(request)
    }

    /** Names the destination app and waits for an explicit confirmation. */
    private fun confirmDestination(request: ProviderImportCredentialsRequest) {
        val destination = request.callingAppInfo.packageName
        if (destination.isNullOrEmpty()) {
            Log.w(TAG, "rejecting export request: no destination package")
            reject("Unknown destination")
            return
        }
        val dialogContext = ContextThemeWrapper(this, R.style.Theme_NexxPass_UnlockDialog)
        activeDialog = MaterialAlertDialogBuilder(dialogContext)
            .setTitle(R.string.cxp_export_dialog_title)
            .setMessage(getString(R.string.cxp_export_dialog_message, destination))
            .setPositiveButton(R.string.cxp_export_confirm) { _, _ ->
                activeDialog = null
                unlockThenExport(request)
            }
            .setNegativeButton(android.R.string.cancel) { _, _ ->
                activeDialog = null
                cancelTransfer()
            }
            .setOnCancelListener {
                activeDialog = null
                cancelTransfer()
            }
            .show()
        activeDialog?.window?.decorView?.filterTouchesWhenObscured = true
    }

    /**
     * Verifies the user, then builds and returns the CXF export payload.
     *
     * When the vault is locked the full unlock cascade runs (verifyOnly =
     * false). When it is already unlocked the user still has to prove they
     * are the device/biometric owner (verifyOnly = true — the same
     * confirmation the file-export path applies): a backgrounded, unlocked
     * vault must never hand its contents to a peer provider on a bare tap.
     */
    private fun unlockThenExport(request: ProviderImportCredentialsRequest) {
        executor.execute {
            try {
                val engine = obtainEngine()
                val alreadyUnlocked = if (engine == null) {
                    false
                } else {
                    NexxPassAutofillService.queryBridge(engine, "isUnlocked", null)
                        as? Boolean ?: false
                }
                runOnUiThread {
                    unlockCascade.start(
                        subtitle = getString(R.string.cxp_unlock_subtitle),
                        defaultPasswordMessage = getString(R.string.cxp_unlock_message),
                        verifyOnly = alreadyUnlocked,
                        callback = object : VaultUnlockCascade.Callback {
                            override fun onUnlocked() {
                                executor.execute { buildAndRespond(request) }
                            }

                            override fun onCanceled() = cancelTransfer()
                        },
                    )
                }
            } catch (e: Exception) {
                Log.e(TAG, "export unlock failed: ${e.javaClass.simpleName}", e)
                runOnUiThread { cancelTransfer() }
            }
        }
    }

    /**
     * Builds the CXF document from the unlocked vault (Rust core, via the
     * shared bridge isolate) and hands it back through the URI the system
     * granted the importing provider.
     */
    private fun buildAndRespond(request: ProviderImportCredentialsRequest) {
        try {
            val engine = obtainEngine()
            val cxf = engine?.let {
                NexxPassAutofillService.queryBridge(it, "buildCxfExport", null) as? String
            }
            if (cxf.isNullOrEmpty()) {
                Log.w(TAG, "export produced no CXF payload")
                reject("Export unavailable")
                return
            }
            runOnUiThread {
                try {
                    IntentHandler.setImportCredentialsResponse(
                        this,
                        request.uri,
                        intent,
                        ImportCredentialsResponse(cxf),
                    )
                    // RESULT_OK carries the payload the system just wrote to
                    // the granted URI; CANCELED would abort the whole flow.
                    setResult(Activity.RESULT_OK, intent)
                } catch (e: Exception) {
                    Log.e(TAG, "response write failed: ${e.javaClass.simpleName}", e)
                    reject("Export failed")
                    return@runOnUiThread
                }
                finish()
            }
        } catch (e: Exception) {
            Log.e(TAG, "export build failed: ${e.javaClass.simpleName}", e)
            runOnUiThread { reject("Export failed") }
        }
    }

    /** Refuses the transfer with a typed reason the importer can show. */
    private fun reject(reason: String) {
        try {
            IntentHandler.setImportCredentialsException(
                intent,
                ImportCredentialsNoExportOptionException(reason),
            )
            // RESULT_OK is required here: the system inspects the intent
            // extras on RESULT_OK for the serialized exception, and a plain
            // RESULT_CANCELED would degrade it into a generic cancellation.
            setResult(Activity.RESULT_OK, intent)
        } catch (e: Exception) {
            Log.w(TAG, "typed rejection failed: ${e.javaClass.simpleName}")
            setResult(RESULT_CANCELED)
        }
        finish()
    }

    /** User declined (or the unlock cascade was dismissed). */
    private fun cancelTransfer() {
        setResult(RESULT_CANCELED)
        finish()
    }
}
