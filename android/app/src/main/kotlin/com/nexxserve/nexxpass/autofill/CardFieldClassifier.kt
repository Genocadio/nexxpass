package com.nexxserve.nexxpass.autofill

/**
 * Decides which fields of a form belong to a credit card.
 *
 * Free of `android.*` so it unit-tests on the JVM.
 *
 * ## Why the card vocabulary is as narrow as it is
 *
 * A payment form and a login form share almost no vocabulary, but a payment
 * form shares a lot with *everything else on a checkout page*: a "name" input
 * is a cardholder on one form and a shipping recipient on the next, and a
 * "code" input is a CVV on one and a discount or gift-code box on the next.
 * Every rule here therefore requires an explicit **card** token (`card`, `cc`,
 * `credit card`) *and* a role token (`number`, `expiry`, …) — never one alone.
 *
 * That is stricter than matching either token on its own, and deliberately so:
 * the cost of guessing wrong is writing a card number into a discount box.
 * Fields that match nothing stay unfilled rather than being guessed at.
 */
object CardFieldClassifier {

    /**
     * The role a field plays within a card form.
     *
     * Public because [NexxPassAutofillService.CardTarget] names it, and that
     * type crosses into the search activity.
     */
    enum class CardRole {
        /** Not part of a card form. */
        IGNORE,

        /** The PAN — 12–19 digits. */
        NUMBER,

        /** The name printed on the card. */
        CARDHOLDER,

        /** A combined `MM/YY` field. */
        EXPIRY_DATE,

        /** A month-only field, usually a spinner. */
        EXPIRY_MONTH,

        /** A year-only field, usually a spinner. */
        EXPIRY_YEAR,

        /** CVV / CVC / CID. */
        CODE,

        /** The card network (Visa, Mastercard, …). */
        BRAND,
    }

    // Regexes are applied to the *raw* id/hint/HTML attribute. A leading
    // `credit card` / `cc` is optional, a role word is required.
    private val CARDHOLDER_PATTERNS = listOf(
        Regex("""\b(?i)(?:credit[\s_-])?(?:cc|card)[\s_-](?:name|cardholder).*\b"""),
        Regex("""\b(?i)name[\s_-]on[\s_-]card\b"""),
    )

    private val NUMBER_PATTERNS = listOf(
        Regex("""\b(?i)(?:credit[\s_-])?(?:cc|card)[\s_-](?:number|no|num)\b"""),
    )

    private val EXPIRY_MONTH_PATTERNS = listOf(
        Regex("""\b(?i)(?:credit[\s_-])?(?:(?:cc|card)[\s_-])?(?:exp|expiration|expiry)[\s_-]month\b"""),
    )

    private val EXPIRY_YEAR_PATTERNS = listOf(
        Regex("""\b(?i)(?:credit[\s_-])?(?:(?:cc|card)[\s_-])?(?:exp|expiration|expiry)[\s_-]year\b"""),
    )

    private val EXPIRY_DATE_PATTERNS = listOf(
        Regex("""\b(?i)(?:credit[\s_-])?(?:(?:cc|card)[\s_-])?(?:exp|expiration|expiry)[\s_-]date\b"""),
        // A combined expiry field is very often labelled by its format rather
        // than by its purpose — "MM/YY", "MM/YYYY", "MM-YY". Nothing else
        // matches those, and without this a single-field expiry form is filled
        // with nothing at all.
        Regex("""(?i)\bmm\s*[/\-]\s*yy(?:yy)?\b"""),
    )

    private val CODE_PATTERNS = listOf(
        Regex("""\b(?i)(?:credit[\s_-])?(?:cc|card[\s_-])?(cvc|cvv|cid|csc|security[\s_-]code)2?\b"""),
        Regex("""\b(?i)(?:credit[\s_-])?(?:cc|card)(?:[\s_-](?:verification|security))?([\s_-]code)\b"""),
    )

    private val BRAND_TOKENS = listOf(
        "cctype", "creditcardtype", "cardtype", "cardbrand", "creditcardbrand", "ccbrand",
    )

    /** Android `autofillHints` that name a card field unambiguously. */
    private val CARD_HINTS = listOf(
        "creditcardnumber", "creditcardsafecode", "creditcardexpirationdate",
        "creditcardexpirationmonth", "creditcardexpirationyear",
    )

