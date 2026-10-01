package com.nexxserve.nexxpass.autofill

import com.nexxserve.nexxpass.autofill.IdentityFieldClassifier.IdentityRole
import com.nexxserve.nexxpass.autofill.LoginFormParser.FieldSnapshot

/**
 * Identity form detection: name, address, phone, and government identifiers.
 *
 * Free of `android.*` so it unit-tests on the JVM.
 *
 * ## The three rules that do the real work
 *
 *  1. **An identity form needs at least two fields.** One field is never
 *     enough: a lone "Full name" box is a newsletter signup, a delivery
 *     instruction or a comment field. Bitwarden has no such test — it trusts
 *     whatever is focused — but Bitwarden also ships identity autofill behind
 *     a disabled feature flag, so the risk has never been paid. Two
 *     independent identity fields is the point at which "this form is asking
 *     about a person" stops being a guess.
 *
 *  2. **The form is anchored on a *strong* field.** Email, name, street
 *     address, locality and postal code are specific to a person; phone and
 *     company are not (every footer has both). Grouping uses only the strong
 *     ones, so a page whose only identity signals are a phone field does not
 *     anchor a form and is left alone.
 *
 *  3. **Only one form is filled, ever.** A checkout routinely shows a billing
 *     address and a shipping address side by side. Filling both with one
 *     saved record would silently rewrite the user's delivery address, so
 *     fields are grouped by their nearest common container exactly as
 *     [LoginFormParser.selectForm] and [CardFormParser.selectForm] do.
 */
internal object IdentityFormParser {

    /**
     * Roles strong enough to anchor a form.
     *
     * Excluded on purpose: phone, company, region and country. Each is a
     * real personal detail but each is also on every site footer, currency
     * selector and "call us" block, so none of them can say "this form is
     * asking about a person" on its own. [IdentityRole.FULL_ADDRESS] *is*
     * included: a multi-line address box is unambiguous, and a form holding
     * only that plus a city is still an address form.
     */
    private val ANCHOR_ROLES = setOf(
        IdentityRole.EMAIL,
        IdentityRole.FULL_NAME,
        IdentityRole.GIVEN_NAME,
        IdentityRole.FAMILY_NAME,
        IdentityRole.FULL_ADDRESS,
        IdentityRole.STREET_ADDRESS,
        IdentityRole.LOCALITY,
        IdentityRole.POSTAL_CODE,
    )

    /** Roles that are too generic to be saved, however they are labelled. */
    private val NEVER_SAVED = setOf(
        IdentityRole.PREFIX,
        IdentityRole.MIDDLE_NAME,
        IdentityRole.EXTENDED_ADDRESS,
    )

    data class IdentitySelection(
        val emailKeys: List<String> = emptyList(),
        val prefixKeys: List<String> = emptyList(),
        val fullNameKeys: List<String> = emptyList(),
        val givenNameKeys: List<String> = emptyList(),
        val middleNameKeys: List<String> = emptyList(),
        val familyNameKeys: List<String> = emptyList(),
        val streetAddressKeys: List<String> = emptyList(),
        val extendedAddressKeys: List<String> = emptyList(),
        val fullAddressKeys: List<String> = emptyList(),
        val localityKeys: List<String> = emptyList(),
        val regionKeys: List<String> = emptyList(),
        val countryKeys: List<String> = emptyList(),
        val postalCodeKeys: List<String> = emptyList(),
        val phoneKeys: List<String> = emptyList(),
        val companyKeys: List<String> = emptyList(),
        val ssnKeys: List<String> = emptyList(),
        val passportKeys: List<String> = emptyList(),
        val licenseKeys: List<String> = emptyList(),
        /**
         * Every key in the selected container, including fields the classifier
         * ignored. Anything left out must not be filled.
         */
        val selectedKeys: List<String> = emptyList(),
    ) {
        /** Every role this selection writes to, in classification order. */
        val targets: List<Pair<IdentityRole, List<String>>>
            get() = listOf(
                IdentityRole.EMAIL to emailKeys,
                IdentityRole.PREFIX to prefixKeys,
                IdentityRole.FULL_NAME to fullNameKeys,
                IdentityRole.GIVEN_NAME to givenNameKeys,
                IdentityRole.MIDDLE_NAME to middleNameKeys,
                IdentityRole.FAMILY_NAME to familyNameKeys,
                IdentityRole.STREET_ADDRESS to streetAddressKeys,
                IdentityRole.EXTENDED_ADDRESS to extendedAddressKeys,
                IdentityRole.FULL_ADDRESS to fullAddressKeys,
                IdentityRole.LOCALITY to localityKeys,
                IdentityRole.REGION to regionKeys,
                IdentityRole.COUNTRY to countryKeys,
                IdentityRole.POSTAL_CODE to postalCodeKeys,
                IdentityRole.PHONE to phoneKeys,
                IdentityRole.COMPANY to companyKeys,
                IdentityRole.SSN to ssnKeys,
                IdentityRole.PASSPORT to passportKeys,
                IdentityRole.LICENSE to licenseKeys,
            )

        val isFillable: Boolean
            get() = targets.any { it.second.isNotEmpty() }

        /**
         * The keys worth offering as save-required.
         *
         * [NEVER_SAVED] is excluded: a "Mr/Mx" prefix and a middle initial are
         * formatting, and storing them as if they were the user's name makes
         * the record worse every time it is edited.
         */
        val savableTargets: List<Pair<IdentityRole, List<String>>>
            get() = targets.filter { it.first !in NEVER_SAVED }
    }

