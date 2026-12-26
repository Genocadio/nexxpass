package com.nexxserve.nexxpass.autofill

import android.app.assist.AssistStructure
import android.os.Build
import android.util.Log
import android.view.autofill.AutofillId
import androidx.annotation.RequiresApi
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.CARD_RECORD_TYPE
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.IDENTITY_RECORD_TYPE
import com.nexxserve.nexxpass.autofill.AutofillDatasetBuilder.LOGIN_RECORD_TYPE
import com.nexxserve.nexxpass.autofill.AutofillValueExtractor.collectSnapshots

/**
 * Reads an [AssistStructure] once and classifies it as a login, card or
 * identity form.
 */
@RequiresApi(Build.VERSION_CODES.O)
internal object AutofillStructureParser {

    private const val TAG = "NexxPassAutofill"

    /**
     * Parse a screen as a card form, a login form, or an identity form, and
     * return the one the user is actually in.
     *
     * ## Why this is a competition, not a ladder
     *
     * A checkout page holds a payment form, a shipping address and often a
     * sign-in box at once. Deciding the kind by *priority* — card, then
     * login, then identity — reads the tree once and is then wrong for the
     * rest of the user's session: focus the "Street address" box and a card
     * number ten fields away still wins, so the address being typed is
     * declared unfillable and no identity record is offered.
     *
     * Instead every parser runs, and the one whose fields include the
     * **focused** field wins. That is the user's statement of intent, and it
     * moves with them across the page, which is how Bitwarden selects too.
     * The safety property is unchanged: exactly one kind is returned, and
     * every other field on the screen stays in `ignoredIds`, so no dataset
     * can reach it.
     *
     * Each parser still resolves *within* its own kind first — focused
     * container, then sole group, then tree order — so a page with two
     * address forms fills the one being typed into. This only decides
     * between kinds.
     *
     * The field walk is shared: one [collectStructure] feeds all three
     * parsers, so a mixed page is read once rather than three times.
     */
    fun parseForm(structure: AssistStructure): ParsedForm? {
        val (snapshots, idsByKey) = collectStructure(structure)
        if (snapshots.isEmpty()) return null

        val login = LoginFormParser.selectForm(snapshots)?.let { buildParsedLogin(it, snapshots, idsByKey) }
        val card = CardFormParser.selectForm(snapshots)?.let { buildParsedCard(it, snapshots, idsByKey) }
        val identity = IdentityFormParser.selectForm(snapshots)
            ?.let { buildParsedIdentity(it, snapshots, idsByKey) }

        val keyOrder = snapshots.withIndex().associate { (index, snapshot) -> snapshot.key to index }
        val focusedKey = snapshots.firstOrNull { it.isFocused }?.key
        // Three candidates, each already resolved to one container by its
        // own parser, competing on focus and then anchors.
        val candidates = listOfNotNull(
            login?.let {
                FormPartitionSelector.Candidate(
                    kind = FormPartitionSelector.Kind.LOGIN,
                    fillableKeys = it.usernameIds.mapNotNull { id -> id.toString() } +
                        it.passwordIds.mapNotNull { id -> id.toString() },
                    decisiveKeys = it.passwordIds.mapNotNull { id -> id.toString() },
                    order = keyOrder[it.passwordIds.firstOrNull()?.toString()]
                        ?: keyOrder[it.usernameIds.firstOrNull()?.toString()]
                        ?: 0,
                )
            },
            card?.let {
                FormPartitionSelector.Candidate(
                    kind = FormPartitionSelector.Kind.CARD,
                    fillableKeys = it.fillableIds.map { id -> id.toString() },
                    decisiveKeys = it.numberIds.map { id -> id.toString() },
                    order = keyOrder[it.numberIds.firstOrNull()?.toString()] ?: 0,
                )
            },
            identity?.let {
                // No decisive keys, deliberately. A name, a postcode and a
                // phone each open an identity form, a billing form and a
                // newsletter signup, so none of them is evidence of one
                // kind over another. Identity therefore competes on size
                // alone, which is what stops a two-field footer from
                // displacing a real login form.
                FormPartitionSelector.Candidate(
                    kind = FormPartitionSelector.Kind.IDENTITY,
                    fillableKeys = it.fillableIds.map { id -> id.toString() },
                    order = keyOrder[it.fillableIds.firstOrNull()?.toString()] ?: 0,
                )
            },
        )

        return when (FormPartitionSelector.choose(candidates, focusedKey)) {
            FormPartitionSelector.Kind.LOGIN -> login?.let { ParsedForm.Login(it) }
            FormPartitionSelector.Kind.CARD -> card?.let { ParsedForm.Card(it) }
            FormPartitionSelector.Kind.IDENTITY -> identity?.let { ParsedForm.Identity(it) }
            null -> login?.let { ParsedForm.Login(it) }
                ?: card?.let { ParsedForm.Card(it) }
                ?: identity?.let { ParsedForm.Identity(it) }
        }
    }