    /** HTML `autocomplete` tokens, which are the only fully reliable signal. */
    private val AUTOCOMPLETE_NUMBER = listOf("cc-number")
    private val AUTOCOMPLETE_NAME = listOf("cc-name")
    private val AUTOCOMPLETE_EXPIRY = listOf("cc-exp")
    private val AUTOCOMPLETE_MONTH = listOf("cc-exp-month")
    private val AUTOCOMPLETE_YEAR = listOf("cc-exp-year")
    private val AUTOCOMPLETE_CODE = listOf("cc-csc")

    private fun matchesAny(patterns: List<Regex>, value: String?): Boolean {
        if (value.isNullOrBlank()) return false
        // The patterns are written with an explicit separator (`card number`),
        // which is how a form labels a field in words. An Android view id or a
        // framework-generated attribute name carries the same words in
        // camelCase (`cardNumber`) instead, so camel humps become separators
        // before matching. Without this, `cardNumber` — the single most common
        // shape for a card field in a native view — would match nothing.
        return patterns.any { it.containsMatchIn(value) } ||
            patterns.any { it.containsMatchIn(decompound(value)) }
    }

    /**
     * Turns `cardNumber` and `cardHTTPNumber` into `card Number` / `card H T T P
     * Number` so the word-boundary patterns above can see the words.
     */
    private fun decompound(value: String): String {
        val out = StringBuilder(value.length + 8)
        for ((index, ch) in value.withIndex()) {
            val prev = value.getOrNull(index - 1)
            val next = value.getOrNull(index + 1)
            val prevIsLetterOrDigit = prev != null && (prev.isLowerCase() || prev.isDigit())
            if (index > 0 && ch.isUpperCase() &&
                (prevIsLetterOrDigit || (prev?.isUpperCase() == true && next?.isLowerCase() == true))
            ) {
                out.append(' ')
            }
            out.append(ch)
        }
        return out.toString()
    }

    /**
     * True when an Android hint names a card field.
     *
     * Only the unambiguous `View.AUTOFILL_HINT_CREDIT_CARD_*` hints count. A
     * hint like `creditCardNumber` is a *promise* by the app, unlike a raw
     * `idEntry`, so it is trusted without requiring a second token.
     */
    fun hintsLookLikeCard(hints: Array<out String>?): Boolean = hints
        ?.any { hint ->
            val n = normalise(hint)
            CARD_HINTS.any { n.contains(it) }
        } == true

    private fun normalise(value: String): String = value.lowercase().filter { it.isLetterOrDigit() }

    private fun autocompleteDeclares(token: String, autocomplete: String?): Boolean {
        if (autocomplete.isNullOrBlank()) return false
        val raw = autocomplete.lowercase()
        return token in raw.split(' ', '\t', '\n')
    }

