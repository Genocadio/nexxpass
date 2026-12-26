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
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.CARD_RECORD_TYPE
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.MATCH_ANY_TEXT
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.buildFillResponseForStructure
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
import com.nexxserve.nexxpass.autofill.AutofillSaveInfoBuilder.attachCardSaveInfo
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.extractDomain
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.isCompatMode
import io.flutter.embedding.engine.FlutterEngine

/**
 * Builds the unlocked response for a payment form and the card datasets.
 */
@RequiresApi(Build.VERSION_CODES.O)
internal object AutofillCardDatasetBuilder {

    private const val TAG = "NexxPassAutofill"

    /**
     * Build a FillResponse for a card form.
     *
     * The card mirror of [buildFillResponseForStructure], with two
     * differences that are not incidental:
     *
     *  - `formKind` is `"card"`, so the vault returns cards and only cards;
     *    a login record is never decrypted for a payment form.
     *  - no "Generate password" row: a generated string is not a card
     *    number, and offering it on a payment form invites a failed order.
     */
    internal fun buildCardFillResponseForStructure(
        context: Context,
        structure: AssistStructure,
        inlineRequest: InlineSuggestionsRequest?,
        engine: FlutterEngine,
        card: ParsedCard,
        isCompatMode: Boolean
    ): FillResponse? {
        val packageName = structure.activityComponent?.packageName ?: ""
        val fillableIds = card.fillableIds
        if (fillableIds.isEmpty()) return null

        val domain = OriginTrust.trustedDomain(
            context, packageName, card.domain.ifEmpty { extractDomain(structure) }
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
                "formKind" to "card",
                "scheme" to if (domain.isNotEmpty()) findWebScheme(structure) else "",
            )
        )
        // A blocked site or app gets nothing from NexxPass: no rows, no
        // save prompt.
        val policy = AutofillSitePolicy.from(raw)
        if (policy.blocked) return null