    /**
     * Parse a screen the way Bitwarden/KeePassDX do: only a login form
     * (password + paired username, or a focused identifier on step 1),
     * grouped so a page holding several forms fills exactly one of them.
     *
     * Each field keeps its own web domain (inherited down the tree), so a
     * cross-origin login widget is matched against its own site rather
     * than the page that embedded it.
     */
    fun parseLogin(structure: AssistStructure): ParsedLogin? {
        val (snapshots, idsByKey) = collectStructure(structure)
        val selection = LoginFormParser.selectForm(snapshots) ?: return null
        return buildParsedLogin(selection, snapshots, idsByKey)
    }

    /**
     * Turn a [LoginFormParser] selection into ids, over an existing walk.
     *
     * Split out of [parseLogin] so [parseForm] can run all three parsers
     * over one shared field walk.
     */
    private fun buildParsedLogin(
        selection: LoginFormParser.LoginSelection,
        snapshots: List<LoginFormParser.FieldSnapshot>,
        idsByKey: Map<String, AutofillId>
    ): ParsedLogin? {
        val usernameIds = selection.usernameKeys.mapNotNull { idsByKey[it] }.distinct()
        val passwordIds = selection.passwordKeys.mapNotNull { idsByKey[it] }.distinct()
        if (usernameIds.isEmpty() && passwordIds.isEmpty()) return null

        val selectedKeys = selection.selectedKeys.ifEmpty {
            selection.usernameKeys + selection.passwordKeys
        }.toSet()
        val ignoredIds = idsByKey
            .filterKeys { it !in selectedKeys }
            .values
            .toList()
        val domain = snapshots
            .filter { it.key in selectedKeys }
            .mapNotNull { it.webDomain }
            .firstOrNull()
            ?: snapshots.mapNotNull { it.webDomain }.firstOrNull()
            ?: ""
        return ParsedLogin(usernameIds, passwordIds, domain, ignoredIds)
    }

    /** One walk of a structure: its fields, their ids, and how far it got. */
    private class StructureWalk(
        val snapshots: List<LoginFormParser.FieldSnapshot>,
        val idsByKey: Map<String, AutofillId>,
        val budget: WalkBudget,
    )

    /**
     * The last structure walked. One request parses its structure as a
     * login, a card and an identity form, and the response builder parses
     * it again: the tree is read once. Held weakly, so a finished
     * request's structure is not kept alive.
     */
    @Volatile
    private var lastWalk: Pair<java.lang.ref.WeakReference<AssistStructure>, StructureWalk>? = null

    private fun walkStructure(structure: AssistStructure): StructureWalk {
        lastWalk?.let { (ref, walk) -> if (ref.get() === structure) return walk }
        val snapshots = mutableListOf<LoginFormParser.FieldSnapshot>()
        val idsByKey = linkedMapOf<String, AutofillId>()
        val budget = WalkBudget()
        for (i in 0 until structure.windowNodeCount) {
            collectSnapshots(
                structure.getWindowNodeAt(i).rootViewNode,
                snapshots,
                idsByKey,
                inheritedDomain = null,
                path = listOf(i),
                inheritedLabel = null,
                budget = budget,
            )
        }
        if (budget.truncated) {
            Log.w(TAG, "walk: stopped at ${budget.nodes} nodes (tree too large or too deep)")
        }
        return StructureWalk(snapshots, idsByKey, budget).also {
            lastWalk = java.lang.ref.WeakReference(structure) to it
        }
    }

    /** How large [structure]'s walk was, for the request log line. */
    internal fun walkBudgetOf(structure: AssistStructure): WalkBudget = walkStructure(structure).budget

    /** Walks every window once, returning the fields and their `AutofillId`s. */
    private fun collectStructure(
        structure: AssistStructure
    ): Pair<List<LoginFormParser.FieldSnapshot>, Map<String, AutofillId>> =
        walkStructure(structure).let { it.snapshots to it.idsByKey }

    /**
     * Parse a screen as a card form, or return `null` when it is not one.
     *
     * Shares its field walk with [parseLogin] so a page holding both an
     * account form and a payment form is read once and split into two
     * disjoint selections: the caller offers cards for this screen, and
     * logins for the other, never a mix.
     */
    fun parseCard(structure: AssistStructure): ParsedCard? {
        val (snapshots, idsByKey) = collectStructure(structure)
        val selection = CardFormParser.selectForm(snapshots) ?: return null
        return buildParsedCard(selection, snapshots, idsByKey)
    }

