package com.nexxserve.nexxpass.autofill

/**
 * A form detected through the accessibility tree rather than an
 * `AssistStructure`.
 *
 * An `AutofillService` is handed a `ViewNode` tree by the framework and cannot
 * see anything an app draws itself. Those apps need the accessibility tree
 * instead, which means the fill cannot be expressed as an `AutofillId` +
 * `Dataset` pair: there is no structure for the framework to apply it to. The
 * service therefore remembers where the fields were and writes into them
 * directly once the user has picked a record.
 *
 * Nodes are **not** held. `AccessibilityNodeInfo` instances go stale the moment
 * the event that produced them returns, and writing to a recycled node either
 * fails silently or, worse, lands in a reused view. [Fingerprint] is a stable
 * description of a field's position in the form instead, and
 * [AccessibilityFillApplier] re-walks the tree at fill time to find the node it
 * names.
 */
data class AccessibilityForm(
    /** Package that owns the form, e.g. `com.example.app`. */
    val packageName: String,
    /** `login` or `card`, matching the Rust matcher's `form_kind`. */
    val formKind: String,
    /** Ordered, fingerprinted fields, in the order the parser saw them. */
    val fields: List<Field>,
) {
    /**
     * A single detected field.
     *
     * [index] is the field's ordinal among the form's own fields, which is what
     * actually identifies it: a form can contain two fields with the same id and
     * the same hint, and on a re-walk only the position distinguishes them.
     */
    data class Field(
        val index: Int,
        val role: Role,
        /** Stable description used to re-find this field after a re-walk. */
        val fingerprint: Fingerprint,
    )

    /**
     * How a field is recognised again on a later walk of the tree.
     *
     * [path] is the chain of child indices from the window root, which is the
     * only identifier that survives a node being recycled. [idEntry] and
     * [hint] are recorded as well so a mismatch can be reported instead of
     * writing into the wrong field.
     */
    data class Fingerprint(
        val path: List<Int>,
        val idEntry: String?,
        val hint: String?,
    )

    /**
     * What a field wants filled into it.
     *
     * This is deliberately the same vocabulary the dataset builder uses
     * (`cardNumber`, `cardholderName`, …) so both paths agree on what a value
     * is called.
     */
    enum class Role(val target: String) {
        USERNAME("username"),
        PASSWORD("password"),
        CARD_NUMBER("cardNumber"),
        CARDHOLDER("cardholderName"),
        EXPIRY_DATE("expDate"),
        EXPIRY_MONTH("expMonth"),
        EXPIRY_YEAR("expYear"),
        CARD_CODE("cardCode"),
    }

    fun fieldFor(target: String): Field? = fields.firstOrNull { it.role.target == target }
}