        // Belt and braces: the vault already filters by form kind, but a
        // login record must never reach a dataset builder here even if a
        // future bridge drops that argument.
        val records = decodeRecords(raw)
            .filter { it["recordType"] == CARD_RECORD_TYPE }
            .take(AutofillDatasetLimits.MAX_DROPDOWN_DATASETS)
        if (Log.isLoggable(TAG, Log.DEBUG)) {
            Log.d(
                TAG,
                "buildCardFillResponseForStructure: pkg=$packageName, domain=$domain, " +
                    "cards=${records.size}, compat=$isCompatMode"
            )
        }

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
            val spec = if (specIndex < recordSpecCount) specs!![specIndex++] else null
            val uuid = record["uuid"] as? String ?: continue
            val sender = AutofillPickActivity.pickSender(
                context,
                AutofillPickGuard.Pick(
                    kind = AutofillPickGuard.KIND_CARD,
                    uuid = uuid,
                    title = record["title"] as? String ?: "",
                    cardBrand = record["cardBrand"] as? String ?: "",
                    domain = domain,
                    packageName = packageName,
                ),
            )
            buildCardDataset(
                context,
                spec,
                engine,
                record,
                card,
                pickSender = sender,
            )?.let {
                responseBuilder.addDataset(it)
            }
        }

        buildSearchDataset(
            context, searchSpec, domain, fillableIds, "card", sourcePackage = packageName
        )?.let {
            responseBuilder.addDataset(it)
        }

        if (card.ignoredIds.isNotEmpty()) {
            responseBuilder.setIgnoredIds(*card.ignoredIds.toTypedArray())
        }

        if (policy.saveAllowed && saveOffersEnabled(context) && !AutofillSkipList.shouldSkipSave(
                packageName,
                structure.activityComponent?.className,
                CARD_RECORD_TYPE,
                excludedPackages(context)
            )
        ) {
            attachCardSaveInfo(
                responseBuilder,
                card,
                isCompatMode,
                context,
                SaveSite(domain.ifEmpty { packageName }, policy.insecure),
            )
        }

        return responseBuilder.build()
    }

    /**
     * Build one dataset holding a card's fields, or `null` when the record
     * has no number to offer.
     *
     * Nothing is fetched until here: the vault returns display fields with
     * the match list, and the number, code and expiry arrive only for the
     * record the user is about to fill.
     */
    fun buildCardDataset(
        context: Context,
        inlineSpec: InlinePresentationSpec?,
        engine: FlutterEngine,
        record: Map<String, Any?>,
        card: ParsedCard,
        prefetchedSecrets: Map<String, Any?>? = null,
        pickSender: IntentSender? = null,
    ): Dataset? {
        val uuid = record["uuid"] as? String ?: return null
        val title = record["title"] as? String ?: ""
        val brand = record["cardBrand"] as? String ?: ""
        val displayTitle = title.ifEmpty { brand.ifEmpty { "NexxPass" } }
        val displaySubtitle = if (brand.isNotEmpty()) brand else "Saved card"

        val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
            setTextViewText(R.id.autofill_title, displayTitle)
            setTextViewText(R.id.autofill_subtitle, displaySubtitle)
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
                    context, inlineSpec, displayTitle, brand, attributionPendingIntent
                )
            } else null

        val builder = Dataset.Builder(presentation)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlinePresentation != null) {
            builder.setInlinePresentation(inlinePresentation)
        }

        if (pickSender != null) {
            setPickPlaceholders(builder, card.targets.keys.toList(), pickSender)
            return builder.build()
        }

        val secrets = prefetchedSecrets ?: fetchCard(engine, uuid) ?: return null
        val number = secrets.digits("number")
        if (number.isEmpty()) {
            Log.w(TAG, "buildCardDataset: no card number, dropping dataset")
            return null
        }

        var filled = 0
        for ((id, target) in card.targets) {
            val value = cardValueFor(target, secrets, number) ?: continue
            builder.setValue(id, value, MATCH_ANY_TEXT)
            filled++
        }
        // Field *counts* only. A card's title, number, code and holder name
        // are all vault content, so none of them reach the log.
        Log.i(
            TAG,
            "buildCardDataset: fields=$filled/${card.targets.size}, " +
                "inline=${inlinePresentation != null}"
        )
        return builder.build()
    }

    /**
     * The `AutofillValue` for one card field, or `null` when the record has
     * nothing for it — an empty card field is left for the user rather than
     * blanked.
     */
    private fun cardValueFor(
        target: CardTarget,
        secrets: Map<String, Any?>,
        number: String
    ): AutofillValue? {
        val text = when (target.role) {
            CardFieldClassifier.CardRole.NUMBER -> number
            // Spacing is how humans write a card number and a CVV; the
            // field is numeric and many apps reject anything else.
            CardFieldClassifier.CardRole.CODE -> secrets.digits("code")
            CardFieldClassifier.CardRole.CARDHOLDER -> secrets.text("cardholderName")
            CardFieldClassifier.CardRole.BRAND -> secrets.text("cardBrand")
            // One field, two values: MM + YY, the shape a single expiry
            // input wants.
            CardFieldClassifier.CardRole.EXPIRY_DATE -> {
                val month = secrets.expiryMonth()
                val year = secrets.expiryYear()
                if (month == null || year == null) "" else
                    month.toString().padStart(2, '0') + year.toString().takeLast(2)
            }
            CardFieldClassifier.CardRole.EXPIRY_MONTH -> secrets.expiryMonth()?.toString().orEmpty()
            CardFieldClassifier.CardRole.EXPIRY_YEAR -> secrets.expiryYear()?.toString().orEmpty()
            CardFieldClassifier.CardRole.IGNORE -> ""
        }
        if (text.isEmpty()) return null

        // A dropdown has to be filled by adapter index: the framework drops
        // a value the list does not contain.
        if (target.autofillType == android.view.View.AUTOFILL_TYPE_LIST) {
            return listValueFor(target, text)
        }
        return AutofillValue.forText(text)
    }

    private fun listValueFor(target: CardTarget, text: String): AutofillValue? {
        val options = target.options
        if (options.isEmpty()) return null
        val index = when (target.role) {
            CardFieldClassifier.CardRole.EXPIRY_MONTH ->
                CardFieldClassifier.monthListIndex(
                    text.toIntOrNull() ?: return null, options.size
                )
            CardFieldClassifier.CardRole.EXPIRY_YEAR ->
                CardFieldClassifier.yearListIndex(
                    text.toIntOrNull() ?: return null, options
                )
            else -> options.indexOfFirst { it == text }.takeIf { it >= 0 }
        } ?: return null
        return AutofillValue.forList(index)
    }

    /** Decrypts one card record through the bridge. */
    @Suppress("UNCHECKED_CAST")
    fun fetchCard(engine: FlutterEngine, uuid: String): Map<String, Any?>? {
        val raw = queryBridge(
            engine, "fillCard", mapOf<String, Any?>("uuid" to uuid), PASSWORD_TIMEOUT_MS
        )
        val map = raw as? Map<*, *> ?: return null
        return map as Map<String, Any?>
    }

    private fun Map<String, Any?>.text(key: String): String = (this[key] as? String).orEmpty()

    /** Reads a secret, keeping only digits. */
    private fun Map<String, Any?>.digits(key: String): String =
        text(key).filter { it.isDigit() }

    private fun Map<String, Any?>.expiryMonth(): Int? = when (val raw = this["expiryMonth"]) {
        is Number -> raw.toInt()
        is String -> raw.trim().toIntOrNull()
        else -> null
    }

    private fun Map<String, Any?>.expiryYear(): Int? = when (val raw = this["expiryYear"]) {
        is Number -> raw.toInt()
        is String -> raw.trim().toIntOrNull()
        else -> null
    }
}
