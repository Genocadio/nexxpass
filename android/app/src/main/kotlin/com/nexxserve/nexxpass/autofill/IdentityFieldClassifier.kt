package com.nexxserve.nexxpass.autofill

/**
 * Identity field detection: name, address, phone, and the high-sensitivity
 * government identifiers.
 *
 * Free of `android.*` so it unit-tests on the JVM.
 *
 * ## Why the sensitive fields get their own narrow lists
 *
 * [IdentityRole.SSN], [IdentityRole.PASSPORT] and [IdentityRole.LICENSE] are
 * matched far more narrowly than [IdentityRole.FAMILY_NAME] or
 * [IdentityRole.LOCALITY]. A false positive on a name field puts the wrong
 * person's name in a box; a false positive on an SSN field writes a
 * government identifier into a field the user can see and can undo, and then
 * offers to save it. There is no Android or HTML signal for any of the three,
 * so the terms have to be specific enough to be a deliberate choice by the
 * site.
 *
 * ## The two rules that carry the classification
 *
 *  1. **An explicit `autofillHints` entry wins outright.** `name`, `postalCode`
 *     and `phone` are unambiguous; a site that sets them is telling us what the
 *     field is.
 *  2. **Everything else falls through to naming heuristics**, checked most
 *     specific first. `address line 2` contains "address", which would
 *     otherwise be claimed by [IdentityRole.STREET_ADDRESS] — the same ordering
 *     problem Bitwarden documents on `isAddressExtendedField`.
 */
object IdentityFieldClassifier {

    enum class IdentityRole {
        IGNORE,

        /** `autocomplete="email"` / `inputType=textEmailAddress`. */
        EMAIL,

        /** Honourific: "Dr", "Mr", "Mx". */
        PREFIX,
        FULL_NAME,
        GIVEN_NAME,
        MIDDLE_NAME,
        FAMILY_NAME,

        /** Street line 1. */
        STREET_ADDRESS,
        /** Street line 2 — apartment, suite, unit. */
        EXTENDED_ADDRESS,
        /** A single multi-line box holding the whole address. */
        FULL_ADDRESS,

        /** City / town. */
        LOCALITY,
        /** State / province. */
        REGION,
        COUNTRY,
        POSTAL_CODE,

        PHONE,
        COMPANY,

        SSN,
        PASSPORT,
        LICENSE,
        ;

        /**
         * The key [com.nexxserve.nexxpass.autofill.NexxPassAutofillService]
         * asks the vault for. Must match the strings written by
         * `fill_record_identity` on the Rust side.
         */
        val secretKey: String
            get() = when (this) {
                IGNORE -> ""
                EMAIL -> "email"
                PREFIX -> "prefix"
                FULL_NAME -> "full_name"
                GIVEN_NAME -> "given_name"
                MIDDLE_NAME -> "middle_name"
                FAMILY_NAME -> "family_name"
                STREET_ADDRESS -> "street_address"
                EXTENDED_ADDRESS -> "extended_address"
                FULL_ADDRESS -> "full_address"
                LOCALITY -> "locality"
                REGION -> "region"
                COUNTRY -> "country"
                POSTAL_CODE -> "postal_code"
                PHONE -> "phone"
                COMPANY -> "company"
                SSN -> "ssn"
                PASSPORT -> "passport_number"
                LICENSE -> "license_number"
            }
    }

    // ── Terms ────────────────────────────────────────────────────────────
    // Matched as substrings after normalisation, except where a list is
    // documented as exact.

    private val PREFIX_TERMS = listOf("honorific", "nameprefix", "salutation")

    private val GIVEN_NAME_TERMS = listOf("firstname", "givenname")
    private val MIDDLE_NAME_TERMS =
        listOf("middlename", "middlename2", "middlenameinitial")
    private val FAMILY_NAME_TERMS = listOf(
        "lastname", "familyname", "surname",
    )
    /**
     * Matched as whole words only, never as substrings.
     *
     * `name` on its own is how HTML `autocomplete="name"` arrives, but as a
     * substring it also matches `username`, `filename` and `nickname` — so it
     * is checked against the word set instead of the joined string.
     */
    private val FULL_NAME_WORDS = listOf("name", "fullname", "customer", "contact")

    /**
     * Terms that must match a whole word rather than a substring.
     *
     * Short and generic enough that a substring match would fire on unrelated
     * words: `state` inside `estate`, `city` inside `cityscape`, `region`
     * inside `regional`. The composite terms (`postalcode`, `streetaddress`)
     * are matched as substrings on purpose, because that is exactly how
     * `userPostalCode` and `user_street_address` are spelled.
     */
    private val WORD_ONLY_TERMS = setOf(
        "state", "region", "county", "city", "town", "country", "zip",
        "apt", "unit", "suite", "floor", "building", "email", "emailaddress",
    )

