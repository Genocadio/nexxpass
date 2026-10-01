package com.nexxserve.nexxpass.autofill

import com.nexxserve.nexxpass.autofill.LoginFormParser.FieldSnapshot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Card form selection: which fields belong to *one* payment form.
 *
 * The cases that matter are the ones where a page holds more than one form, or
 * where a field looks like a card field but belongs to a different form.
 */
class CardFormParserTest {

    private fun field(
        key: String,
        id: String? = null,
        autocomplete: String? = null,
        options: List<String> = emptyList(),
        path: List<Int> = emptyList(),
        focused: Boolean = false,
        androidHints: Array<String>? = null,
    ) = FieldSnapshot(
        key = key,
        idEntry = id,
        htmlAutocomplete = autocomplete,
        autofillType = if (options.isEmpty()) 1 else 2,
        autofillOptions = options,
        path = path,
        isFocused = focused,
        autofillHints = androidHints,
    )

    private fun paymentForm(container: Int, focused: Boolean = false): List<FieldSnapshot> = listOf(
        field("num", id = "cardNumber", path = listOf(0, container, 0), focused = focused),
        field("name", id = "cardName", path = listOf(0, container, 1)),
        // "expiry date" is the combined-field wording; a field labelled only
        // "expiry" is deliberately not a card field (see the classifier test).
        field("exp", id = "cardExpiryDate", path = listOf(0, container, 2)),
        field("cvv", id = "cardCvv", path = listOf(0, container, 3)),
    )

    // ── One form, one selection ────────────────────────────────────────────

    @Test
    fun `a payment form is selected whole`() {
        val selection = CardFormParser.selectForm(paymentForm(1))
        assertNotNull(selection)
        assertEquals(listOf("num"), selection!!.numberKeys)
        assertEquals(listOf("name"), selection.cardholderKeys)
        assertEquals(listOf("exp"), selection.expiryDateKeys)
        assertEquals(listOf("cvv"), selection.codeKeys)
    }

    @Test
    fun `a page with no card number is not a card form`() {
        val fields = listOf(
            field("user", id = "username", path = listOf(0, 0)),
            field("pw", id = "password", path = listOf(0, 1)),
        )
        assertNull(CardFormParser.selectForm(fields))
    }

    @Test
    fun `a card form needs the number, not the other fields`() {
        // Name, expiry and CVV without a number is a shipping form that happens
        // to ask for a postcode; it must not trigger a card suggestion.
        val fields = listOf(
            field("name", id = "name on card", path = listOf(0, 0)),
            field("exp", id = "cc_exp_month", path = listOf(0, 1)),
            field("cvv", id = "card_cvc", path = listOf(0, 2)),
        )
        assertNull(CardFormParser.selectForm(fields))
    }

    // ── The rule that keeps a checkout page from being filled twice ────────

    @Test
    fun `only the focused form is filled when a page holds two payment forms`() {
        val fields = paymentForm(1, focused = true) + paymentForm(2)
        val selection = CardFormParser.selectForm(fields)!!
        assertEquals(listOf("num"), selection.numberKeys)
        assertEquals(1, selection.numberKeys.size)
        // The other form's fields are outside the selection, so no dataset can
        // target them.
        assertTrue(selection.selectedKeys.all { it in setOf("num", "name", "exp", "cvv") })
    }

    @Test
    fun `an unfocused page with two forms fills the first`() {
        val first = paymentForm(1).map { it.copy(key = it.key + "a", path = it.path.map { p -> p } ) }
        val second = paymentForm(2).map { it.copy(key = it.key + "b") }
        val selection = CardFormParser.selectForm(first + second)!!
        assertEquals(listOf("numa"), selection.numberKeys)
    }

    @Test
    fun `fields of an unfocused second form are excluded from the selection`() {
        val fields = paymentForm(1, focused = true) + paymentForm(2)
        val selection = CardFormParser.selectForm(fields)!!
        val selected = selection.selectedKeys.toSet()
        assertTrue("num" in selected)
        assertTrue("name" in selected)
        // The second form's identically-keyed fields are excluded by container.
        assertEquals(4, selected.size)
    }

    // ── Separate month and year ────────────────────────────────────────────

    @Test
    fun `separate month and year fields are both selected`() {
        val fields = listOf(
            field("num", id = "cardNumber", path = listOf(0, 1, 0)),
            field("m", id = "cc_exp_month", path = listOf(0, 1, 1)),
            field("y", id = "cc_exp_year", path = listOf(0, 1, 2)),
        )
        val selection = CardFormParser.selectForm(fields)!!
        assertEquals(listOf("m"), selection.expiryMonthKeys)
        assertEquals(listOf("y"), selection.expiryYearKeys)
        assertTrue(selection.expiryDateKeys.isEmpty())
    }

    @Test
    fun `a month spinner is identified by its options`() {
        val fields = listOf(
            field("num", id = "cardNumber", path = listOf(0, 1, 0)),
            field("m", options = (1..12).map { it.toString() }, path = listOf(0, 1, 1)),
            field("y", options = (2026..2036).map { it.toString() }, path = listOf(0, 1, 2)),
        )
        val selection = CardFormParser.selectForm(fields)!!
        assertEquals(listOf("m"), selection.expiryMonthKeys)
        assertEquals(listOf("y"), selection.expiryYearKeys)
    }

    @Test
    fun `an unnamed country dropdown is not a card field`() {
        val fields = listOf(
            field("num", id = "cardNumber", path = listOf(0, 1, 0)),
            field("country", options = listOf("US", "CA", "GB", "DE"), path = listOf(0, 1, 1)),
        )
        val selection = CardFormParser.selectForm(fields)!!
        assertEquals(listOf("num"), selection.numberKeys)
        assertTrue(selection.expiryMonthKeys.isEmpty())
        assertTrue(selection.expiryYearKeys.isEmpty())
    }

    // ── Flat input (no tree paths) ─────────────────────────────────────────

    @Test
    fun `fields without paths fall back to the flat selection`() {
        val fields = listOf(
            field("num", id = "cardNumber"),
            field("cvv", id = "cardCvv"),
        )
        val selection = CardFormParser.selectForm(fields)!!
        assertEquals(listOf("num"), selection.numberKeys)
        assertEquals(listOf("cvv"), selection.codeKeys)
    }

    @Test
    fun `an empty structure yields no selection`() {
        assertNull(CardFormParser.selectForm(emptyList()))
    }

    @Test
    fun `a number directly under the window root is still a card form`() {
        val fields = listOf(
            field("num", id = "cardNumber", path = listOf(0)),
            field("cvv", id = "cardCvv", path = listOf(1)),
        )
        val selection = CardFormParser.selectForm(fields)
        assertNotNull(selection)
        assertEquals(listOf("num"), selection!!.numberKeys)
    }
}
