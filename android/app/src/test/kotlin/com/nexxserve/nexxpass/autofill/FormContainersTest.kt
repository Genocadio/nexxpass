package com.nexxserve.nexxpass.autofill

import com.nexxserve.nexxpass.autofill.LoginFormParser.FieldSnapshot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Which container a parser treats as "the form".
 *
 * The grouping bugs this guards against are the ones that silently drop fields:
 * a checkout where "Expiry" is not filled because it sat beside the card
 * number rather than below it, and a two-address checkout where one saved
 * record is written into both.
 */
class FormContainersTest {

    /** Mark every field as a target unless the test says otherwise. */
    private val all = { _: FieldSnapshot -> true }

    private fun field(key: String, path: List<Int>, focused: Boolean = false) =
        FieldSnapshot(key = key, path = path, isFocused = focused)

    // -- One form, several rows ---------------------------------------------

    @Test
    fun `a container holding an anchor yields every field beneath it`() {
        val fields = listOf(
            field("no", listOf(0, 0, 0)),
            field("exp", listOf(0, 0, 1)),
            field("cvc", listOf(0, 0, 2)),
        )
        assertEquals(
            listOf("no", "exp", "cvc"),
            FormContainers.selectGroup(fields, all)?.map { it.key }
        )
    }

    @Test
    fun `rows nested deeper than the anchor are still in the form`() {
        // A MaterialCardView wrapping the address block, with a LinearLayout
        // per row. The deeper rows must not fall out of the selection.
        val fields = listOf(
            field("street", listOf(0, 0, 0)),
            field("city", listOf(0, 0, 1, 0)),
            field("zip", listOf(0, 0, 1, 1)),
            field("country", listOf(0, 0, 2, 0, 0)),
        )
        assertEquals(
            listOf("street", "city", "zip", "country"),
            FormContainers.selectGroup(fields, all)?.map { it.key }
        )
    }

    @Test
    fun `a sibling of the anchor is included`() {
        // The regression this whole file exists for: an anchor and its rows are
        // *siblings* under one container, not nested. Grouping on the anchor's
        // own path drops every sibling, so "Expiry" and "CVC" are never filled.
        val fields = listOf(
            field("no", listOf(0, 0, 0)),
            field("exp", listOf(0, 0, 1)),
            field("cvc", listOf(0, 0, 2)),
        )
        val group = FormContainers.selectGroup(fields, all)
        assertEquals(listOf("no", "exp", "cvc"), group?.map { it.key })
    }

    // -- Two forms on one screen --------------------------------------------

    @Test
    fun `two containers with their own anchors stay separate`() {
        // Billing and shipping side by side. Filling both with one saved record
        // would silently rewrite the user's delivery address.
        val fields = listOf(
            field("billStreet", listOf(0, 0, 0)),
            field("billCity", listOf(0, 0, 1)),
            field("shipStreet", listOf(0, 1, 0)),
            field("shipCity", listOf(0, 1, 1)),
        )
        // Billing is first in tree order and is what gets filled.
        assertEquals(
            listOf("billStreet", "billCity"),
            FormContainers.selectGroup(fields, all)?.map { it.key }
        )
    }

    @Test
    fun `focus selects which of two forms is filled`() {
        val fields = listOf(
            field("billStreet", listOf(0, 0, 0)),
            field("shipStreet", listOf(0, 1, 0), focused = true),
        )
        assertEquals(
            listOf("shipStreet"),
            FormContainers.selectGroup(fields, all)?.map { it.key }
        )
    }

    @Test
    fun `focus outside every form does not move the selection`() {
        // A login box above a payment form, with focus in the login. The
        // payment form is still the only form of its kind, so it is filled.
        val fields = listOf(
            field("user", listOf(0, 0, 0), focused = true),
            field("pw", listOf(0, 0, 1)),
            field("cardNo", listOf(1, 0, 0)),
            field("exp", listOf(1, 0, 1)),
        )
        val group = FormContainers.selectGroup(fields) { it.key.startsWith("card") || it.key == "exp" }
        assertEquals(listOf("cardNo", "exp"), group?.map { it.key })
    }

    @Test
    fun `focus on a non-target inside a form does not claim it`() {
        // A "remember me" checkbox inside the payment container, focused. It is
        // not a field this kind writes to, so it must not decide anything.
        val fields = listOf(
            field("cardNo", listOf(0, 0, 0)),
            field("remember", listOf(0, 0, 1), focused = true),
        )
        val group = FormContainers.selectGroup(fields) { it.key == "cardNo" }
        assertEquals(listOf("cardNo", "remember"), group?.map { it.key })
    }

    // -- Degenerate trees ---------------------------------------------------

    @Test
    fun `a screen with no target is not a form`() {
        assertNull(FormContainers.selectGroup(listOf(field("a", listOf(0, 0)))) { false })
        assertNull(FormContainers.selectGroup(emptyList(), all))
    }

    @Test
    fun `an anchor directly under the window root makes the screen one form`() {
        // No container to split on: the framework has told us nothing about
        // structure, so the whole screen is the only answer available.
        val fields = listOf(
            field("street", listOf(0)),
            field("city", listOf(1)),
            field("comment", listOf(2)),
        )
        assertEquals(
            listOf("street", "city", "comment"),
            FormContainers.selectGroup(fields, all)?.map { it.key }
        )
    }

    @Test
    fun `fields with no path fall back to the whole screen`() {
        // Callers that did not build the tree get the flat behaviour.
        val fields = listOf(
            FieldSnapshot(key = "user"),
            FieldSnapshot(key = "pw"),
        )
        assertEquals(listOf("user", "pw"), FormContainers.selectGroup(fields, all)?.map { it.key })
    }

    @Test
    fun `the result is stable across calls`() {
        val fields = listOf(
            field("a", listOf(0, 0, 0)),
            field("b", listOf(0, 1, 0)),
        )
        val first = FormContainers.selectGroup(fields, all)?.map { it.key }
        val second = FormContainers.selectGroup(fields, all)?.map { it.key }
        assertEquals(first, second)
        assertEquals(listOf("a"), first)
    }
}
