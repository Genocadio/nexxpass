package com.nexxserve.nexxpass.autofill

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.os.Build
import android.service.autofill.Dataset
import android.service.autofill.FillResponse
import android.util.Log
import android.view.autofill.AutofillValue
import android.view.inputmethod.InlineSuggestionsRequest
import android.widget.RemoteViews
import android.widget.inline.InlinePresentationSpec
import androidx.annotation.RequiresApi
import com.nexxserve.nexxpass.MainActivity
import com.nexxserve.nexxpass.R
import com.nexxserve.nexxpass.autofill.AutofillCardDatasetBuilder.buildCardFillResponseForStructure
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.IDENTITY_RECORD_TYPE
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.MATCH_ANY_TEXT
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.buildInlinePresentation
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.buildSearchDataset
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.decodeRecords
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.findWebScheme
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.setPickPlaceholders
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.PASSWORD_TIMEOUT_MS
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.queryBridge
import com.nexxserve.nexxpass.autofill.AutofillPrefs.excludedPackages
import com.nexxserve.nexxpass.autofill.AutofillPrefs.saveOffersEnabled
import com.nexxserve.nexxpass.autofill.AutofillPrefs.useInlineSuggestions
import com.nexxserve.nexxpass.autofill.AutofillSaveInfoBuilder.attachIdentitySaveInfo
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.extractDomain
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.isCompatMode
import io.flutter.embedding.engine.FlutterEngine

/**
 * Builds the unlocked response for an address/contact form and the
 * identity datasets.
 */
@RequiresApi(Build.VERSION_CODES.O)
internal object AutofillIdentityDatasetBuilder {

    private const val TAG = "NexxPassAutofill"

    /**
     * Build a FillResponse for an identity form.
     *
     * The identity mirror of [buildCardFillResponseForStructure], with one
     * deliberate difference: **no "Generate password" row**, and no card
     * row. A generated string is not a postal code, and offering a saved
     * card's number on a shipping form invites a failed order.
     */
    internal fun buildIdentityFillResponseForStructure(
        context: Context,
        structure: AssistStructure,
        inlineRequest: InlineSuggestionsRequest?,
        engine: FlutterEngine,
        identity: ParsedIdentity,
        isCompatMode: Boolean
    ): FillResponse? {
        val packageName = structure.activityComponent?.packageName ?: ""
        val fillableIds = identity.fillableIds
        if (fillableIds.isEmpty()) return null

        val domain = OriginTrust.trustedDomain(
            context, packageName, identity.domain.ifEmpty { extractDomain(structure) }
        )
        // An app goes to the matcher with its certificates, so a login
        // pinned to the real app is never offered to a look-alike.
        val matchTarget = AutofillMatchTarget.appFacet(
            context,
            AutofillMatchTarget.packageFor(
                domain,
                packageName,
                AutofillMatchTarget.isBrowserPackage(context, packageName)
            ),
        )
        val raw = queryBridge(
            engine,
            "fillForPackage",
            mapOf<String, Any?>(
                "domain" to domain,
                "package" to matchTarget,
                "formKind" to IDENTITY_RECORD_TYPE,
                "scheme" to if (domain.isNotEmpty()) findWebScheme(structure) else "",
            )
        )
        // A blocked site or app gets nothing from NexxPass: no rows, no
        // save prompt.
        val policy = AutofillSitePolicy.from(raw)
        if (policy.blocked) return null

        // Belt and braces, as for cards: the vault already filters by form
        // kind, but a login or card record must never reach a dataset
        // builder here even if a future bridge drops that argument.
        val records = decodeRecords(raw)
            .filter { it["recordType"] == IDENTITY_RECORD_TYPE }
            .take(AutofillDatasetLimits.MAX_DROPDOWN_DATASETS)
        Log.i(
            TAG,
            "buildIdentityFillResponseForStructure: pkg=$packageName, domain=$domain, " +
                "identities=${records.size}, compat=$isCompatMode"
        )

        val responseBuilder = FillResponse.Builder()
        // Inline (keyboard) suggestions are a user preference: with the
        // dropdown-only style this is null, so every dataset below keeps
        // its plain dropdown presentation.
        val specs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            useInlineSuggestions(context, isCompatMode)
        ) {
            inlineRequest?.inlinePresentationSpecs
        } else null
        val searchSpec = if (!specs.isNullOrEmpty()) specs.last() else null
        val recordSpecCount = AutofillDatasetLimits.inlineSpecCount(specs?.size ?: 0)

        var specIndex = 0
        for (record in records) {
            val spec = if (specIndex < recordSpecCount) {
                specs!![specIndex++]
            } else {
                null
            }
            val uuid = record["uuid"] as? String ?: continue
            val sender = AutofillPickActivity.pickSender(
                context,
                AutofillPickGuard.Pick(
                    kind = AutofillPickGuard.KIND_IDENTITY,
                    uuid = uuid,
                    title = record["title"] as? String ?: "",
                    domain = domain,
                    packageName = packageName,
                ),
            )
            buildIdentityDataset(
                context,
                spec,
                engine,
                record,
                identity,
                pickSender = sender,
            )?.let {
                responseBuilder.addDataset(it)
            }
        }

