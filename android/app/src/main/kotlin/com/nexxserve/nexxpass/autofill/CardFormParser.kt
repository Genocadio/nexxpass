package com.nexxserve.nexxpass.autofill

import com.nexxserve.nexxpass.autofill.LoginFormParser.FieldSnapshot

/**
 * Credit card form detection, mirroring [LoginFormParser]'s structure.
 *
 * Free of `android.*` so it unit-tests on the JVM.
 *
 * ## Two rules that do the real work
 *
 *  1. **A card form needs a card number.** Everything else on a checkout page —
 *     name, address, postcode, "code" — is ambiguous on its own. The number is
 *     the one field that only exists on a card form, so it is both the anchor
 *     for grouping and the *required* save field, matching Bitwarden's
 *     `AutofillPartition.Card`, which requires only the number.
 *
 *  2. **Only one form is filled, ever.** A checkout page routinely holds an
 *     account form, an address form and a payment form at once. Filling all
 *     card-shaped fields on the page would push one saved card into every one
 *     of them, so fields are grouped by their nearest common container exactly
 *     as [LoginFormParser.selectForm] does for logins.
 */
internal object CardFormParser {

    data class CardSelection(
        val numberKeys: List<String>,
        val cardholderKeys: List<String> = emptyList(),
        val expiryDateKeys: List<String> = emptyList(),
        val expiryMonthKeys: List<String> = emptyList(),
        val expiryYearKeys: List<String> = emptyList(),
        val codeKeys: List<String> = emptyList(),
        val brandKeys: List<String> = emptyList(),
        /**
         * Every key in the selected container, including fields the classifier
         * ignored. Anything left out must not be filled.
         */
        val selectedKeys: List<String> = emptyList(),
    ) {
        /** True when the selection has something to write. */
        val isFillable: Boolean
            get() = numberKeys.isNotEmpty() ||
                cardholderKeys.isNotEmpty() ||
                expiryDateKeys.isNotEmpty() ||
                expiryMonthKeys.isNotEmpty() ||
                expiryYearKeys.isNotEmpty() ||
                codeKeys.isNotEmpty()
    }

    /**
     * Classify one field, using every label a native app or a page can offer.
     *
     * The `TextView` label is folded into the accessible-label slot, so a
     * native checkout labelling "Card number" as static text is classified the
     * same as a WebView `<label>`, and neither can outrank an explicit
     * `autofillHint` or `autocomplete` token.
     */
    fun classify(field: FieldSnapshot): CardFieldClassifier.CardRole {
        val byName = CardFieldClassifier.classify(
            autofillHints = field.autofillHints,
            idEntry = field.idEntry,
            hint = field.hint,
            htmlType = field.htmlType,
            htmlName = field.htmlName,
            htmlId = field.htmlId,
            htmlAutocomplete = field.htmlAutocomplete,
            htmlLabel = field.contentDescription ?: field.visibleLabel,
        )
        if (byName != CardFieldClassifier.CardRole.IGNORE) return byName
        // A native month/year picker declares no hint, no id and no name: the
        // only thing that identifies it is the list of values it offers.
        if (field.autofillOptions.isNotEmpty()) {
            return CardFieldClassifier.classifyByOptions(field.autofillOptions)
        }
        return CardFieldClassifier.CardRole.IGNORE
    }

    /**
     * Selects exactly one card form, preferring the focused field's container.
     *
     * Returns `null` when the page has no card number anywhere — the caller
     * then treats the screen as a login screen.
     */
    fun selectForm(fields: List<FieldSnapshot>): CardSelection? {
        if (fields.isEmpty()) return null
        val numberKeys = fields
            .filter { classify(it) == CardFieldClassifier.CardRole.NUMBER }
            .map { it.key }
            .toSet()
        val group = FormContainers.selectGroup(fields) { it.key in numberKeys } ?: return null
        val selection = select(group) ?: return null
        return selection.copy(selectedKeys = group.map { it.key })
    }

    fun select(fields: List<FieldSnapshot>): CardSelection? {
        if (fields.isEmpty()) return null
        val roles = fields.map { classify(it) }

        fun keys(role: CardFieldClassifier.CardRole): List<String> =
            fields.indices.filter { roles[it] == role }.map { fields[it].key }

        val numbers = keys(CardFieldClassifier.CardRole.NUMBER)
        if (numbers.isEmpty()) return null

        return CardSelection(
            numberKeys = numbers,
            cardholderKeys = keys(CardFieldClassifier.CardRole.CARDHOLDER),
            expiryDateKeys = keys(CardFieldClassifier.CardRole.EXPIRY_DATE),
            expiryMonthKeys = keys(CardFieldClassifier.CardRole.EXPIRY_MONTH),
            expiryYearKeys = keys(CardFieldClassifier.CardRole.EXPIRY_YEAR),
            codeKeys = keys(CardFieldClassifier.CardRole.CODE),
            brandKeys = keys(CardFieldClassifier.CardRole.BRAND),
            selectedKeys = fields.map { it.key },
        )
    }
}
