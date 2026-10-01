package com.nexxserve.nexxpass.autofill

import com.nexxserve.nexxpass.autofill.LoginFormParser.FieldSnapshot

/**
 * Decides which container on a screen is "the form the user is in".
 *
 * Shared by all three parsers. Each of them had this logic copy-pasted with
 * only the anchor role differing, which is how they drifted: login grew a
 * focus rule, card and identity did not, and the divergence was invisible
 * because the copies are textually near-identical.
 *
 * ## The rule
 *
 * A form is a container subtree that holds at least one **anchor** — the field
 * that only ever appears on this kind of form (a password, a card number, a
 * strong identity field). A screen can hold several such subtrees; the job here
 * is to pick one, and the answer follows the user's attention:
 *
 *  1. the container holding the **focused** field, when that field is a target
 *     of the kind being parsed;
 *  2. the only container, when there is exactly one;
 *  3. the first in tree order, so a suggestion still appears and one screen
 *     never resolves two ways.
 *
 * ## Why the anchor's *parent* is the group key
 *
 * The framework nests a checkout's fields arbitrarily: a `MaterialCardView`
 * around the address block, a `LinearLayout` per row, sometimes a
 * `WebView` boundary mid-form. Keying a group on the anchor's own path splits
 * one visual form in two — the anchor lands in one group and its own siblings,
 * which sit beside rather than below it, fall out of the selection and are
 * never filled. That is a real bug on a native checkout, where "Card number",
 * "Expiry" and "CVC" are three sibling rows under one container.
 *
 * Keying on the anchor's **parent** puts the anchor and its siblings in one
 * group, while a neighbouring block with its own anchor keeps a different key
 * and is still left alone. Two address forms side by side stay two groups,
 * which is the property that stops one saved record from rewriting the user's
 * delivery address.
 *
 * Free of `android.*` so it unit-tests on the JVM.
 */
internal object FormContainers {

    /**
     * The fields of the one form to fill, or `null` when the screen holds none
     * of this kind.
     *
     * @param fields every field on the screen, in tree order.
     * @param isTarget whether a field is a writable target of the kind being
     *   parsed. Only a target's focus counts, so a "remember me" checkbox or a
     *   comment box cannot claim a form it is not part of.
     */
    fun selectGroup(
        fields: List<FieldSnapshot>,
        isTarget: (FieldSnapshot) -> Boolean,
    ): List<FieldSnapshot>? {
        if (fields.isEmpty()) return null
        if (fields.all { it.path.isEmpty() }) {
            // No tree to group by: the caller treats the screen as one form.
            return fields
        }

        val anchors = fields.filter(isTarget)
        if (anchors.isEmpty()) return null

        val anchorParents = anchors.map { it.path.dropLast(1) }
        if (anchorParents.any { it.isEmpty() }) {
            // An anchor sits directly under the window root, so there is no
            // container to split on and the screen is one form.
            return fields
        }

        // One group per distinct anchor parent, each holding every field
        // beneath it — the anchor, its siblings, and any deeper row.
        val groups = anchorParents.distinct().map { parent ->
            parent to fields.filter { field -> belongsTo(field.path, parent) }
        }.filter { (_, members) -> members.isNotEmpty() }
        if (groups.isEmpty()) return null

        val focused = fields.firstOrNull { it.isFocused && isTarget(it) }
        if (focused != null) {
            val owned = groups.firstOrNull { (_, members) -> members.any { it.key == focused.key } }
            if (owned != null) return owned.second
        }

        // Focus is elsewhere on the screen, or on a field this kind does not
        // claim. Filling the sole group is safe; with several, the first in
        // tree order keeps the answer deterministic.
        return groups.first().second
    }

    /**
     * Whether [path] lies inside the container at [parent], counting the
     * container's direct children as inside it.
     *
     * A field's own path is its parent plus its child index, so an anchor
     * sitting *in* [parent] has a path that starts with it. The `dropLast`
     * fallback covers the sibling case, where a row sits beside the anchor
     * rather than below it.
     */
    private fun belongsTo(path: List<Int>, parent: List<Int>): Boolean {
        if (path.size < parent.size) return false
        if (path.size == parent.size) return path == parent
        if (path.subList(0, parent.size) == parent) return true
        // Sibling of the anchor: same parent, different child index.
        return path.size == parent.size + 1 && path.dropLast(1) == parent
    }
}
