package com.nexxserve.nexxpass.autofill

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.graphics.drawable.Icon
import android.os.Build
import android.service.autofill.Dataset
import android.service.autofill.FillResponse
import android.service.autofill.InlinePresentation
import android.util.Log
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.view.inputmethod.InlineSuggestionsRequest
import android.widget.RemoteViews
import android.widget.inline.InlinePresentationSpec
import androidx.annotation.RequiresApi
import androidx.autofill.inline.v1.InlineSuggestionUi
import com.nexxserve.nexxpass.MainActivity
import com.nexxserve.nexxpass.R
import com.nexxserve.nexxpass.autofill.AutofillCardDatasetBuilder.buildCardFillResponseForStructure
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.PASSWORD_TIMEOUT_MS
import com.nexxserve.nexxpass.autofill.AutofillEngineManager.queryBridge
import com.nexxserve.nexxpass.autofill.AutofillIdentityDatasetBuilder.buildIdentityFillResponseForStructure
import com.nexxserve.nexxpass.autofill.AutofillPrefs.excludedPackages
import com.nexxserve.nexxpass.autofill.AutofillPrefs.saveOffersEnabled
import com.nexxserve.nexxpass.autofill.AutofillPrefs.useInlineSuggestions
import com.nexxserve.nexxpass.autofill.AutofillSaveInfoBuilder.attachSaveInfo
import com.nexxserve.nexxpass.autofill.AutofillStructureParser.parseForm
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.extractDomain
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.identifierValuesIn
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.staticAccountTexts
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.ACTION_SEARCH_AND_FILL
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.EXTRA_SEARCH_DOMAIN
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.EXTRA_SEARCH_FORM_KIND
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.EXTRA_SEARCH_PACKAGE
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.authenticatingPendingIntentFlags
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.isCompatMode
import io.flutter.embedding.engine.FlutterEngine
import java.util.regex.Pattern

/**
 * Builds the unlocked login [FillResponse]: record rows, the search and
 * generate rows, and the inline (keyboard) presentations shared by every kind.
 */
@RequiresApi(Build.VERSION_CODES.O)
internal object AutofillDatasetBuilder {

    private const val TAG = "NexxPassAutofill"

    /** `recordType` value the bridge reports for a card record. */
    internal const val CARD_RECORD_TYPE = "card"

    /** `recordType` value the bridge reports for a login record. */
    internal const val LOGIN_RECORD_TYPE = "login"

    /** `recordType` / `formKind` value for a personal-details record. */
    internal const val IDENTITY_RECORD_TYPE = "identity"

    /**
     * Length of passwords offered by the "Generate password" row.
     *
     * A single shared value for both the bridge (Rust generator) and the
     * in-process fallback, so a suggested password looks the same however
     * it was produced.
     */
    private const val GENERATED_PASSWORD_LENGTH = 20

    /**
     * Regex attached to every dataset field so the framework's text filter
     * can never empty the list.
     *
     * `FillUi` re-filters the dropdown whenever *any* tracked view's text
     * changes and hides it once no dataset matches ("No dataset matches
     * filter..."). A browser's omnibox is such a view, and its URL is
     * rewritten mid-session by redirects — text like "github.com/login"
     * that no credential value is a prefix of. A service-set regex is the
     * only lever the framework offers against that branch (Bitwarden
     * leaves its rows unfiltered for the same reason); the *other* branch,
     * the framework's three-character input cap, has no service-side
     * escape at all — it is why a browser's underfield dropdown can still
     * be hidden by a late omnibox rewrite, and why the keyboard's inline
     * chips (re-filtered only on the focused field) are the stable
     * surface in browsers.
     */
    internal val MATCH_ANY_TEXT: Pattern = Pattern.compile(".*")

