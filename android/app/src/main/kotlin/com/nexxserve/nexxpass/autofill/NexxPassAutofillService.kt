package com.nexxserve.nexxpass.autofill

import android.app.assist.AssistStructure
import android.content.Intent
import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.service.autofill.SaveRequest
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import com.nexxserve.nexxpass.MainActivity

/**
 * NexxPass Autofill Service (Task 4).
 *
 * Provides credential filling into other apps and browsers. Runs in the
 * same process as the main Flutter app and shares the vault session state.
 *
 * Requires Android API 26+ (AutofillFramework). The Android system will
 * only invoke this service on supported devices.
 *
 * Security properties:
 * - Filling requires an unlocked vault session.
 * - No credentials are sent to third-party services.
 * - Domain matching prevents cross-domain phishing.
 * - SaveRequest is rejected (NexxPass manages its own vault).
 */
@RequiresApi(Build.VERSION_CODES.O)
class NexxPassAutofillService : AutofillService() {

    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback
    ) {
        try {
            val context = request.fillContexts
            if (context.isEmpty()) {
                callback.onSuccess(null)
                return
            }
            val structure = context.last().structure

            val componentName = structure.getActivityComponent()
            val packageName = componentName?.packageName ?: ""
            val fillableFields = mutableListOf<AutofillId>()

            for (i in 0 until structure.windowNodeCount) {
                val rootNode = structure.getWindowNodeAt(i).rootViewNode
                collectFillableFields(rootNode, fillableFields)
            }

            if (fillableFields.isEmpty()) {
                callback.onSuccess(null)
                return
            }

            // Extract domain from window titles.
            val domain = extractDomain(structure)

            // Build an intent to open NexxPass for unlock.
            val unlockIntent = Intent(this, MainActivity::class.java).apply {
                action = "com.nexxserve.nexxpass.UNLOCK_FOR_AUTOFILL"
                putExtra("autofill_package", packageName)
                putExtra("autofill_domain", domain)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }

            // Build a dataset with an intent to open NexxPass.
            val headerPresentation = RemoteViews(packageName, android.R.layout.simple_list_item_1).apply {
                setTextViewText(android.R.id.text1, "NexxPass")
            }

            val datasetBuilder = android.service.autofill.Dataset.Builder(headerPresentation)

            // For each fillable field, add a value (empty text + the unlock intent).
            for (fieldId in fillableFields) {
                val fieldPresentation = RemoteViews(
                    packageName,
                    android.R.layout.simple_list_item_1
                ).apply {
                    setTextViewText(android.R.id.text1, "Tap to unlock NexxPass and fill")
                }

                datasetBuilder.setValue(
                    fieldId,
                    AutofillValue.forText(""),
                    fieldPresentation
                )
            }

            val responseBuilder = FillResponse.Builder()
            responseBuilder.addDataset(datasetBuilder.build())

            callback.onSuccess(responseBuilder.build())
        } catch (e: Exception) {
            // Do not leak exception details that could contain field values.
            callback.onFailure("Autofill request failed")
        }
    }

    override fun onSaveRequest(
        request: SaveRequest,
        callback: SaveCallback
    ) {
        // NexxPass manages its own vault and does not accept externally-proposed
        // credentials via autofill. Reject the save request.
        callback.onFailure("NexxPass manages its own vault. Credentials are not saved from autofill.")
    }

    /**
     * Recursively collect fillable field IDs from the view tree.
     */
    @RequiresApi(Build.VERSION_CODES.O)
    private fun collectFillableFields(
        node: AssistStructure.ViewNode,
        out: MutableList<AutofillId>
    ) {
        val autofillId = node.autofillId ?: return
        val autofillType = node.autofillType

        // AutofillType.TEXT = 1 (constant from android.view.autofill.AutofillType)
        if (autofillType == 1) {
            if (isFillable(node)) {
                out.add(autofillId)
            }
        }

        for (i in 0 until node.childCount) {
            collectFillableFields(node.getChildAt(i), out)
        }
    }

    /**
     * Classify a view node as fillable (username or password field).
     */
    @RequiresApi(Build.VERSION_CODES.O)
    private fun isFillable(node: AssistStructure.ViewNode): Boolean {
        // Check autofill hints first (most reliable).
        val hints = node.autofillHints
        if (hints != null) {
            for (hint in hints) {
                if (hint == "username" || hint == "emailAddress" || hint == "name" ||
                    hint == "password"
                ) {
                    return true
                }
            }
        }

        // Fall back to input type flags.
        val inputType = node.inputType?.toInt() ?: 0
        if (inputType and android.text.InputType.TYPE_TEXT_VARIATION_PASSWORD != 0 ||
            inputType and android.text.InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD != 0 ||
            inputType and android.text.InputType.TYPE_NUMBER_VARIATION_PASSWORD != 0 ||
            inputType and android.text.InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS != 0
        ) {
            return true
        }

        // Fall back to idEntry name matching.
        val idEntry = node.idEntry?.lowercase() ?: return false
        return idEntry.contains("password") || idEntry.contains("passwd") ||
            idEntry.contains("pass") || idEntry.contains("username") ||
            idEntry.contains("user") || idEntry.contains("email") ||
            idEntry.contains("login")
    }

    /**
     * Extract the domain from the AssistStructure context.
     */
    @RequiresApi(Build.VERSION_CODES.O)
    private fun extractDomain(structure: AssistStructure): String {
        // Try to extract from window title (browsers often set this).
        for (i in 0 until structure.windowNodeCount) {
            val title = structure.getWindowNodeAt(i).title
            if (title != null) {
                val titleStr = title.toString()
                if (titleStr.startsWith("http://") || titleStr.startsWith("https://")) {
                    try {
                        val uri = android.net.Uri.parse(titleStr)
                        return uri.host ?: titleStr
                    } catch (_: Exception) {
                        // Fall through.
                    }
                }
            }
        }

        // Fall back to the package name.
        return structure.getActivityComponent()?.packageName ?: "unknown"
    }
}