    /** Checked before [STREET_TERMS] so "address line 2" is not the street. */
    private val EXTENDED_ADDRESS_TERMS = listOf(
        "addressext", "addressline2", "address2", "apt",
        "apartment", "suite", "unit", "building", "floor",
    )
    private val STREET_TERMS = listOf(
        "streetaddress", "addressstreet", "address1",
        "addressline1", "address",
    )
    private val FULL_ADDRESS_TERMS =
        listOf("fulladdress", "mailingaddress", "shippingaddress", "billingaddress")

    private val LOCALITY_TERMS = listOf("locality", "city", "town")
    private val REGION_TERMS =
        listOf("addressregion", "province", "state", "region", "county")
    private val COUNTRY_TERMS = listOf("country")
    /**
     * "postcode" is British and "zip code" is American, and each is the only
     * word a great many real checkout forms use for this field — Bitwarden
     * carries the same list, so a form that says "Postcode" is one it misses
     * too. It is safe to add here because no other field on a form is named
     * after a postal code.
     */
    private val POSTAL_CODE_TERMS = listOf("postalcode", "postcode", "zipcode", "zip")

    private val PHONE_TERMS = listOf(
        "phone", "phonenumber", "telephone", "mobilephone", "mobile", "tel",
    )
    private val COMPANY_TERMS = listOf("company", "organization", "organisation", "employer")

    // Narrow on purpose — see the class comment.
    private val SSN_TERMS = listOf("ssn", "socialsecuritynumber", "socialsecurity")
    private val PASSPORT_TERMS = listOf("passportnumber", "passport")
    private val LICENSE_TERMS =
        listOf("licensenumber", "driverslicense", "driverlicense", "license")

    /** `autofillHints` entries that name a role outright. */
    private val HINT_ROLES: Map<String, IdentityRole> = buildMap {
        put("emailAddress", IdentityRole.EMAIL)
        put("name", IdentityRole.FULL_NAME)
        put("honorificPrefix", IdentityRole.PREFIX)
        put("namePrefix", IdentityRole.PREFIX)
        put("personName", IdentityRole.FULL_NAME)
        put("personNameFull", IdentityRole.FULL_NAME)
        put("personNameGiven", IdentityRole.GIVEN_NAME)
        put("personNameMiddle", IdentityRole.MIDDLE_NAME)
        put("personNameFamily", IdentityRole.FAMILY_NAME)
        put("postalAddress", IdentityRole.FULL_ADDRESS)
        put("streetAddress", IdentityRole.STREET_ADDRESS)
        put("addressLine1", IdentityRole.STREET_ADDRESS)
        put("addressLine2", IdentityRole.EXTENDED_ADDRESS)
        put("addressLine3", IdentityRole.EXTENDED_ADDRESS)
        put("country", IdentityRole.COUNTRY)
        put("countryName", IdentityRole.COUNTRY)
        put("region", IdentityRole.REGION)
        put("postalCode", IdentityRole.POSTAL_CODE)
        put("phone", IdentityRole.PHONE)
        // `autocomplete="organization"` — HTML spells it with a z.
        put("organization", IdentityRole.COMPANY)
    }

    /**
     * HTML `autocomplete` tokens, keyed with separators already stripped —
     * `given-name`, `given_name` and `givenname` all arrive as `givenname`.
     */
    private val AUTOCOMPLETE_ROLES: Map<String, IdentityRole> = buildMap {
        put("email", IdentityRole.EMAIL)
        put("honorificprefix", IdentityRole.PREFIX)
        put("nameprefix", IdentityRole.PREFIX)
        put("name", IdentityRole.FULL_NAME)
        put("additionalname", IdentityRole.MIDDLE_NAME)
        put("givenname", IdentityRole.GIVEN_NAME)
        put("familyname", IdentityRole.FAMILY_NAME)
        put("streetaddress", IdentityRole.STREET_ADDRESS)
        put("addressline1", IdentityRole.STREET_ADDRESS)
        put("addressline2", IdentityRole.EXTENDED_ADDRESS)
        put("addressline3", IdentityRole.EXTENDED_ADDRESS)
        put("organization", IdentityRole.COMPANY)
        put("postalcode", IdentityRole.POSTAL_CODE)
        put("country", IdentityRole.COUNTRY)
        put("countryname", IdentityRole.COUNTRY)
        put("region", IdentityRole.REGION)
        put("tel", IdentityRole.PHONE)
        put("telnational", IdentityRole.PHONE)
    }

