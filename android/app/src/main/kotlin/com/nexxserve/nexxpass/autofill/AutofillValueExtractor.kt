package com.nexxserve.nexxpass.autofill

import android.app.assist.AssistStructure
import android.os.Build
import android.view.autofill.AutofillId
import androidx.annotation.RequiresApi
import com.nexxserve.nexxpass.autofill.AutofillStructureParser.parseLogin

/**
 * Walks the view tree: field snapshots, the page domain, and the values a
 * save request carries.
 */
@RequiresApi(Build.VERSION_CODES.O)
internal object AutofillValueExtractor {

    internal fun collectSnapshots(
        node: AssistStructure.ViewNode,
        out: MutableList<LoginFormParser.FieldSnapshot>,
        idsByKey: MutableMap<String, AutofillId>,
        inheritedDomain: String?,
        path: List<Int>,
        /**
         * Text of the closest `TextView` seen so far, in tree order.
         *
         * Android labels a field by putting a `TextView` above it inside
         * the same container — that is what `TextInputLayout` does — and the
         * framework reports that text on the `TextView`, not on the input.
         * Carried down the walk so a native field with no hint, no
         * `autofillId` suffix and no content description is still readable,
         * which is the difference between filling a native app's checkout
         * and not.
         */
        inheritedLabel: String?,
        budget: WalkBudget,
    ) {
        if (!budget.enter(path.size)) return
        val webDomain = node.webDomain
            ?.let { cleanDomain(it) }
            ?.takeIf { it.isNotEmpty() }
            ?: inheritedDomain
        // Only a static text node can be a label. A node that is itself an
        // entry carries the *user's* content, which must never be fed to a
        // classifier, so anything the framework typed as fillable — or
        // anything with its own autofillId — is excluded. `isEditable` is
        // not on ViewNode, so the autofillId check stands in for it.
        val isStaticText = node.visibility == android.view.View.VISIBLE &&
            !isTextEntry(node) &&
            !isListEntry(node) &&
            node.autofillId == null &&
            node.htmlInfo == null &&
            node.inputType == 0
        val ownLabel = if (isStaticText) {
            node.text?.toString()?.takeIf { it.isNotBlank() } ?: inheritedLabel
        } else {
            inheritedLabel
        }
        if (node.visibility == android.view.View.VISIBLE) {
            val autofillId = node.autofillId
            if (autofillId != null) {
                // Record every visible id, field or not.  Only ids the
                // parsers recognise become fields, but the *rest* must
                // still reach `ignoredIds` on the response: a browser
                // reports its omnibox as an autofillable view, rewrites
                // that text mid-session, and the framework otherwise hides
                // the freshly shown dropdown to "re-filter" it (Bitwarden
                // ignores every non-fillable id for the same reason).
                idsByKey.putIfAbsent(autofillId.toString(), autofillId)
            }
            // Spinners (month/year pickers) are not text entries but are
            // card fields, and only reachable through autofillOptions.
            if (autofillId != null && (isTextEntry(node) || isListEntry(node))) {
                val key = autofillId.toString()
                idsByKey[key] = autofillId
                val html = node.htmlInfo
                val attrs = html?.attributes
                fun htmlAttr(name: String): String? =
                    attrs?.find { it.first.equals(name, ignoreCase = true) }?.second
                out.add(
                    LoginFormParser.FieldSnapshot(
                        key = key,
                        inputType = node.inputType,
                        autofillHints = node.autofillHints,
                        idEntry = node.idEntry,
                        hint = node.hint?.toString(),
                        contentDescription = node.contentDescription?.toString(),
                        visibleLabel = ownLabel,
                        htmlType = htmlAttr("type"),
                        htmlName = htmlAttr("name"),
                        htmlId = htmlAttr("id"),
                        htmlAutocomplete = htmlAttr("autocomplete"),
                        isFocused = node.isFocused,
                        autofillType = node.autofillType,
                        autofillOptions = node.autofillOptions
                            ?.map { it.toString() }
                            .orEmpty(),
                        path = path,
                        webDomain = webDomain,
                    )
                )
            }
        }
        for (i in 0 until node.childCount) {
            collectSnapshots(
                node.getChildAt(i), out, idsByKey, webDomain, path + i, ownLabel, budget
            )
        }
    }