    /**
     * Classify one field's role in a card form.
     *
     * Order matters. The explicit `autocomplete` tokens are checked first
     * because they are the only signal the site author wrote on purpose; the
     * Android hint next; the raw id/hint/HTML name last, and only when it
     * carries both a card token and a role token.
     */
    fun classify(
        autofillHints: Array<out String>?,
        idEntry: String?,
        hint: String?,
        htmlType: String?,
        htmlName: String?,
        htmlId: String?,
        htmlAutocomplete: String?,
        htmlLabel: String? = null,
    ): CardRole {
        // ── 1. HTML autocomplete: the one deliberate, standard signal ──────
        if (autocompleteDeclaresAny(htmlAutocomplete, AUTOCOMPLETE_NAME)) return CardRole.CARDHOLDER
        if (autocompleteDeclaresAny(htmlAutocomplete, AUTOCOMPLETE_MONTH)) return CardRole.EXPIRY_MONTH
        if (autocompleteDeclaresAny(htmlAutocomplete, AUTOCOMPLETE_YEAR)) return CardRole.EXPIRY_YEAR
        if (autocompleteDeclaresAny(htmlAutocomplete, AUTOCOMPLETE_EXPIRY)) return CardRole.EXPIRY_DATE
        if (autocompleteDeclaresAny(htmlAutocomplete, AUTOCOMPLETE_CODE)) return CardRole.CODE
        if (autocompleteDeclaresAny(htmlAutocomplete, AUTOCOMPLETE_NUMBER)) return CardRole.NUMBER

        // ── 2. Android autofillHints: an app-level promise ─────────────────
        if (hintsLookLikeCard(autofillHints)) {
            val joined = autofillHints.orEmpty()
                .joinToString(" ") { normalise(it) }
            return when {
                joined.contains("expirationmonth") -> CardRole.EXPIRY_MONTH
                joined.contains("expirationyear") -> CardRole.EXPIRY_YEAR
                joined.contains("expirationdate") -> CardRole.EXPIRY_DATE
                joined.contains("safecode") -> CardRole.CODE
                joined.contains("number") -> CardRole.NUMBER
                else -> CardRole.IGNORE
            }
        }

        // ── 3. Raw id / hint / HTML attributes ─────────────────────────────
        val candidates = listOfNotNull(idEntry, hint, htmlId, htmlName, htmlLabel)

        for (value in candidates) {
            if (matchesAny(CARDHOLDER_PATTERNS, value)) return CardRole.CARDHOLDER
        }
        for (value in candidates) {
            if (matchesAny(NUMBER_PATTERNS, value)) return CardRole.NUMBER
        }
        // A combined expiry field is checked before month and year so
        // `card_exp_date` is not read as a month by the looser month pattern.
        for (value in candidates) {
            if (matchesAny(EXPIRY_DATE_PATTERNS, value)) return CardRole.EXPIRY_DATE
        }
        for (value in candidates) {
            if (matchesAny(EXPIRY_MONTH_PATTERNS, value)) return CardRole.EXPIRY_MONTH
        }
        for (value in candidates) {
            if (matchesAny(EXPIRY_YEAR_PATTERNS, value)) return CardRole.EXPIRY_YEAR
        }
        for (value in candidates) {
            if (matchesAny(CODE_PATTERNS, value)) return CardRole.CODE
        }
        for (value in candidates) {
            val compact = normalise(value)
            if (BRAND_TOKENS.any { compact.contains(it) }) return CardRole.BRAND
        }

        // A bare `type="number"` is not a card number — it is a quantity, a
        // phone number, a postcode or a gift-card amount.
        if (htmlType?.lowercase() == "number") return CardRole.IGNORE

        return CardRole.IGNORE
    }

    private fun autocompleteDeclaresAny(autocomplete: String?, tokens: List<String>): Boolean =
        tokens.any { autocompleteDeclares(it, autocomplete) }

    /**
     * Whether a field is a *spinner* whose value is an option index rather
     * than free text.
     *
     * Month and year dropdowns cannot be filled with `setValue(id, text)`: the
     * framework only accepts a value present in the adapter, matched by index.
     * The caller checks this and fills by index instead.
     */
    fun isOptionInput(htmlType: String?, inputType: Int): Boolean {
        if (htmlType?.lowercase() == "select") return true
        // TYPE_CLASS_NUMBER with no variation: a numeric field such as a
        // month spinner, as opposed to a password-style numeric field.
        val cls = inputType and 0x0000000f
        val variation = inputType and 0x00000ff0
        return cls == 0x00000002 && variation == 0
    }

    private val MONTH_NAMES = listOf(
        "jan", "feb", "mar", "apr", "may", "jun",
        "jul", "aug", "sep", "oct", "nov", "dec",
    )

    /**
     * Role of a dropdown that declared no hint at all, decided from the values
     * it offers.
     *
     * A native month/year picker has nothing but its options to go on, and
     * both are just a list of strings. A list is read as a month only when it
     * is 12 or 13 entries (the 13th being a leading placeholder) of 1–12 or of
     * month names, and as a year only when the entries are four-digit years —
     * shapes that cannot both describe the same list.
     */
    fun classifyByOptions(options: List<String>): CardRole {
        if (options.size !in 2..31) return CardRole.IGNORE
        // A leading "Month"/"Year" prompt is a real entry in the adapter and
        // shifts every index by one, so it is counted rather than dropped —
        // hence the 13-entry branch in [monthListIndex]. Only the *text* of a
        // prompt carries no meaning, so blanks are ignored here.
        val trimmed = options.map { it.trim() }.filter { it.isNotEmpty() }
        if (trimmed.size < 2) return CardRole.IGNORE

        val years = trimmed.count { it.matches(Regex("""\d{4}""")) }
        if (years >= trimmed.size / 2) return CardRole.EXPIRY_YEAR

        // 12 or 13 entries, because a month picker is 12 months and the only
        // legal thirteenth is a prompt.
        val asInts = trimmed.map { it.toIntOrNull() }
        if (asInts.all { it != null } && trimmed.size in 12..13) {
            val numbers = asInts.filterNotNull()
            if (numbers.all { it in 1..12 }) return CardRole.EXPIRY_MONTH
        }

        val lower = trimmed.map { it.lowercase().take(3) }
        val namedMonths = lower.count { it in MONTH_NAMES }
        if (namedMonths >= trimmed.size / 2) return CardRole.EXPIRY_MONTH

        return CardRole.IGNORE
    }