    /**
     * Turn a [CardFormParser] selection into ids, over an existing walk.
     *
     * Split out of [parseCard] so [parseForm] can share one field walk
     * across all three parsers.
     */
    private fun buildParsedCard(
        selection: CardFormParser.CardSelection,
        snapshots: List<LoginFormParser.FieldSnapshot>,
        idsByKey: Map<String, AutofillId>
    ): ParsedCard? {
        val byKey = snapshots.associateBy { it.key }
        val selectedKeys = selection.selectedKeys.toSet()
        val targets = linkedMapOf<AutofillId, CardTarget>()
        fun add(keys: List<String>, role: CardFieldClassifier.CardRole) {
            for (key in keys) {
                val id = idsByKey[key] ?: continue
                val snapshot = byKey[key] ?: continue
                targets[id] = CardTarget(
                    role = role,
                    autofillType = snapshot.autofillType,
                    options = snapshot.autofillOptions,
                )
            }
        }
        add(selection.numberKeys, CardFieldClassifier.CardRole.NUMBER)
        add(selection.cardholderKeys, CardFieldClassifier.CardRole.CARDHOLDER)
        add(selection.expiryDateKeys, CardFieldClassifier.CardRole.EXPIRY_DATE)
        add(selection.expiryMonthKeys, CardFieldClassifier.CardRole.EXPIRY_MONTH)
        add(selection.expiryYearKeys, CardFieldClassifier.CardRole.EXPIRY_YEAR)
        add(selection.codeKeys, CardFieldClassifier.CardRole.CODE)
        add(selection.brandKeys, CardFieldClassifier.CardRole.BRAND)
        if (targets.isEmpty()) return null

        val numberIds = selection.numberKeys.mapNotNull { idsByKey[it] }.distinct()
        val optionalIds = (selection.selectedKeys - selection.numberKeys.toSet())
            .mapNotNull { idsByKey[it] }
            .filter { it in targets }
            .distinct()
        val ignoredIds = idsByKey
            .filterKeys { it !in selectedKeys }
            .values
            .toList()
        val domain = snapshots
            .filter { it.key in selectedKeys }
            .mapNotNull { it.webDomain }
            .firstOrNull()
            ?: snapshots.mapNotNull { it.webDomain }.firstOrNull()
            ?: ""
        return ParsedCard(targets, numberIds, optionalIds, domain, ignoredIds)
    }

    /**
     * Parse a screen as an identity form, or return `null` when it is not
     * one.
     *
     * Shares its field walk with [parseCard] and [parseLogin] so a checkout
     * holding an account, an address and a payment form is read once and
     * split into disjoint selections.
     */
    fun parseIdentity(structure: AssistStructure): ParsedIdentity? {
        val (snapshots, idsByKey) = collectStructure(structure)
        val selection = IdentityFormParser.selectForm(snapshots) ?: return null
        return buildParsedIdentity(selection, snapshots, idsByKey)
    }

    /**
     * Turn an [IdentityFormParser] selection into ids, over an existing walk.
     *
     * Split out of [parseIdentity] so [parseForm] can share one field walk
     * across all three parsers.
     */
    private fun buildParsedIdentity(
        selection: IdentityFormParser.IdentitySelection,
        snapshots: List<LoginFormParser.FieldSnapshot>,
        idsByKey: Map<String, AutofillId>
    ): ParsedIdentity? {
        val byKey = snapshots.associateBy { it.key }
        val selectedKeys = selection.selectedKeys.toSet()
        val targets = linkedMapOf<AutofillId, IdentityTarget>()
        for ((role, keys) in selection.targets) {
            for (key in keys) {
                val id = idsByKey[key] ?: continue
                val snapshot = byKey[key] ?: continue
                targets[id] = IdentityTarget(
                    role = role,
                    autofillType = snapshot.autofillType,
                    options = snapshot.autofillOptions,
                )
            }
        }
        if (targets.isEmpty()) return null

        val optionalIds = selection.savableTargets
            .flatMap { it.second }
            .mapNotNull { idsByKey[it] }
            .filter { it in targets }
            .distinct()
        val ignoredIds = idsByKey
            .filterKeys { it !in selectedKeys }
            .values
            .toList()
        val domain = snapshots
            .filter { it.key in selectedKeys }
            .mapNotNull { it.webDomain }
            .firstOrNull()
            ?: snapshots.mapNotNull { it.webDomain }.firstOrNull()
            ?: ""
        return ParsedIdentity(targets, optionalIds, domain, ignoredIds)
    }
}

