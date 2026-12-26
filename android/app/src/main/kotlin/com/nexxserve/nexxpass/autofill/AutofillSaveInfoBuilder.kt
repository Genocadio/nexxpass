package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.os.Build
import android.service.autofill.CustomDescription
import android.service.autofill.FillResponse
import android.service.autofill.SaveInfo
import android.util.Log
import android.view.autofill.AutofillId
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import com.nexxserve.nexxpass.R
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.isCompatMode

/**
 * Attaches [SaveInfo] for each form kind, so the framework offers to save
 * what the user typed.
 */
@RequiresApi(Build.VERSION_CODES.O)
internal object AutofillSaveInfoBuilder {

    private const val TAG = "NexxPassAutofill"

    /**
     * Attach `SaveInfo` so submitted credentials can be captured.
     *
     * Deliberately a no-op when the screen has no password field: the
     * framework decides to show its save UI from the `SaveInfo` alone, so
     * attaching it for a username-only screen makes NexxPass ask to save on
     * ordinary text fields.  Returns whether anything was attached.
     */
    fun attachSaveInfo(
        responseBuilder: FillResponse.Builder,
        usernameIds: List<AutofillId>,
        passwordIds: List<AutofillId>,
        isCompatMode: Boolean = false,
        context: Context? = null,
        site: SaveSite? = null,
    ): Boolean {
        // Compatibility mode gets no SaveInfo, and the reason is
        // twofold.  Password values in a legacy/compat structure can arrive
        // obfuscated, so offering to save would persist a masked string as
        // the password — which is also why Bitwarden skips SaveInfo for
        // the login partition in compat mode.  (Modern Brave/Chrome/
        // Firefox are capped out of compat mode — see the version caps in
        // autofill_service_config.xml — so they take this native path.)
        //
        // Worse, attaching one arms the framework's save-on-invisible
        // tracking: it watches the SaveInfo's ids across sessions and, when
        // the tracked ids of an *earlier* response go invisible (the page
        // navigated away), the client finishes the session it is currently
        // starting — observed killing a fill 6ms into the request, before
        // the response could arrive, because the previous page's ids were
        // the stale ones still registered. Reaching for
        // FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE to dodge the separate
        // URL-bar session kill is what arms that tracking in the first
        // place, so neither direction is safe here.
        if (isCompatMode) {
            Log.i(TAG, "attachSaveInfo: skipped (compatibility mode)")
            return false
        }
        val plan = AutofillSavePlan.of(passwordIds, usernameIds) ?: return false
        val saveInfoBuilder = SaveInfo.Builder(
            SaveInfo.SAVE_DATA_TYPE_PASSWORD,
            plan.required.toTypedArray()
        )
        if (plan.optional.isNotEmpty()) {
            saveInfoBuilder.setOptionalIds(plan.optional.toTypedArray())
        }
        decorate(saveInfoBuilder, context, site)
        responseBuilder.setSaveInfo(saveInfoBuilder.build())
        return true
    }

    /**
     * Attach a credit-card `SaveInfo` so a submitted payment form can be
     * captured.
     *
     * Mirrors [attachSaveInfo] for logins, with the same two deliberate
     * rules: nothing is attached in compatibility mode, and only the card
     * *number* is required. Every other card field is optional, because a
     * checkout form that asks for nothing but a number is still worth
     * saving and a form that asks for all of it must not be blocked by the
     * one field the user skipped. This matches Bitwarden's
     * `AutofillPartition.Card`.
     */
    fun attachCardSaveInfo(
        responseBuilder: FillResponse.Builder,
        card: ParsedCard,
        isCompatMode: Boolean = false,
        context: Context? = null,
        site: SaveSite? = null,
    ): Boolean {
        if (isCompatMode) {
            Log.i(TAG, "attachCardSaveInfo: skipped (compatibility mode)")
            return false
        }
        val required = card.numberIds
        if (required.isEmpty()) return false
        val optional = card.optionalIds
        val saveInfoBuilder = SaveInfo.Builder(
            SaveInfo.SAVE_DATA_TYPE_CREDIT_CARD,
            required.toTypedArray()
        )
        if (optional.isNotEmpty()) {
            saveInfoBuilder.setOptionalIds(optional.toTypedArray())
        }
        decorate(saveInfoBuilder, context, site)
        responseBuilder.setSaveInfo(saveInfoBuilder.build())
        Log.i(
            TAG,
            "attachCardSaveInfo: required=${required.size}, optional=${optional.size}"
        )
        return true
    }

    /**
     * Attach a personal-details `SaveInfo` so a submitted address or
     * signup form can be captured.
     *
     * The third mirror of [attachSaveInfo], and the only one with **no
     * required fields**. An identity form's identity is spread across
     * several boxes, none of which is decisive: a form asking for a name
     * and a city is a perfectly good address form, and requiring either
     * would suppress the save prompt on a page that asked for exactly what
     * it asked for. Bitwarden's `AutofillPartition.Identity` requires no
     * field either, for the same reason.
     *
     * Compatibility mode is skipped for the same reason as the other two:
     * a browser that obfuscates structure values would otherwise persist
     * masked strings as an address.
     */
    fun attachIdentitySaveInfo(
        responseBuilder: FillResponse.Builder,
        identity: ParsedIdentity,
        isCompatMode: Boolean = false,
        context: Context? = null,
        site: SaveSite? = null,
    ): Boolean {
        if (isCompatMode) {
            Log.i(TAG, "attachIdentitySaveInfo: skipped (compatibility mode)")
            return false
        }
        val optional = identity.optionalIds
        if (optional.isEmpty()) return false
        // `SaveInfo.Builder` takes required ids first, and an identity
        // form has none — so one filler id is required, then the real
        // fields are all optional. The filler is an id that is already
        // inside the form, and `setOptionalIds` covers it, so it never
        // gates the save.
        val filler = optional.first()
        val rest = optional.drop(1)
        val saveInfoBuilder = SaveInfo.Builder(
            SaveInfo.SAVE_DATA_TYPE_EMAIL_ADDRESS,
            arrayOf(filler)
        )
        if (rest.isNotEmpty()) {
            saveInfoBuilder.setOptionalIds(rest.toTypedArray())
        }
        decorate(saveInfoBuilder, context, site)
        responseBuilder.setSaveInfo(saveInfoBuilder.build())
        Log.i(
            TAG,
            "attachIdentitySaveInfo: optional=${optional.size}"
        )
        return true
    }

    /**
     * What every save prompt from a known site carries: on a plain-http page
     * a warning line with an icon, and on Android 11+ a "Never" button that
     * puts the site (or app) on the blocklist ([SaveNeverReceiver]).
     */
    private fun decorate(builder: SaveInfo.Builder, context: Context?, site: SaveSite?) {
        if (context == null || site == null) return
        if (site.insecure) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                val note = RemoteViews(context.packageName, R.layout.autofill_save_insecure)
                builder.setCustomDescription(CustomDescription.Builder(note).build())
            } else {
                builder.setDescription(context.getString(R.string.autofill_save_insecure))
            }
        }
        if (site.site.isNotEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setNegativeAction(
                SaveInfo.NEGATIVE_BUTTON_STYLE_NEVER,
                SaveNeverReceiver.sender(context, site.site),
            )
        }
    }
}
