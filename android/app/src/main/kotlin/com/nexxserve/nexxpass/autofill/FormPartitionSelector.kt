package com.nexxserve.nexxpass.autofill

/**
 * Picks which kind of record a screen may be offered.
 *
 * ## Why this exists
 *
 * A checkout page is not one form. It holds a payment form, a shipping address
 * and often a sign-in box, all at once, and the user is working in exactly one
 * of them at a time. Choosing by *kind priority* — card, then login, then
 * identity — decides that page's kind once, from the tree, and gets it wrong
 * whenever the user's attention is somewhere else: focus the "Street address"
 * box and a card number ten fields away still wins, so the address the user is
 * typing is declared unfillable.
 *
 * Bitwarden avoids this by building every partition and then selecting on the
 * **focused** field, so the answer follows the user's attention as it moves
 * across the page. This is that selection, extracted so it can be tested
 * without an `AssistStructure`.
 *
 * ## The rule
 *
 * Three signals, in order:
 *
 *  1. **Focus**, when the focused field is one this partition would write to.
 *     This is the user's statement of intent and it outranks everything.
 *  2. **Anchor strength**, for a screen where nothing is focused yet — on
 *     first paint, or when focus sits on a field no partition claims.
 *  3. **Tree order**, so the same screen always resolves the same way.
 *
 * ## Why focus is gated on being a target
 *
 * Focus alone is not enough. Focusing a "Leave a comment" box next to a login
 * form must not make the login partition lose to an address block three fields
 * down: the focused field is not a credential field, so no partition claims
 * it, so focus contributes nothing and the anchor comparison decides — which is
 * what keeps the suggestion on the login form the user is actually looking at.
 *
 * Free of `android.*` so it unit-tests on the JVM.
 */
internal object FormPartitionSelector {

    enum class Kind { LOGIN, CARD, IDENTITY }

    /**
     * One partition that the screen could plausibly be offered as.
     *
     * @property kind what the partition is.
     * @property fillableKeys the fields this partition would write to.
     * @property decisiveKeys fields that only ever appear on this kind of
     *   form, and are empty for a kind that has none. A password is decisive
     *   for a login and a card number for a card, but a name is decisive for
     *   nothing — the same "Full name" box opens an identity form, a billing
     *   form and a newsletter signup, so identity has no decisive field and
     *   scores on size alone. That asymmetry is the point: it is why a two
     *   field newsletter box cannot out-score a real login form.
     * @property order the partition's position in the field list, used only to
     *   break a tie so one screen never resolves two ways.
     */
    data class Candidate(
        val kind: Kind,
        val fillableKeys: List<String>,
        val decisiveKeys: List<String> = emptyList(),
        val order: Int = 0,
    )

    /**
     * A focused field is worth this much, and more than every other signal
     * combined — no amount of anchor strength on a different field should
     * outvote the box the user is actually in.
     */
    private const val FOCUS_BONUS = 100

    /**
     * A password or a card number is worth this much each.
     *
     * Deliberately more than [MAX_FIELD_SCORE] × [FIELD_WEIGHT], the largest
     * score size alone can produce. A login or a payment form must therefore
     * win against *any* number of ordinary fields on a screen where nothing is
     * focused, which is what keeps a two-field footer newsletter box from
     * displacing the sign-in form above it.
     */
    private const val DECISIVE_ANCHOR_WEIGHT = 25

    /**
     * Weight of one ordinary field of a partition.
     *
     * Only identity scores on this, and it means "this form is longer", which
     * is the honest reading of a bare address block with nothing focused.
     */
    private const val FIELD_WEIGHT = 1

    /** Ceiling on the completeness term, so a huge form cannot drown focus. */
    private const val MAX_FIELD_SCORE = 20

    /**
     * The kind to offer, or `null` when the screen is not a form at all.
     *
     * @param candidates every partition that parsed successfully.
     * @param focusedKey the key of the focused field, if any.
     */
    fun choose(candidates: List<Candidate>, focusedKey: String?): Kind? {
        if (candidates.isEmpty()) return null
        var best: Candidate? = null
        var bestScore = Int.MIN_VALUE
        for (candidate in candidates) {
            if (candidate.fillableKeys.isEmpty()) continue
            val score = score(candidate, focusedKey)
            // A tie goes to the candidate that comes first in the field list, so
            // one screen never resolves two ways. Compared on [Candidate.order]
            // rather than the position in [candidates], so the answer does not
            // depend on the order the caller happened to run the parsers in.
            val isBetter = when {
                best == null -> true
                score != bestScore -> score > bestScore
                else -> candidate.order < best.order
            }
            if (isBetter) {
                bestScore = score
                best = candidate
            }
        }
        return best?.kind
    }

    private fun score(candidate: Candidate, focusedKey: String?): Int {
        val focusedBonus =
            if (focusedKey != null && focusedKey in candidate.fillableKeys) FOCUS_BONUS else 0
        val fillable = candidate.fillableKeys.toHashSet()
        // A decisive field the partition will not write to is not evidence:
        // scoring it would let a parser claim the weight of a password for a
        // field it then declines to fill.
        val decisive = candidate.decisiveKeys.count { it in fillable }
        val completeness = fillable.size.coerceAtMost(MAX_FIELD_SCORE)
        return focusedBonus + decisive * DECISIVE_ANCHOR_WEIGHT + completeness * FIELD_WEIGHT
    }
}