    /**
     * Classify one field, using every label a native app or a page can offer.
     *
     * A `TextView` label is folded into the accessible-label slot rather than
     * added as a new signal, so it is weighted exactly like a `contentDescription`
     * and cannot outrank a real `autofillHint` or `autocomplete` token.
     */
    fun classify(field: FieldSnapshot): IdentityRole =
        IdentityFieldClassifier.classify(
            autofillHints = field.autofillHints,
            idEntry = field.idEntry,
            hint = field.hint,
            htmlType = field.htmlType,
            htmlName = field.htmlName,
            htmlId = field.htmlId,
            htmlAutocomplete = field.htmlAutocomplete,
            htmlLabel = field.contentDescription ?: field.visibleLabel,
            inputType = field.inputType,
        )

    /**
     * Selects exactly one identity form, or `null` when the screen is not one.
     *
     * Prefers the focused field's container, exactly as the other two parsers
     * do, so a page holding a billing form and a shipping form fills the one
     * the user is actually in.
     */
    fun selectForm(fields: List<FieldSnapshot>): IdentitySelection? {
        if (fields.isEmpty()) return null
        val anchorKeys = fields
            .filter { classify(it) in ANCHOR_ROLES }
            .map { it.key }
            .toSet()
        val group = FormContainers.selectGroup(fields) { it.key in anchorKeys } ?: return null
        val selection = select(group) ?: return null
        return selection.copy(selectedKeys = group.map { it.key })
    }

    /**
     * Flat selection over one container's fields, or `null` when it is not an
     * identity form.
     *
     * The two-field threshold is applied to *strong* roles only, so a form
     * holding a name plus a phone number still counts — the phone is a real
     * personal detail — while a form holding a name and nothing else does not.
     */
    fun select(fields: List<FieldSnapshot>): IdentitySelection? {
        if (fields.isEmpty()) return null
        val roles = fields.map { classify(it) }
        val strong = roles.count { it in ANCHOR_ROLES }
        if (strong < MIN_STRONG_FIELDS) return null

        fun keys(role: IdentityRole): List<String> =
            fields.indices.filter { roles[it] == role }.map { fields[it].key }

        return IdentitySelection(
            emailKeys = keys(IdentityRole.EMAIL),
            prefixKeys = keys(IdentityRole.PREFIX),
            fullNameKeys = keys(IdentityRole.FULL_NAME),
            givenNameKeys = keys(IdentityRole.GIVEN_NAME),
            middleNameKeys = keys(IdentityRole.MIDDLE_NAME),
            familyNameKeys = keys(IdentityRole.FAMILY_NAME),
            streetAddressKeys = keys(IdentityRole.STREET_ADDRESS),
            extendedAddressKeys = keys(IdentityRole.EXTENDED_ADDRESS),
            fullAddressKeys = keys(IdentityRole.FULL_ADDRESS),
            localityKeys = keys(IdentityRole.LOCALITY),
            regionKeys = keys(IdentityRole.REGION),
            countryKeys = keys(IdentityRole.COUNTRY),
            postalCodeKeys = keys(IdentityRole.POSTAL_CODE),
            phoneKeys = keys(IdentityRole.PHONE),
            companyKeys = keys(IdentityRole.COMPANY),
            ssnKeys = keys(IdentityRole.SSN),
            passportKeys = keys(IdentityRole.PASSPORT),
            licenseKeys = keys(IdentityRole.LICENSE),
            selectedKeys = fields.map { it.key },
        )
    }

    /**
     * How many strong identity fields a form must hold.
     *
     * Two, not one: a single `textPersonName` box is the single most common
     * field on a newsletter, a delivery note and a comment widget, and
     * offering to fill it there is how a password manager becomes a nuisance.
     */
    private const val MIN_STRONG_FIELDS = 2
}