    /**
     * Adapter index of [month] (1–12) in a month dropdown, or `null` when the
     * list cannot hold it.
     *
     * The framework matches an adapter entry, never a number the app did not
     * offer, so the value has to be translated into an index — and 12-entry
     * lists almost always start at January, while a 13-entry list carries a
     * leading placeholder that shifts every month by one.
     */
    fun monthListIndex(month: Int, optionCount: Int): Int? = when {
        month !in 1..12 -> null
        optionCount == 13 -> month
        optionCount >= month -> month - 1
        else -> null
    }

    /**
     * Adapter index of [year] in a year dropdown, or `null`.
     *
     * Matched on the full value or its last two digits, so both `2029` and
     * `29` styles of year list are handled.
     */
    fun yearListIndex(year: Int, options: List<String>): Int? {
        val wanted = year.toString()
        val index = options.indexOfFirst { it == wanted || it.takeLast(2) == wanted.takeLast(2) }
        return if (index >= 0) index else null
    }

    // ── Expiry parsing (capture side) ───────────────────────────────────────

    fun validMonthOrNull(month: Int?): Int? = month?.takeIf { it in 1..12 }

    fun validYearOrNull(year: Int?): Int? = year?.takeIf { it in 1000..9999 }

    /** `29` becomes `2029`: a two-digit year is always this century. */
    fun expandTwoDigitYear(twoDigit: Int?): Int? =
        twoDigit?.takeIf { it in 0..99 }?.let { 2000 + it }

    /**
     * Split a captured expiry field's text into month and year.
     *
     * A combined field is written as `MM/YY`, `MM-YY`, `MMYY` or `MM / YY`, and
     * a checkout form is entitled to require any of them, so only the digits
     * are read. A four-digit value is genuinely ambiguous — `04/29` is a
     * month-then-year and `29/04` is a year-then-month — so the reading whose
     * first pair is a legal month is preferred, and the other is used when it
     * is not (which is what tells `29/04` apart from `04/29`).
     *
     * A value that resolves to no legal month yields a null month rather than
     * a guess: a card saved with the wrong expiry fails at the checkout it was
     * captured for, which is worse than one saved without an expiry.
     */
    fun parseExpiry(raw: String): Pair<Int?, Int?> {
        val digits = raw.filter { it.isDigit() }
        return when {
            digits.isEmpty() -> null to null
            // MMYYYY: a four-digit year follows the month.
            digits.length >= 6 -> {
                validMonthOrNull(digits.take(2).toIntOrNull()) to
                    validYearOrNull(digits.drop(2).take(4).toIntOrNull())
            }
            // Four digits: the ambiguous case, resolved by which end is a month.
            // When neither end is a legal month ("13/29") nothing is returned —
            // both readings would be wrong, and a stored expiry is meant to be
            // the expiry the user typed.
            digits.length == 4 -> {
                val first = digits.take(2).toIntOrNull()
                val second = digits.drop(2).toIntOrNull()
                when {
                    validMonthOrNull(first) != null ->
                        validMonthOrNull(first) to expandTwoDigitYear(second)
                    validMonthOrNull(second) != null ->
                        validMonthOrNull(second) to expandTwoDigitYear(first)
                    else -> null to null
                }
            }
            // One or two digits: a month with no year, or a year with no month.
            digits.length <= 2 -> {
                val only = digits.toIntOrNull()
                if (validMonthOrNull(only) != null) validMonthOrNull(only) to null else null to null
            }
            // Five digits is not a date any form writes.
            else -> null to null
        }
    }

    /**
     * Reads a captured expiry year out of a standalone year field.
     *
     * Returns null for anything that is not a year, so a spinner that reported
     * an index (or a month) never becomes a stored expiry year.
     */
    fun parseYearOnly(raw: String): Int? {
        val digits = raw.filter { it.isDigit() }
        return when (digits.length) {
            4 -> validYearOrNull(digits.toIntOrNull())
            2 -> expandTwoDigitYear(digits.toIntOrNull())
            else -> null
        }
    }
}