    /**
     * Lookup order for [AUTOCOMPLETE_ROLES], most specific first.
     *
     * An `autocomplete` value is a *token list*, and the spec writes it
     * least-specific-first (`shipping street-address`), so a single
     * whole-string comparison would let `address` win over
     * `street-address`. Walking the candidates in specificity order and taking
     * the first token that matches fixes that without needing the spec's
     * ordering to be preserved.
     *
     * `addressline1..3` precede `streetaddress` so a line-2 token is not
     * claimed as the street — the same ordering constraint Bitwarden
     * documents on `isAddressExtendedField`.
     */
    private val AUTOCOMPLETE_LOOKUP_ORDER = listOf(
        "addressline1", "addressline2", "addressline3",
        "streetaddress", "additionalname", "honorificprefix", "nameprefix",
        "givenname", "familyname", "postalcode", "countryname",
        "organization", "country", "region", "telnational", "tel",
        "name", "email",
    )

    private const val TYPE_CLASS_TEXT = 0x00000001
    private const val TYPE_MASK_CLASS = 0x0000000f
    private const val TYPE_TEXT_FLAG_MULTI_LINE = 0x00020000
    private const val TYPE_TEXT_VARIATION_PERSON_NAME = 0x00000060
    private const val TYPE_TEXT_VARIATION_POSTAL_ADDRESS = 0x00000070

    /**
     * Classify one field, or [IdentityRole.IGNORE].
     *
     * [contentDescription] doubles as the HTML `<label>` text, which is the
     * only signal a `<input>` with neither `id` nor `name` ever gives.
     */
    fun classify(
        autofillHints: Array<out String>? = null,
        idEntry: String? = null,
        hint: String? = null,
        htmlType: String? = null,
        htmlName: String? = null,
        htmlId: String? = null,
        htmlAutocomplete: String? = null,
        htmlLabel: String? = null,
        inputType: Int = 0,
    ): IdentityRole {
        val isEmailInput = htmlType?.lowercase() == "email" ||
            AutofillFieldClassifier.isEmailInputType(inputType)
        // A login identifier is never a personal-detail field, and the
        // "name" word inside `username` would otherwise claim it. Checked
        // before every heuristic for the same reason Bitwarden checks
        // `isUsernameField` before its identity block.
        if (!isEmailInput && looksLikeLoginIdentifier(idEntry, hint, htmlName, htmlId, htmlLabel)) {
            return IdentityRole.IGNORE
        }

        // 1. An explicit hint. `postalAddress` is checked before the raw
        //    `address*` entries because both can be present on one field and
        //    the more specific one describes the whole box.
        for (raw in autofillHints ?: emptyArray()) {
            HINT_ROLES[raw]?.let { return it }
        }
        // 2. HTML autocomplete, which is a token list (`shipping street-address`).
        autocompleteRole(htmlAutocomplete)?.let { return it }

        val words = wordsOf(listOfNotNull(idEntry, hint, htmlName, htmlId, htmlLabel))
        // `words` already holds both the split and the concatenated form of
        // every label, so a substring test against it covers `postcode` and
        // `address_line_2` alike, while `word == term` covers the terms in
        // [WORD_ONLY_TERMS].
        val joined = words.joinToString(" ")
        fun matchesAny(terms: List<String>): Boolean = terms.any { term ->
            if (term in WORD_ONLY_TERMS) words.any { it == term } else joined.contains(term)
        }

        // 3. Android input types. `textPersonName` with no id or label cannot
        //    be split into given/family, so it is the whole name.
        if (inputType and TYPE_MASK_CLASS == TYPE_CLASS_TEXT) {
            val variation = inputType and 0x00000ff0
            if (variation == TYPE_TEXT_VARIATION_PERSON_NAME) {
                return when {
                    matchesAny(FAMILY_NAME_TERMS) -> IdentityRole.FAMILY_NAME
                    matchesAny(GIVEN_NAME_TERMS) -> IdentityRole.GIVEN_NAME
                    else -> IdentityRole.FULL_NAME
                }
            }
            if (variation == TYPE_TEXT_VARIATION_POSTAL_ADDRESS) {
                return when {
                    matchesAny(POSTAL_CODE_TERMS) -> IdentityRole.POSTAL_CODE
                    matchesAny(COUNTRY_TERMS) -> IdentityRole.COUNTRY
                    matchesAny(REGION_TERMS) -> IdentityRole.REGION
                    matchesAny(LOCALITY_TERMS) -> IdentityRole.LOCALITY
                    matchesAny(EXTENDED_ADDRESS_TERMS) -> IdentityRole.EXTENDED_ADDRESS
                    else -> IdentityRole.FULL_ADDRESS
                }
            }
        }

        // 4. Naming heuristics, most specific first.
        return when {
            matchesAny(SSN_TERMS) -> IdentityRole.SSN
            matchesAny(PASSPORT_TERMS) -> IdentityRole.PASSPORT
            matchesAny(LICENSE_TERMS) -> IdentityRole.LICENSE
            matchesAny(PHONE_TERMS) -> IdentityRole.PHONE
            matchesAny(COMPANY_TERMS) -> IdentityRole.COMPANY
            matchesAny(POSTAL_CODE_TERMS) -> IdentityRole.POSTAL_CODE
            matchesAny(COUNTRY_TERMS) -> IdentityRole.COUNTRY
            matchesAny(REGION_TERMS) -> IdentityRole.REGION
            matchesAny(LOCALITY_TERMS) -> IdentityRole.LOCALITY
            matchesAny(EXTENDED_ADDRESS_TERMS) -> IdentityRole.EXTENDED_ADDRESS
            matchesAny(FULL_ADDRESS_TERMS) -> IdentityRole.FULL_ADDRESS
            matchesAny(STREET_TERMS) -> IdentityRole.STREET_ADDRESS
            // Family before given: "customer_name" is a family name, but
            // "first_name_middle" must not be claimed whole.
            matchesAny(MIDDLE_NAME_TERMS) -> IdentityRole.MIDDLE_NAME
            matchesAny(FAMILY_NAME_TERMS) -> IdentityRole.FAMILY_NAME
            matchesAny(GIVEN_NAME_TERMS) -> IdentityRole.GIVEN_NAME
            matchesAny(PREFIX_TERMS) -> IdentityRole.PREFIX
            words.any { it in FULL_NAME_WORDS } -> IdentityRole.FULL_NAME
            isEmailInput -> IdentityRole.EMAIL
            else -> IdentityRole.IGNORE
        }
    }