        buildSearchDataset(
            context, searchSpec, domain, fillableIds,
            IDENTITY_RECORD_TYPE, sourcePackage = packageName
        )
            ?.let { responseBuilder.addDataset(it) }

        if (identity.ignoredIds.isNotEmpty()) {
            responseBuilder.setIgnoredIds(*identity.ignoredIds.toTypedArray())
        }

        if (policy.saveAllowed && saveOffersEnabled(context) && !AutofillSkipList.shouldSkipSave(
                packageName,
                structure.activityComponent?.className,
                IDENTITY_RECORD_TYPE,
                excludedPackages(context)
            )
        ) {
            attachIdentitySaveInfo(
                responseBuilder,
                identity,
                isCompatMode,
                context,
                SaveSite(domain.ifEmpty { packageName }, policy.insecure),
            )
        }

        return responseBuilder.build()
    }

    /**
     * Build one dataset holding a record's personal details, or `null`
     * when the record has nothing this form can use.
     *
     * Nothing is fetched until here: the vault returns display fields with
     * the match list, and the name, address and identifiers arrive only for
     * the record the user is about to fill.
     */
    fun buildIdentityDataset(
        context: Context,
        inlineSpec: InlinePresentationSpec?,
        engine: FlutterEngine,
        record: Map<String, Any?>,
        identity: ParsedIdentity,
        prefetchedSecrets: Map<String, String>? = null,
        pickSender: IntentSender? = null,
    ): Dataset? {
        val uuid = record["uuid"] as? String ?: return null
        val title = record["title"] as? String ?: ""

        val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
            setTextViewText(R.id.autofill_title, title.ifEmpty { "NexxPass" })
            setTextViewText(R.id.autofill_subtitle, "Personal details")
        }

        val inlinePresentation =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
                val attributionPendingIntent = PendingIntent.getActivity(
                    context,
                    uuid.hashCode(),
                    Intent(context, MainActivity::class.java),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
                buildInlinePresentation(
                    context, inlineSpec, title.ifEmpty { "NexxPass" }, "Personal details",
                    attributionPendingIntent
                )
            } else null

        val builder = Dataset.Builder(presentation)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlinePresentation != null) {
            builder.setInlinePresentation(inlinePresentation)
        }

        if (pickSender != null) {
            setPickPlaceholders(builder, identity.targets.keys.toList(), pickSender)
            return builder.build()
        }

        val secrets = prefetchedSecrets ?: fetchIdentity(engine, uuid) ?: return null
        if (secrets.isEmpty()) {
            Log.w(TAG, "buildIdentityDataset: no identity values, dropping dataset")
            return null
        }

        var filled = 0
        for ((id, target) in identity.targets) {
            val value = identityValueFor(target, secrets) ?: continue
            builder.setValue(id, value, MATCH_ANY_TEXT)
            filled++
        }
        // Field *counts* only. A record's title, name, address and
        // identifiers are all vault content, so none of them reach the log.
        Log.i(
            TAG,
            "buildIdentityDataset: fields=$filled/${identity.targets.size}, " +
                "inline=${inlinePresentation != null}"
        )
        return builder.build()
    }

    /**
     * The `AutofillValue` for one identity field, or `null` when the record
     * has nothing for it — an empty field is left for the user rather than
     * blanked, which is the difference between "I have no phone number
     * saved" and "I just erased the one you typed".
     */
    private fun identityValueFor(
        target: IdentityTarget,
        secrets: Map<String, String>
    ): AutofillValue? {
        val text = secrets[target.role.secretKey]?.takeIf { it.isNotBlank() } ?: return null
        // A country or state dropdown has to be filled by adapter index:
        // the framework drops a value the list does not contain.
        if (target.autofillType == android.view.View.AUTOFILL_TYPE_LIST) {
            val index = target.options.indexOfFirst { it.trim() == text }
                .takeIf { it >= 0 }
                ?: return null
            return AutofillValue.forList(index)
        }
        return AutofillValue.forText(text)
    }

    /** Decrypts one identity record through the bridge. */
    fun fetchIdentity(engine: FlutterEngine, uuid: String): Map<String, String>? {
        val raw = queryBridge(
            engine, "fillIdentity", mapOf<String, Any?>("uuid" to uuid), PASSWORD_TIMEOUT_MS
        )
        return decodeIdentityMap(raw)
    }

    private fun decodeIdentityMap(raw: Any?): Map<String, String>? {
        val map = raw as? Map<*, *> ?: return null
        return map.entries
            .mapNotNull { (key, value) ->
                val text = value as? String ?: return@mapNotNull null
                (key as? String)?.let { it to text }
            }
            .toMap()
    }
}