    fun isTextEntry(node: AssistStructure.ViewNode): Boolean {
        // Only nodes the Android autofill framework has typed as text are candidates.
        // inputType alone is not reliable — inputType != 0 is true for search bars,
        // URL bars, message fields, etc. AUTOFILL_TYPE_TEXT is the framework-assigned
        // type that only applies to fields the framework itself considers fillable text.
        if (node.autofillType == android.view.View.AUTOFILL_TYPE_TEXT) return true
        // HTML inputs in WebViews have autofillType=NONE but can still be filled.
        val htmlInfo = node.htmlInfo ?: return false
        val tag = htmlInfo.tag?.lowercase()
        if (tag != "input" && tag != "textarea") return false
        val type = htmlInfo.attributes
            ?.find { it.first.equals("type", ignoreCase = true) }
            ?.second
            ?.lowercase()
        return !AutofillFieldClassifier.isNonTextHtmlType(type)
    }

    /**
     * Whether a node is a dropdown, i.e. one the framework expects to be
     * filled by adapter index rather than by text.
     */
    fun isListEntry(node: AssistStructure.ViewNode): Boolean {
        if (node.autofillType != android.view.View.AUTOFILL_TYPE_LIST) return false
        if (!node.autofillOptions.isNullOrEmpty()) return true
        // WebView <select>: the framework leaves the type unset, so the
        // HTML tag is the only thing that says "this is a list".
        return node.htmlInfo?.tag?.lowercase() == "select"
    }

    /**
     * Extract the web domain from the AssistStructure, or "" for a native app.
     *
     * We do NOT fall back to window titles.  Many apps ship titles that look like
     * domains (e.g. "Spotify", "netflix.com" in the activity label), and treating
     * them as domains sends the vault into title-based matching and produces
     * autofill suggestions on unrelated screens.
     */
    fun extractDomain(structure: AssistStructure): String {
        for (i in 0 until structure.windowNodeCount) {
            val d = findWebDomain(structure.getWindowNodeAt(i).rootViewNode)
            if (!d.isNullOrBlank()) return cleanDomain(d)
        }
        return ""
    }

    fun cleanDomain(raw: String): String {
        var s = raw.trim()
        if (s.startsWith("http://", ignoreCase = true) || s.startsWith("https://", ignoreCase = true)) {
            try {
                val uri = android.net.Uri.parse(s)
                val host = uri.host
                if (!host.isNullOrBlank()) s = host
            } catch (_: Exception) {}
        }
        if (s.contains("/")) {
            s = s.substringBefore("/")
        }
        if (s.contains(":")) {
            s = s.substringBefore(":")
        }
        return s.removePrefix("www.").trim().trimEnd('/', '\\')
    }

    /**
     * Screen-level fallback for the web domain. Field-level domains (see
     * [parseLogin]) are preferred; this is only used when no field was
     * classified, e.g. on the save path.
     *
     * The old `webScheme` + `text` fallback is deliberately gone:
     * `getWebScheme` is API 28 only (a crash on API 26/27 devices), and
     * reading a page's *text* as a domain offered credentials on pages
     * whose text merely looked like one.
     */
    fun findWebDomain(node: AssistStructure.ViewNode): String? {
        node.webDomain?.let { raw ->
            val trimmed = cleanDomain(raw)
            if (trimmed.isNotEmpty()) return trimmed
        }
        for (i in 0 until node.childCount) {
            findWebDomain(node.getChildAt(i))?.let { return it }
        }
        return null
    }