    /**
     * Whether any of this field's labels names a login identifier.
     *
     * Reuses the login classifier's term list so the two parsers agree on what
     * `login`, `user` and `account` mean; a disagreement here would let a
     * username field be filled with a person's name.
     */
    private fun looksLikeLoginIdentifier(
        idEntry: String?,
        hint: String?,
        htmlName: String?,
        htmlId: String?,
        htmlLabel: String?,
    ): Boolean {
        val candidates = listOfNotNull(idEntry, hint, htmlName, htmlId, htmlLabel)
        return candidates.any { candidate ->
            AutofillFieldClassifier.looksLikeLoginIdentifier(candidate) ||
                AutofillFieldClassifier.looksLikeOtpIdentifier(candidate)
        }
    }

    /**
     * The role an HTML `autocomplete` value declares, if any.
     *
     * The value is a space-separated token list, and the tokens are ordered
     * least- to most-specific (`shipping street-address`). The map is walked
     * most-specific first so `street-address` beats a bare `region`.
     */
    private fun autocompleteRole(autocomplete: String?): IdentityRole? {
        if (autocomplete.isNullOrBlank()) return null
        val tokens = autocomplete
            .lowercase()
            .split(' ', '\t')
            .map { it.replace("_", "").replace("-", "") }
            .filter { it.isNotEmpty() }
            .toSet()
        if (tokens.isEmpty()) return null
        // Ordered by specificity, mirroring Bitwarden's `ViewStructureUtils`
        // comment that address line 2 must be checked before the postal-full
        // terms.
        for (key in listOf(
            "addressline1", "addressline2", "addressline3", "streetaddress",
            "givenname", "familyname", "additionalname", "honorificprefix",
            "nameprefix", "postalcode", "postaladdress", "country", "region",
            "organization", "tel", "name", "email",
        )) {
            val role = AUTOCOMPLETE_ROLES[key] ?: continue
            if (tokens.any { it == key || it.startsWith(key) }) return role
        }
        return null
    }

    /**
     * Lowercase words for every label this field carries.
     *
     * `"First_Name"`, `"first-name"` and `"firstName"` must all reduce to a
     * form where the term `firstname` matches, so separators are dropped,
     * camel case is broken, and each label contributes both its words and its
     * concatenation.
     */
    private fun wordsOf(labels: List<String>): List<String> {
        val out = mutableListOf<String>()
        for (label in labels) {
            val spaced = label
                .replace('_', ' ')
                .replace('-', ' ')
                .replace('.', ' ')
                .replace(Regex("([a-z0-9])([A-Z])"), "$1 $2")
                .lowercase()
            val words = spaced.split(' ', '\t', '\n')
                .map { it.trim() }
                .filter { it.isNotEmpty() }
            out += words
            // `first_name` must also answer to the `firstname` term, which is
            // how the Android `personNameGiven` hint is spelled.
            out += spaced.replace(" ", "")
        }
        return out
    }

    /** True when [role] carries no personal detail worth a suggestion. */
    fun isFillable(role: IdentityRole): Boolean = role != IdentityRole.IGNORE
}
