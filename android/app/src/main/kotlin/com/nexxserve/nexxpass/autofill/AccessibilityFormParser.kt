package com.nexxserve.nexxpass.autofill

/**
 * One node of a window's accessibility tree, flattened to the handful of
 * properties the field parsers actually read.
 *
 * This exists so [AccessibilityFormParser] can be unit-tested on the JVM. An
 * `AccessibilityNodeInfo` is a live handle into another process: it is
 * invalidated after the event that produced it, and reading a stale one is
 * undefined. Copying the values out during the event and walking a plain tree
 * afterwards is both testable and the only safe way to decide *later*, when the
 * user picks a record, which node to write to.
 */
data class AccessibilityNodeSnapshot(
    val isEditable: Boolean = false,
    val className: String? = null,
    val inputType: Int = 0,
    val autofillHints: Array<String>? = null,
    val idEntry: String? = null,
    val hint: String? = null,
    val contentDescription: String? = null,
    val htmlType: String? = null,
    val htmlName: String? = null,
    val htmlId: String? = null,
    val htmlAutocomplete: String? = null,
    val htmlLabel: String? = null,
    val children: List<AccessibilityNodeSnapshot> = emptyList(),
) {
    /**
     * Depth-first walk, parents before children.
     *
     * An explicit stack rather than a recursive generator: the walk runs on
     * every window change for a service that is always on, so a hostile or
     * merely deep tree must not be able to grow the call stack.
     */
    fun walk(): Sequence<Pair<List<Int>, AccessibilityNodeSnapshot>> = sequence {
        val pending = ArrayDeque<Pair<List<Int>, AccessibilityNodeSnapshot>>()
        pending.addLast(emptyList<Int>() to this@AccessibilityNodeSnapshot)
        while (pending.isNotEmpty()) {
            val (path, node) = pending.removeLast()
            if (path.size > MAX_DEPTH) continue
            yield(path to node)
            // Reversed so the leftmost child is visited first.
            for (i in node.children.indices.reversed()) {
                pending.addLast(path + i to node.children[i])
            }
        }
    }

    private companion object {
        /**
         * A login or card form is never more than a few levels deep, and an
         * unbounded walk over a hostile tree is a denial-of-service risk in a
         * service that runs continuously in the background.
         */
        const val MAX_DEPTH = 24
    }
}

/**
 * Decides whether a window holds a form NexxPass can fill through the
 * accessibility tree, and which fields it has.
 *
 * The classification itself is not reimplemented: [LoginFormParser.classify]
 * and [CardFieldClassifier.classify] already encode the heuristics, and
 * reusing them is what keeps the accessibility path and the autofill path from
 * disagreeing about what counts as a password field. Only the traversal and the
 * grouping are new here.
 */
object AccessibilityFormParser {