    fun collectValuesForIds(
        node: AssistStructure.ViewNode,
        usernameIds: Set<AutofillId>,
        passwordIds: Set<AutofillId>,
        onUsername: (String) -> Unit,
        onPassword: (String) -> Unit,
        onPasswordWithId: ((AutofillId, String) -> Unit)? = null
    ) {
        val id = node.autofillId
        if (id != null && (id in usernameIds || id in passwordIds)) {
            val value = node.autofillValue?.textValue?.toString()
                ?: node.text?.toString()
            if (!value.isNullOrBlank()) {
                if (id in passwordIds) {
                    onPassword(value)
                    onPasswordWithId?.invoke(id, value)
                } else {
                    onUsername(value)
                }
            }
        }
        for (i in 0 until node.childCount) {
            collectValuesForIds(
                node.getChildAt(i), usernameIds, passwordIds,
                onUsername, onPassword, onPasswordWithId
            )
        }
    }

    /**
     * The text the form's identifier fields currently hold.
     *
     * [passwordIds] is passed empty on purpose: a password value is never
     * fetched here — not compared, not retained, not logged. The strings
     * that come back are handed to [AutofillRanking], matched against
     * record usernames, and dropped with this call's frame.
     */
    internal fun identifierValuesIn(
        structure: AssistStructure,
        usernameIds: List<AutofillId>,
    ): List<String> {
        if (usernameIds.isEmpty()) return emptyList()
        val ids = usernameIds.toSet()
        val out = mutableListOf<String>()
        for (i in 0 until structure.windowNodeCount) {
            collectValuesForIds(
                structure.getWindowNodeAt(i).rootViewNode,
                ids,
                emptySet(),
                onUsername = { out.add(it) },
                onPassword = {},
            )
        }
        return out
    }

    /** Longest account-name text [staticAccountTexts] will carry. */
    private const val MAX_EVIDENCE_TEXT = 256

    /**
     * Plain text the screen displays that names an account.
     *
     * A second step usually has no identifier input left at all: the page
     * *shows* the email it collected on the first step — a bare `<div>`
     * above the password box. That text is the loudest statement a page
     * makes about which login it is running, so it counts as evidence for
     * [AutofillRanking] — the difference between picking the right one of
     * two Google logins at step two and picking twice.
     *
     * Only static text qualifies: no view the framework typed as fillable,
     * mirroring the label walk's rule (entries carry the *user's* content).
     * Unlike that walk, htmlInfo presence is not disqualifying — a browser
     * may tag its text nodes — because the safety property here is not
     * "is this a label" but exact equality with a saved username, which a
     * page about some other account cannot satisfy. The text is never
     * logged and never stored.
     */
    internal fun staticAccountTexts(structure: AssistStructure): List<String> {
        val out = mutableListOf<String>()
        for (i in 0 until structure.windowNodeCount) {
            collectStaticText(structure.getWindowNodeAt(i).rootViewNode, out)
        }
        return out
    }

    private fun collectStaticText(node: AssistStructure.ViewNode, out: MutableList<String>) {
        if (node.visibility == android.view.View.VISIBLE &&
            node.autofillId == null &&
            node.inputType == 0 &&
            node.autofillType == android.view.View.AUTOFILL_TYPE_NONE &&
            !isTextEntry(node) &&
            !isListEntry(node)
        ) {
            node.text?.toString()?.trim()?.let {
                if (it.isNotEmpty() && it.length <= MAX_EVIDENCE_TEXT) out.add(it)
            }
        }
        for (i in 0 until node.childCount) {
            collectStaticText(node.getChildAt(i), out)
        }
    }