data class ParsedLogin(
    val usernameIds: List<AutofillId>,
    val passwordIds: List<AutofillId>,
    /** Web domain of the selected form ("" for native apps). */
    val domain: String = "",
    /** Text-entry ids outside the selected form; declared unfillable. */
    val ignoredIds: List<AutofillId> = emptyList(),
)

/**
 * What kind of form a screen holds, and the fields of it.
 *
 * A screen is one kind or the other: a payment form never offers a
 * login, a login form never offers a card, and neither ever offers
 * personal details. The variants are mutually exclusive, which is what
 * lets every downstream step — the vault query, the dataset, the save
 * prompt — ask for the right fields without re-parsing the structure.
 */
sealed interface ParsedForm {
    val domain: String
    val ignoredIds: List<AutofillId>
    /** Every id the user may fill on this screen. */
    val fillableIds: List<AutofillId>
    /** The `formKind` the vault expects for this variant. */
    val formKind: String

    data class Login(val parsed: ParsedLogin) : ParsedForm {
        override val domain: String get() = parsed.domain
        override val ignoredIds: List<AutofillId> get() = parsed.ignoredIds
        override val fillableIds: List<AutofillId>
            get() = (parsed.usernameIds + parsed.passwordIds).distinct()
        override val formKind: String get() = LOGIN_RECORD_TYPE
    }

    data class Card(val parsed: ParsedCard) : ParsedForm {
        override val domain: String get() = parsed.domain
        override val ignoredIds: List<AutofillId> get() = parsed.ignoredIds
        override val fillableIds: List<AutofillId> get() = parsed.fillableIds
        override val formKind: String get() = CARD_RECORD_TYPE
    }

    data class Identity(val parsed: ParsedIdentity) : ParsedForm {
        override val domain: String get() = parsed.domain
        override val ignoredIds: List<AutofillId> get() = parsed.ignoredIds
        override val fillableIds: List<AutofillId> get() = parsed.fillableIds
        override val formKind: String get() = IDENTITY_RECORD_TYPE
    }
}

/** One fillable card field: its role and everything needed to fill it. */
data class CardTarget(
    val role: CardFieldClassifier.CardRole,
    /** `View.AUTOFILL_TYPE_*`: 1 text, 2 list. 0 when untyped. */
    val autofillType: Int,
    /** Adapter entries, for a list field. Empty for text fields. */
    val options: List<String>,
)

data class ParsedCard(
    /** Every fillable card field, keyed by id. */
    val targets: Map<AutofillId, CardTarget>,
    /**
     * The card number fields. Only these are required for a save
     * request — a checkout page asks for the name and expiry on its
     * own, and Bitwarden's `AutofillPartition.Card` requires the
     * number alone.
     */
    val numberIds: List<AutofillId>,
    /** Card fields other than the number: filled when set, saved when filled. */
    val optionalIds: List<AutofillId>,
    /** Web domain of the selected form ("" for native apps). */
    val domain: String = "",
    /** Text-entry ids outside the selected form; declared unfillable. */
    val ignoredIds: List<AutofillId> = emptyList(),
) {
    val fillableIds: List<AutofillId> get() = targets.keys.toList()
}

/** One fillable identity field: its role and how to write to it. */
data class IdentityTarget(
    val role: IdentityFieldClassifier.IdentityRole,
    /** `View.AUTOFILL_TYPE_*`: 1 text, 2 list. 0 when untyped. */
    val autofillType: Int = 0,
    /** Adapter entries, for a country/state dropdown. Empty for text. */
    val options: List<String> = emptyList(),
)

data class ParsedIdentity(
    /** Every fillable identity field, keyed by id. */
    val targets: Map<AutofillId, IdentityTarget>,
    /**
     * The fields worth offering as save-optional.
     *
     * Nothing is required. An identity form has no single field whose
     * absence means the form was not an identity form — that test
     * already happened during classification — so requiring any of them
     * would suppress the save prompt on a page that legitimately asked
     * for nothing more than a name. Matches Bitwarden's
     * `AutofillPartition.Identity`, which requires no field either.
     */
    val optionalIds: List<AutofillId>,
    /** Web domain of the selected form ("" for native apps). */
    val domain: String = "",
    /** Text-entry ids outside the selected form; declared unfillable. */
    val ignoredIds: List<AutofillId> = emptyList(),
) {
    val fillableIds: List<AutofillId> get() = targets.keys.toList()
}
