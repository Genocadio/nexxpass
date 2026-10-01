package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Card field classification.
 *
 * The cases below are mostly *negatives*: a payment page is full of fields
 * that look like card fields and are not, and filling one of those with a real
 * card number is the failure that matters.
 */
class CardFieldClassifierTest {

    private fun classify(
        id: String? = null,
        hint: String? = null,
        htmlType: String? = null,
        htmlName: String? = null,
        htmlId: String? = null,
        autocomplete: String? = null,
        androidHints: Array<String>? = null,
        contentDescription: String? = null,
    ) = CardFieldClassifier.classify(
        autofillHints = androidHints,
        idEntry = id,
        hint = hint,
        htmlType = htmlType,
        htmlName = htmlName,
        htmlId = htmlId,
        htmlAutocomplete = autocomplete,
        htmlLabel = contentDescription,
    )

    // ── HTML autocomplete: the only deliberate signal ───────────────────────

    @Test
    fun `autocomplete cc-number is a card number`() {
        assertEquals(
            CardFieldClassifier.CardRole.NUMBER,
            classify(autocomplete = "cc-number"),
        )
    }

    @Test
    fun `autocomplete cc-exp-month is not read as a year`() {
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_MONTH,
            classify(autocomplete = "cc-exp-month"),
        )
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_YEAR,
            classify(autocomplete = "cc-exp-year"),
        )
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_DATE,
            classify(autocomplete = "cc-exp"),
        )
    }

    @Test
    fun `autocomplete cc-csc is the security code`() {
        assertEquals(
            CardFieldClassifier.CardRole.CODE,
            classify(autocomplete = "cc-csc"),
        )
    }

    @Test
    fun `autocomplete cc-name is the cardholder`() {
        assertEquals(
            CardFieldClassifier.CardRole.CARDHOLDER,
            classify(autocomplete = "cc-name"),
        )
    }

    @Test
    fun `autocomplete is read as a whole token`() {
        // "cc-noname" merely contains "cc-name"; it must not be treated as a
        // cardholder field.
        assertEquals(
            CardFieldClassifier.CardRole.IGNORE,
            classify(autocomplete = "cc-noname"),
        )
    }

    @Test
    fun `autocomplete wins over a contradicting id`() {
        assertEquals(
            CardFieldClassifier.CardRole.NUMBER,
            classify(autocomplete = "cc-number", id = "gift_code"),
        )
    }

    // ── Android autofillHints ──────────────────────────────────────────────

    @Test
    fun `android credit card hints are honoured`() {
        assertEquals(
            CardFieldClassifier.CardRole.NUMBER,
            classify(androidHints = arrayOf("creditCardNumber")),
        )
        assertEquals(
            CardFieldClassifier.CardRole.CODE,
            classify(androidHints = arrayOf("creditCardSafeCode")),
        )
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_DATE,
            classify(androidHints = arrayOf("creditCardExpirationDate")),
        )
    }

    @Test
    fun `android expiration month and year hints are distinct`() {
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_MONTH,
            classify(androidHints = arrayOf("creditCardExpirationMonth")),
        )
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_YEAR,
            classify(androidHints = arrayOf("creditCardExpirationYear")),
        )
    }

    // ── Raw ids: a card token AND a role token are both required ────────────

    @Test
    fun `card number ids are recognised`() {
        assertEquals(
            CardFieldClassifier.CardRole.NUMBER,
            classify(id = "cardNumber"),
        )
        assertEquals(
            CardFieldClassifier.CardRole.NUMBER,
            classify(id = "cc_number"),
        )
        assertEquals(
            CardFieldClassifier.CardRole.NUMBER,
            classify(id = "credit-card-no"),
        )
    }

    @Test
    fun `security code ids are recognised`() {
        assertEquals(
            CardFieldClassifier.CardRole.CODE,
            classify(id = "cardCvv"),
        )
        assertEquals(
            CardFieldClassifier.CardRole.CODE,
            classify(id = "cvv2"),
        )
        assertEquals(
            CardFieldClassifier.CardRole.CODE,
            classify(id = "cc_verification_code"),
        )
    }

    @Test
    fun `cardholder ids are recognised`() {
        assertEquals(
            CardFieldClassifier.CardRole.CARDHOLDER,
            classify(id = "cardName"),
        )
        assertEquals(
            CardFieldClassifier.CardRole.CARDHOLDER,
            classify(id = "name_on_card"),
        )
    }

    // ── Negatives: the reason the rules demand two tokens ───────────────────

    @Test
    fun `a bare name field is not a cardholder`() {
        // Every checkout page has a shipping recipient named "name".
        assertEquals(CardFieldClassifier.CardRole.IGNORE, classify(id = "name"))
        assertEquals(
            CardFieldClassifier.CardRole.IGNORE,
            classify(id = "firstName", htmlType = "text"),
        )
    }

    @Test
    fun `a bare number field is not a card number`() {
        // Quantity, phone, postcode, gift-card amount.
        assertEquals(
            CardFieldClassifier.CardRole.IGNORE,
            classify(id = "number", htmlType = "number"),
        )
        assertEquals(
            CardFieldClassifier.CardRole.IGNORE,
            classify(id = "qty", htmlType = "number"),
        )
        assertEquals(
            CardFieldClassifier.CardRole.IGNORE,
            classify(id = "phone", htmlType = "tel"),
        )
    }

    @Test
    fun `a bare code field is not a security code`() {
        // Discount, gift, coupon, referral, promo.
        for (id in listOf("code", "coupon", "promo", "discountCode", "zipcode")) {
            assertEquals(
                "id=$id must not be read as a CVV",
                CardFieldClassifier.CardRole.IGNORE,
                classify(id = id),
            )
        }
    }

    @Test
    fun `a bare expiry field with no expiry meaning is not a card expiry`() {
        assertEquals(CardFieldClassifier.CardRole.IGNORE, classify(id = "expiry"))
        assertEquals(CardFieldClassifier.CardRole.IGNORE, classify(id = "expires"))
    }

    /**
     * Documented Bitwarden-parity limit, not an accident.
     *
     * Bitwarden's expiry patterns make the `card` token *optional* — a form
     * that labels its field plainly `expirationDate` gets a card expiry — so
     * `expirationDate` classifies as one here too. That is safe in this
     * architecture because a card form is only ever recognised when a card
     * **number** is present (see `CardFormParser.select`): a coupon-expiry
     * field on a page with no card number is never reached, and on a payment
     * form `expirationDate` is the card's expiry. The same reasoning does not
     * extend to `giftCardCode`, which carries a card token and is therefore
     * matched as a security code — matching Bitwarden, and a known gap that
     * needs a gift-card exclusion rather than a looser pattern.
     */
    @Test
    fun `a plain expirationDate field is read as the card expiry`() {
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_DATE,
            classify(id = "expirationDate"),
        )
    }

    @Test
    fun `a gift card code carries a card token and is matched as a code`() {
        assertEquals(
            CardFieldClassifier.CardRole.CODE,
            classify(id = "giftCardCode", htmlType = "text"),
        )
    }

    @Test
    fun `an address field is not a cardholder`() {
        assertEquals(
            CardFieldClassifier.CardRole.IGNORE,
            classify(id = "billingAddress", contentDescription = "Billing address"),
        )
    }

    @Test
    fun `a name on card is matched through the content description`() {
        assertEquals(
            CardFieldClassifier.CardRole.CARDHOLDER,
            classify(id = "f1", contentDescription = "Name on card"),
        )
    }

    // ── Option-list identification ─────────────────────────────────────────

    @Test
    fun `a twelve-entry numeric list is a month picker`() {
        val options = (1..12).map { it.toString() }
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_MONTH,
            CardFieldClassifier.classifyByOptions(options),
        )
    }

    @Test
    fun `a thirteen-entry numeric list is a month picker with a placeholder`() {
        // A leading "Month" / "" prompt is the usual 13th entry, and is
        // exactly the shape monthListIndex's 13-entry branch accounts for.
        val options = listOf("") + (1..12).map { it.toString() }
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_MONTH,
            CardFieldClassifier.classifyByOptions(options),
        )
    }

    @Test
    fun `a month-name list is a month picker`() {
        val options = listOf("Jan", "Feb", "Mar", "Apr", "May", "Jun",
            "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_MONTH,
            CardFieldClassifier.classifyByOptions(options),
        )
    }

    @Test
    fun `a four-digit-year list is a year picker`() {
        val options = (2025..2035).map { it.toString() }
        assertEquals(
            CardFieldClassifier.CardRole.EXPIRY_YEAR,
            CardFieldClassifier.classifyByOptions(options),
        )
    }

    @Test
    fun `a country list is not an expiry picker`() {
        val options = listOf("United States", "Canada", "Mexico", "Brazil", "Argentina")
        assertEquals(
            CardFieldClassifier.CardRole.IGNORE,
            CardFieldClassifier.classifyByOptions(options),
        )
    }

    // ── Spinner index arithmetic ───────────────────────────────────────────

    @Test
    fun `a twelve-entry month list maps one-based months`() {
        assertEquals(0, CardFieldClassifier.monthListIndex(1, 12))
        assertEquals(11, CardFieldClassifier.monthListIndex(12, 12))
    }

    @Test
    fun `a thirteen-entry month list accounts for a leading placeholder`() {
        assertEquals(1, CardFieldClassifier.monthListIndex(1, 13))
        assertEquals(12, CardFieldClassifier.monthListIndex(12, 13))
    }

    @Test
    fun `an out-of-range month is not indexed`() {
        assertNull(CardFieldClassifier.monthListIndex(13, 12))
        assertNull(CardFieldClassifier.monthListIndex(0, 12))
        // A list too short to hold the month is refused rather than clamped.
        assertNull(CardFieldClassifier.monthListIndex(12, 6))
    }

    @Test
    fun `a year list is matched on full and short values`() {
        val fourDigit = (2025..2030).map { it.toString() }
        assertEquals(4, CardFieldClassifier.yearListIndex(2029, fourDigit))

        val twoDigit = listOf("25", "26", "27", "28", "29", "30")
        assertEquals(4, CardFieldClassifier.yearListIndex(2029, twoDigit))
    }

    @Test
    fun `a year absent from the list is not indexed`() {
        assertNull(CardFieldClassifier.yearListIndex(1999, listOf("25", "26", "27")))
    }

    // ── Expiry parsing (capture side) ──────────────────────────────────────

    @Test
    fun `a slash-separated expiry is read as month then year`() {
        assertEquals(
            Pair(4, 2029),
            CardFieldClassifier.parseExpiry("04/29"),
        )
        assertEquals(
            Pair(12, 2030),
            CardFieldClassifier.parseExpiry("12 / 2030"),
        )
    }

    @Test
    fun `an expiry written without separators is read the same way`() {
        assertEquals(Pair(4, 2029), CardFieldClassifier.parseExpiry("0429"))
    }

    @Test
    fun `a year-then-month expiry is not misread`() {
        // "29/04" is a year first. Reading it as MMYY would store month 29,
        // which does not exist, so the other reading is used.
        assertEquals(Pair(4, 2029), CardFieldClassifier.parseExpiry("29/04"))
    }

    @Test
    fun `an expiry with an impossible month is rejected rather than guessed`() {
        // "13/29" has no legal month in either position, so both readings are
        // wrong and nothing is stored.
        assertEquals(
            Pair(null, null),
            CardFieldClassifier.parseExpiry("13/29"),
        )
        assertEquals(
            Pair(null, null),
            CardFieldClassifier.parseExpiry("not a date"),
        )
    }

    @Test
    fun `a month with no year is captured on its own`() {
        assertEquals(Pair(4, null), CardFieldClassifier.parseExpiry("4"))
        assertEquals(Pair(12, null), CardFieldClassifier.parseExpiry("12"))
    }

    @Test
    fun `a standalone year field accepts four and two digit years`() {
        assertEquals(2029, CardFieldClassifier.parseYearOnly("2029"))
        assertEquals(2029, CardFieldClassifier.parseYearOnly("29"))
        // A month value reaching the year field is not a year.
        assertNull(CardFieldClassifier.parseYearOnly("4"))
        assertNull(CardFieldClassifier.parseYearOnly("April"))
    }
}