    /**
     * The value a filled field holds, or `null`.
     *
     * Spinners are the reason this exists: a month picker reports its
     * selection as an *index* into `autofillOptions`, not as text, so
     * reading only `autofillValue` would capture "3" for March's fourth
     * position. Falling back to the option at that index turns it back
     * into the month the user actually chose.
     */
    fun capturedValueOf(node: AssistStructure.ViewNode): String? {
        node.autofillValue?.textValue?.toString()?.let { if (it.isNotBlank()) return it }
        // A spinner holds no text value: `autofillValue` on such a node is
        // null or empty, and what the user chose is the node's own text, so
        // the fallback below is what actually reads a captured month or
        // year. (Reading a numeric index here would capture "3" for the
        // fourth position, not "April".)
        if (node.autofillType == android.view.View.AUTOFILL_TYPE_LIST) {
            node.text?.toString()?.let { if (it.isNotBlank()) return it }
        }
        node.text?.toString()?.let { if (it.isNotBlank()) return it }
        return null
    }

    /** @see CardFieldClassifier.parseExpiry */
    fun parseCardExpiry(raw: String): Pair<Int?, Int?> =
        CardFieldClassifier.parseExpiry(raw)

    /**
     * Read a captured card out of a save request's structures.
     *
     * The number is digits only — a form may hand back `4111 1111 1111
     * 1111` — and it is the one required field, so a form without one is
     * not a card form and returns null. Expiry is split from either a
     * combined field or separate month and year inputs.
     */
    fun collectCardValues(
        node: AssistStructure.ViewNode,
        targets: Map<AutofillId, CardTarget>,
        into: MutableMap<String, String>
    ): Boolean {
        var foundNumber = false
        val id = node.autofillId
        if (id != null && targets.containsKey(id)) {
            val value = capturedValueOf(node)
            if (!value.isNullOrBlank()) {
                when (targets[id]?.role) {
                    CardFieldClassifier.CardRole.NUMBER -> {
                        into["number"] = value.filter { it.isDigit() }
                        foundNumber = into["number"]?.isNotEmpty() == true
                    }
                    CardFieldClassifier.CardRole.CODE ->
                        into.putIfAbsent("code", value.filter { it.isDigit() })
                    CardFieldClassifier.CardRole.CARDHOLDER ->
                        into.putIfAbsent("cardholderName", value)
                    CardFieldClassifier.CardRole.EXPIRY_DATE ->
                        into.putIfAbsent("expiry", value)
                    CardFieldClassifier.CardRole.EXPIRY_MONTH -> {
                        val (m, y) = parseCardExpiry(value)
                        if (m != null) into.putIfAbsent("expiryMonth", m.toString())
                        if (y != null) into.putIfAbsent("expiryYear", y.toString())
                    }
                    CardFieldClassifier.CardRole.EXPIRY_YEAR ->
                        CardFieldClassifier.parseYearOnly(value)?.let { year ->
                            into.putIfAbsent("expiryYear", year.toString())
                        }
                    CardFieldClassifier.CardRole.BRAND ->
                        into.putIfAbsent("brand", value)
                    else -> Unit
                }
            }
        }
        for (i in 0 until node.childCount) {
            foundNumber = collectCardValues(node.getChildAt(i), targets, into) || foundNumber
        }
        return foundNumber
    }

    /**
     * Collect the personal details the user actually typed, keyed by the
     * same role names the vault writes back under.
     *
     * `putIfAbsent` throughout, so the first context to name a field wins
     * and a re-submitted step cannot overwrite what step 1 captured.
     *
     * Returns nothing: an identity form has no decisive field, so the
     * emptiness check happens once at the top level.
     */
    fun collectIdentityValues(
        node: AssistStructure.ViewNode,
        targets: Map<AutofillId, IdentityTarget>,
        into: MutableMap<String, String>
    ) {
        val id = node.autofillId
        if (id != null && targets.containsKey(id)) {
            val value = capturedValueOf(node)
            val role = targets[id]?.role
            if (!value.isNullOrBlank() && role != null && role.secretKey.isNotEmpty()) {
                into.putIfAbsent(role.secretKey, value.trim())
            }
        }
        for (i in 0 until node.childCount) {
            collectIdentityValues(node.getChildAt(i), targets, into)
        }
    }
}