    /**
     * Build an unlocked FillResponse given an AssistStructure and unlocked FlutterEngine.
     * Used by both standard fill and post-biometric unlock in AutofillAuthActivity.
     *
     * The response always contains a "Search NexxPass" dataset: when no
     * record matches, when the match list was capped, or when the user
     * simply wants a different login, the popup must still offer a way into
     * the vault. Bitwarden ("My vault") and 1Password ("Open 1Password")
     * behave the same way.
     */
    fun buildFillResponseForStructure(
        context: Context,
        structure: AssistStructure,
        inlineRequest: InlineSuggestionsRequest?,
        engine: FlutterEngine,
        isCompatMode: Boolean = false
    ): FillResponse? {
        val packageName = structure.activityComponent?.packageName ?: ""
        if (packageName.isEmpty() || packageName == context.applicationContext.packageName) {
            return null
        }

        // A payment form, a sign-in form and an address form are never
        // offered each other's records: one screen yields one kind of
        // suggestion. The card number anchors the payment form and the
        // password anchors the sign-in form, so a screen holding an account
        // form, an address form and a payment form resolves to the payment
        // form and the rest of the page is declared unfillable.
        val form = parseForm(structure) ?: return null
        when (form) {
            is ParsedForm.Card -> return buildCardFillResponseForStructure(
                context, structure, inlineRequest, engine, form.parsed, isCompatMode
            )
            is ParsedForm.Identity -> return buildIdentityFillResponseForStructure(
                context, structure, inlineRequest, engine, form.parsed, isCompatMode
            )
            is ParsedForm.Login -> Unit
        }
        val login = (form as ParsedForm.Login).parsed
        val distinctUsernames = login.usernameIds
        val distinctPasswords = login.passwordIds
        val fillableIds = (distinctUsernames + distinctPasswords).distinct()
        if (fillableIds.isEmpty()) return null

        // Only a verified browser, or an app the site itself names, may say
        // which site this is (see [OriginTrust]); anyone else is matched by
        // package alone.
        val domain = OriginTrust.trustedDomain(
            context, packageName, login.domain.ifEmpty { extractDomain(structure) }
        )
        // An https login is never offered on the plain-http version of
        // its site (API 28+ reports the scheme; older devices say "").
        val scheme = if (domain.isNotEmpty()) findWebScheme(structure) else ""
        // Web identity is the domain alone: a credential captured through
        // any app (browsers change) must still fill here, and an app's own
        // credential must only ever be offered when the request has no
        // domain. See [AutofillMatchTarget].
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
            mapOf<String, Any?>("domain" to domain, "package" to matchTarget, "scheme" to scheme)
        )
        // A blocked site or app gets nothing from NexxPass: no rows, no
        // save prompt.
        val policy = AutofillSitePolicy.from(raw)
        if (policy.blocked) return null

        // Rust returns best-match-first: exact host, then subdomain, then
        // registrable domain, then title/notes heuristics. Before the cap
        // runs, the screen itself gets a vote: a record the structure
        // already names — a prefilled identifier, or the email a first
        // step displayed as text above this form — is the credential in
        // use and goes first, then the record last used on this domain.
        // See [AutofillRanking]; the cap stays at three rows either way.
        val siteEvidence = identifierValuesIn(structure, login.usernameIds) +
            staticAccountTexts(structure)
        val ranked = AutofillRanking.rank(
            records = decodeRecords(raw),
            siteEvidence = siteEvidence,
            recentUuid = AutofillRecencyStore.lastUsedUuid(context, domain),
        )
        ranked.matchedUuid?.let { AutofillRecencyStore.noteUsed(context, domain, it) }
        val records = ranked.records.take(AutofillDatasetLimits.MAX_DROPDOWN_DATASETS)
        if (Log.isLoggable(TAG, Log.DEBUG)) {
            Log.d(
                TAG,
                "buildFillResponseForStructure: pkg=$packageName, domain=$domain, " +
                    "records=${records.size}, evidence=${siteEvidence.size}, " +
                    "matched=${ranked.matchedUuid != null}, compat=$isCompatMode"
            )
        }

        val responseBuilder = FillResponse.Builder()