    /**
     * Returns the form in [root], or null when the window has none.
     *
     * A card form wins over a login form, matching the autofill service: a
     * checkout screen usually contains both, and offering logins on the payment
     * half of it is never what the user wants.
     */
    fun parse(
        root: AccessibilityNodeSnapshot?,
        packageName: String,
    ): AccessibilityForm? {
        if (root == null) return null
        val editable = root.walk()
            .filter { (_, node) -> node.isEditable }
            .toList()
        if (editable.isEmpty()) return null

        val card = cardFields(editable)
        // A card needs a number: a lone "expiry" field is not a payment form,
        // and the number is the one field the vault can always match on.
        if (card.any { it.first == AccessibilityForm.Role.CARD_NUMBER }) {
            return AccessibilityForm(
                packageName = packageName,
                formKind = "card",
                fields = card.map { (role, node) ->
                    val path = editable.first { it.second === node }.first
                    AccessibilityForm.Field(
                        index = editable.indexOfFirst { it.second === node },
                        role = role,
                        fingerprint = AccessibilityForm.Fingerprint(
                            path = path,
                            idEntry = node.idEntry,
                            hint = node.hint,
                        ),
                    )
                },
            )
        }

        val password = editable.firstOrNull { (_, node) ->
            LoginFormParser.classify(snapshotOf(node)) == LoginFormParser.Role.PASSWORD
        } ?: return null
        val username = editable.firstOrNull { (_, node) ->
            when (LoginFormParser.classify(snapshotOf(node))) {
                LoginFormParser.Role.USERNAME,
                LoginFormParser.Role.EMAIL,
                -> true

                else -> false
            }
        }
        val fields = buildList {
            username?.let { (path, node) ->
                add(
                    AccessibilityForm.Field(
                        index = editable.indexOfFirst { it.second === node },
                        role = AccessibilityForm.Role.USERNAME,
                        fingerprint = AccessibilityForm.Fingerprint(
                            path = path,
                            idEntry = node.idEntry,
                            hint = node.hint,
                        ),
                    )
                )
            }
            val (path, node) = password
            add(
                AccessibilityForm.Field(
                    index = editable.indexOfFirst { it.second === node },
                    role = AccessibilityForm.Role.PASSWORD,
                    fingerprint = AccessibilityForm.Fingerprint(
                        path = path,
                        idEntry = node.idEntry,
                        hint = node.hint,
                    ),
                )
            )
        }
        return AccessibilityForm(packageName = packageName, formKind = "login", fields = fields)
    }

    /**
     * A card field's role, or null when the node is not part of a card form.
     *
     * Each node is classified once as a login field and once as a card field:
     * an expiry field is a card field and also just "text" as far as a login is
     * concerned, so a single pass would either miss cards or invent logins.
     */
    private fun cardFields(
        editable: List<Pair<List<Int>, AccessibilityNodeSnapshot>>,
    ): List<Pair<AccessibilityForm.Role, AccessibilityNodeSnapshot>> =
        editable.mapNotNull { (_, node) ->
            // A node that is already claimed as a login password is not a card
            // field, however its hints read.
            if (LoginFormParser.classify(snapshotOf(node)) == LoginFormParser.Role.PASSWORD) {
                return@mapNotNull null
            }
            val role = when (
                CardFieldClassifier.classify(
                    autofillHints = node.autofillHints,
                    idEntry = node.idEntry,
                    hint = node.hint,
                    htmlType = node.htmlType,
                    htmlName = node.htmlName,
                    htmlId = node.htmlId,
                    htmlAutocomplete = node.htmlAutocomplete,
                    htmlLabel = node.htmlLabel,
                )
            ) {
                CardFieldClassifier.CardRole.NUMBER -> AccessibilityForm.Role.CARD_NUMBER
                CardFieldClassifier.CardRole.CARDHOLDER -> AccessibilityForm.Role.CARDHOLDER
                CardFieldClassifier.CardRole.EXPIRY_DATE -> AccessibilityForm.Role.EXPIRY_DATE
                CardFieldClassifier.CardRole.EXPIRY_MONTH -> AccessibilityForm.Role.EXPIRY_MONTH
                CardFieldClassifier.CardRole.EXPIRY_YEAR -> AccessibilityForm.Role.EXPIRY_YEAR
                CardFieldClassifier.CardRole.CODE -> AccessibilityForm.Role.CARD_CODE
                // BRAND and IGNORE both mean "not a field worth filling".
                else -> null
            }
            role?.let { it to node }
        }

    private fun snapshotOf(node: AccessibilityNodeSnapshot) =
        LoginFormParser.FieldSnapshot(
            key = node.idEntry.orEmpty(),
            inputType = node.inputType,
            autofillHints = node.autofillHints,
            idEntry = node.idEntry,
            hint = node.hint,
            contentDescription = node.contentDescription,
            htmlType = node.htmlType,
            htmlName = node.htmlName,
            htmlId = node.htmlId,
            htmlAutocomplete = node.htmlAutocomplete,
        )
}