        // One inline suggestion spec per record, with the *last* spec
        // reserved for the vault-search row. When the IME offers fewer
        // specs than there are records, the surplus records still appear
        // in the dropdown — they just do not get a keyboard chip.
        // Inline (keyboard) suggestions are a user preference: with the
        // dropdown-only style this is null, so every dataset below keeps
        // its plain dropdown presentation.
        val specs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            useInlineSuggestions(context, isCompatMode)
        ) {
            inlineRequest?.inlinePresentationSpecs
        } else null
        // Reserve the last spec for the search row, and the one before it
        // for the generate row when it is present; records take the rest,
        // up to the inline cap.
        val reservedSpecs = 1 + if (records.isEmpty() && distinctPasswords.isNotEmpty()) 1 else 0
        val recordSpecCount = AutofillDatasetLimits.inlineSpecCount(
            specs?.size ?: 0,
            hasReservedExtra = reservedSpecs == 2
        )

        // Nothing is decrypted here: each row is bound to its record and
        // decrypted only when picked (see [AutofillPickActivity]).
        var specIndex = 0
        for (record in records) {
            val spec = if (specIndex < recordSpecCount) specs!![specIndex++] else null
            val uuid = record["uuid"] as? String ?: continue
            val sender = AutofillPickActivity.pickSender(
                context,
                AutofillPickGuard.Pick(
                    kind = AutofillPickGuard.KIND_LOGIN,
                    uuid = uuid,
                    title = record["title"] as? String ?: "",
                    username = record["username"] as? String ?: "",
                    domain = domain,
                    packageName = packageName,
                ),
            )
            buildDataset(
                context,
                spec,
                engine,
                record,
                distinctUsernames,
                distinctPasswords,
                pickSender = sender,
            )?.let { responseBuilder.addDataset(it) }
        }

        val searchSpec = if (!specs.isNullOrEmpty()) specs.last() else null
        buildSearchDataset(
            context, searchSpec, domain, fillableIds, sourcePackage = packageName
        )?.let {
            responseBuilder.addDataset(it)
        }
        Log.i(TAG, "buildFillResponseForStructure: inlineSpecs=${specs?.size ?: 0}, searchInline=${searchSpec != null}")

        // Nothing in the vault matched this form: the screen is most
        // likely a signup or a change-password page, so besides the
        // search row above offer a freshly generated strong password.
        // Never shown alongside matches — on a plain login form the
        // saved credentials are the right answer.
        val offerGenerate = records.isEmpty() && distinctPasswords.isNotEmpty()
        if (offerGenerate) {
            val generateSpec = specs?.getOrNull(specs.size - 2)
            buildGenerateDataset(context, generateSpec, engine, distinctPasswords)?.let {
                responseBuilder.addDataset(it)
            }
        }

        // Fields outside the selected form (a second login form, a signup
        // form, an OTP box) are declared unfillable for this request so no
        // dataset can ever target them.
        if (login.ignoredIds.isNotEmpty()) {
            responseBuilder.setIgnoredIds(*login.ignoredIds.toTypedArray())
        }

        if (policy.saveAllowed && saveOffersEnabled(context) && !AutofillSkipList.shouldSkipSave(
                packageName,
                structure.activityComponent?.className,
                LOGIN_RECORD_TYPE,
                excludedPackages(context)
            )
        ) {
            attachSaveInfo(
                responseBuilder,
                distinctUsernames,
                distinctPasswords,
                isCompatMode,
                context,
                SaveSite(domain.ifEmpty { packageName }, policy.insecure),
            )
        }

        return responseBuilder.build()
    }

    /**
     * Build a single dataset (username + password values) for a record.
     *
     * [inlineSpec] is the one keyboard suggestion slot this dataset may
     * use, or `null` to make it a dropdown-only entry.
     */
    fun buildDataset(
        context: Context,
        inlineSpec: InlinePresentationSpec?,
        engine: FlutterEngine,
        record: Map<String, Any?>,
        usernameIds: List<AutofillId>,
        passwordIds: List<AutofillId>,
        prefetchedPassword: String? = null,
        pickSender: IntentSender? = null,
    ): Dataset? {
        val uuid = record["uuid"] as? String ?: return null
        val username = record["username"] as? String ?: ""
        val title = record["title"] as? String ?: ""
        // The record title is often the captured URL (for example
        // accounts.google.com), while the username is the identity the
        // user needs to distinguish between multiple accounts on that
        // site. Put the identity first in both dropdown and keyboard UI.
        val displayTitle = username.ifEmpty { title.ifEmpty { "NexxPass" } }
        val displaySubtitle = if (username.isNotEmpty()) {
            title.takeIf { it.isNotEmpty() && it != username } ?: "Saved login"
        } else {
            "Saved login"
        }

        val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
            setTextViewText(R.id.autofill_title, displayTitle)
            setTextViewText(R.id.autofill_subtitle, displaySubtitle)
        }

        val inlinePresentation = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
            val attributionPendingIntent = PendingIntent.getActivity(
                context,
                uuid.hashCode(),
                Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            // On the keyboard inline strip, show only the username/identity when
            // present — no need to repeat the matched website name/URL.
            val inlineSubtitle = if (username.isNotEmpty()) "" else "Saved login"
            buildInlinePresentation(context, inlineSpec, displayTitle, inlineSubtitle, attributionPendingIntent)
        } else null

        val builder = Dataset.Builder(presentation)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlinePresentation != null) {
            builder.setInlinePresentation(inlinePresentation)
        }

        // `inline=true` is what puts this record in the keyboard's suggestion
        // strip instead of the dropdown under the field.  Paired with Gboard's
        // own `InlineSuggestionRenderService: measuredSize=...` lines it proves
        // the chip was both offered and rendered.
        //
        // The record's title is deliberately not logged: it is vault content,
        // not a field count, and logcat is readable by any app holding the
        // READ_LOGS-adjacent diagnostics permission on older releases.
        Log.i(
            TAG,
            "buildDataset: inline=${inlinePresentation != null}, " +
                "userFields=${usernameIds.size}, pwFields=${passwordIds.size}"
        )

        if (pickSender != null) {
            // A pick row: placeholders now, the real values once picked.
            setPickPlaceholders(builder, usernameIds + passwordIds, pickSender)
            return builder.build()
        }

        for (id in usernameIds) {
            builder.setValue(id, AutofillValue.forText(username), MATCH_ANY_TEXT)
        }

        if (passwordIds.isNotEmpty()) {
            val password = prefetchedPassword ?: fetchPassword(engine, uuid)
            Log.i(TAG, "buildDataset: hasPw=${password.isNotEmpty()}, pwFieldsCount=${passwordIds.size}")
            if (password.isNotEmpty()) {
                for (id in passwordIds) {
                    builder.setValue(id, AutofillValue.forText(password), MATCH_ANY_TEXT)
                }
            }
        }

        return builder.build()
    }

    /**
     * A dataset that opens the vault search instead of filling directly.
     *
     * Android cannot build datasets lazily: every candidate password is
     * decrypted before the user picks anything. This row carries only
     * placeholders and an authentication IntentSender; the real values are
     * returned by [AutofillSearchActivity] after the user chooses a record.
     * It is what a fill response shows when nothing matched, when the
     * match list was capped, or when the user wants a different login.
     */
    /**
     * A pick row's fields: empty placeholders with the match-any filter
     * (so the row stays listed while the person types, like every other
     * row) and the authentication that fills the real values. The
     * framework never commits a placeholder: tapping the row runs the
     * authentication, and a cancelled one fills nothing.
     */
    internal fun setPickPlaceholders(
        builder: Dataset.Builder,
        ids: List<AutofillId>,
        sender: IntentSender,
    ) {
        for (id in ids.distinct()) {
            builder.setValue(id, AutofillValue.forText(""), MATCH_ANY_TEXT)
        }
        builder.setAuthentication(sender)
    }

    /**
     * The page's scheme ("https", "http"), or "" when unknown: Android
     * reports it from API 28 only. Never read below that (it crashed
     * API 26/27 devices, review P0-3).
     */
    fun findWebScheme(structure: AssistStructure): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return ""
        fun walk(node: AssistStructure.ViewNode): String? {
            if (!node.webDomain.isNullOrBlank()) {
                node.webScheme?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }?.let { return it }
            }
            for (i in 0 until node.childCount) walk(node.getChildAt(i))?.let { return it }
            return null
        }
        for (i in 0 until structure.windowNodeCount) {
            walk(structure.getWindowNodeAt(i).rootViewNode)?.let { return it }
        }
        return ""
    }

    fun buildSearchDataset(
        context: Context,
        inlineSpec: InlinePresentationSpec?,
        domain: String,
        fillableIds: List<AutofillId>,
        formKind: String = "login",
        sourcePackage: String = ""
    ): Dataset? {
        if (fillableIds.isEmpty()) return null
        val noun = when (formKind) {
            "card" -> "card"
            "identity" -> "identity"
            else -> "login"
        }
        val subtitle = if (domain.isNotEmpty()) "Find a $noun for $domain" else "Find a saved $noun"
        val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
            setTextViewText(R.id.autofill_title, "Search NexxPass")
            setTextViewText(R.id.autofill_subtitle, subtitle)
        }

        // Dropdown (and inline) launches get one-time tokens of their own:
        // a launch consumes its token, so sharing one would break the
        // second entry point after a cancelled first attempt.
        val dropdownToken = AutofillLaunchGuard.issue()
        val dropdownSender = PendingIntent.getActivity(
            context,
            dropdownToken.hashCode(),
            searchIntent(context, dropdownToken, domain, formKind, sourcePackage),
            authenticatingPendingIntentFlags()
        ).intentSender

        val builder = Dataset.Builder(presentation).setAuthentication(dropdownSender)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
            val inlineToken = AutofillLaunchGuard.issue()
            val inlineSender = PendingIntent.getActivity(
                context,
                inlineToken.hashCode() + 1,
                searchIntent(context, inlineToken, domain, formKind, sourcePackage),
                authenticatingPendingIntentFlags()
            )
            // Deliberately shorter than the dropdown subtitle: a chip with
            // a long domain renders very wide, and the IME then requests
            // fewer suggestion slots — which would crowd the "Generate
            // password" row out of the keyboard strip.
            buildInlinePresentation(
                context, inlineSpec, "Search NexxPass",
                "Find a saved ${if (formKind == "identity") "identity" else if (formKind == "card") "card" else "login"}",
                inlineSender
            )?.let { builder.setInlinePresentation(it) }
        }

        // Placeholders keep the framework satisfied; they are replaced by
        // the dataset [AutofillSearchActivity] returns once the user has
        // picked a record, and never committed if the activity is
        // cancelled (the framework cancels the fill in that case).
        for (id in fillableIds) {
            builder.setValue(id, AutofillValue.forText(""), MATCH_ANY_TEXT, presentation)
        }
        return builder.build()
    }

    private fun searchIntent(
        context: Context,
        token: String,
        domain: String,
        formKind: String = "login",
        sourcePackage: String = ""
    ): Intent =
        Intent(context, AutofillSearchActivity::class.java).apply {
            action = ACTION_SEARCH_AND_FILL
            putExtra(AutofillLaunchGuard.EXTRA_TOKEN, token)
            putExtra(EXTRA_SEARCH_DOMAIN, domain)
            putExtra(EXTRA_SEARCH_FORM_KIND, formKind)
            putExtra(EXTRA_SEARCH_PACKAGE, sourcePackage)
        }

    /**
     * A dataset that fills a freshly generated strong password.
     *
     * Offered only when no saved login matched the form (see
     * [buildFillResponseForStructure]) — the "I'm creating an account"
     * case. The value comes from the Rust generator (the same uniform-
     * distribution core the app's generator screen uses) through the
     * bridge; a `SecureRandom` fallback keeps the row alive when the
     * bridge is briefly busy, so the suggestion never flickers in and
     * out. No authentication: tapping it fills directly, exactly like a
     * suggested credential.
     */
    fun buildGenerateDataset(
        context: Context,
        inlineSpec: InlinePresentationSpec?,
        engine: FlutterEngine?,
        passwordIds: List<AutofillId>
    ): Dataset? {
        if (passwordIds.isEmpty()) return null
        val password = generatePassword(engine)
        if (password.isEmpty()) return null
        return try {
            val presentation = RemoteViews(context.packageName, R.layout.autofill_dataset_item).apply {
                setTextViewText(R.id.autofill_title, "Generate password")
                setTextViewText(R.id.autofill_subtitle, "Strong, unique password")
            }
            val builder = Dataset.Builder(presentation)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && inlineSpec != null) {
                val attributionPendingIntent = PendingIntent.getActivity(
                    context,
                    "nexxpass-generate".hashCode(),
                    Intent(context, MainActivity::class.java),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
                buildInlinePresentation(
                    context, inlineSpec, "Generate password", "NexxPass", attributionPendingIntent
                )?.let { builder.setInlinePresentation(it) }
            }

            for (id in passwordIds) {
                builder.setValue(id, AutofillValue.forText(password), MATCH_ANY_TEXT)
            }
            Log.i(TAG, "buildGenerateDataset: len=${password.length}, pwFields=${passwordIds.size}")
            builder.build()
        } catch (e: Exception) {
            Log.e(TAG, "buildGenerateDataset failed: ${e.message}", e)
            null
        }
    }

    /** A strong password for the generate row; never logged. */
    fun generatePassword(engine: FlutterEngine?): String {
        if (engine != null) {
            val raw = queryBridge(
                engine,
                "generatePassword",
                mapOf<String, Any?>("length" to GENERATED_PASSWORD_LENGTH),
                PASSWORD_TIMEOUT_MS
            )
            if (raw is String && raw.isNotEmpty()) return raw
        }
        return fallbackGeneratePassword()
    }

    /**
     * In-process fallback for [generatePassword]: alphanumeric + symbols,
     * ambiguous characters excluded, drawn from `SecureRandom`. Used only
     * when the Rust bridge does not answer in time.
     */
    private fun fallbackGeneratePassword(): String {
        val chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#%^*"
        val rnd = java.security.SecureRandom()
        return buildString(GENERATED_PASSWORD_LENGTH) {
            repeat(GENERATED_PASSWORD_LENGTH) { append(chars[rnd.nextInt(chars.length)]) }
        }
    }

    /** Decrypts one record's password through the bridge, zeroing where possible. */
    fun fetchPassword(engine: FlutterEngine, uuid: String): String {
        val raw = queryBridge(
            engine, "fillPassword", mapOf<String, Any?>("uuid" to uuid), PASSWORD_TIMEOUT_MS
        )
        return decodePasswordRaw(raw)
    }

    private fun decodePasswordRaw(raw: Any?): String = when (raw) {
        is ByteArray -> String(raw, Charsets.UTF_8)
        is List<*> -> buildString {
            for (b in raw) {
                val code = (b as? Number)?.toInt()
                if (code != null) append(code.toChar())
            }
        }.also { zeroList(raw) }
        is String -> raw
        else -> ""
    }

    fun buildInlinePresentation(
        context: Context,
        spec: InlinePresentationSpec,
        title: String,
        subtitle: String,
        pendingIntent: PendingIntent
    ): InlinePresentation? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        return try {
            val builder = InlineSuggestionUi.newContentBuilder(pendingIntent)
            builder.setTitle(title.ifEmpty { "NexxPass" })
            if (subtitle.isNotEmpty()) {
                builder.setSubtitle(subtitle)
            }
            builder.setContentDescription(if (subtitle.isNotEmpty()) "$title - $subtitle" else title)
            try {
                val icon = Icon.createWithResource(context, R.mipmap.ic_launcher)
                builder.setStartIcon(icon)
            } catch (_: Exception) {}
            val slice = builder.build().slice
            InlinePresentation(slice, spec, false)
        } catch (e: Exception) {
            Log.e(TAG, "buildInlinePresentation failed: ${e.message}", e)
            null
        }
    }

    @Suppress("UNCHECKED_CAST")
    fun zeroList(list: List<*>) {
        try {
            if (list is MutableList<*>) {
                (list as MutableList<Any?>).fill(0)
            }
        } catch (_: Exception) {
            // Immutable platform list — best effort only.
        }
    }

    @Suppress("UNCHECKED_CAST")
    fun decodeRecords(raw: Any?): List<Map<String, Any?>> {
        if (raw !is Map<*, *>) return emptyList()
        val records = raw["records"] as? List<*> ?: return emptyList()
        return records.filterIsInstance<Map<*, *>>().map { it as Map<String, Any?> }
    }
}
