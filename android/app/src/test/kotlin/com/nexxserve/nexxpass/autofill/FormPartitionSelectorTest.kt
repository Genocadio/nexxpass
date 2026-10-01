package com.nexxserve.nexxpass.autofill

import com.nexxserve.nexxpass.autofill.FormPartitionSelector.Candidate
import com.nexxserve.nexxpass.autofill.FormPartitionSelector.Kind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Which kind of record a mixed screen may offer.
 *
 * These are the cases that decide whether the partition behaves like
 * Bitwarden's (follows the user's attention) or like a fixed priority ladder
 * (decided once by the tree, then wrong for the rest of the session).
 */
class FormPartitionSelectorTest {

    private fun candidate(
        kind: Kind,
        fillable: List<String>,
        decisive: List<String> = emptyList(),
        order: Int = 0,
    ) = Candidate(kind = kind, fillableKeys = fillable, decisiveKeys = decisive, order = order)

    @Test
    fun `a screen with no partitions offers nothing`() {
        assertNull(FormPartitionSelector.choose(emptyList(), null))
        assertNull(FormPartitionSelector.choose(emptyList(), "anything"))
    }

    @Test
    fun `a candidate with no fillable fields is not a partition`() {
        // A parser can report a kind it then decided it cannot write to; such
        // a candidate must never win, or the screen would resolve to a kind
        // with no dataset behind it.
        val empty = candidate(Kind.CARD, fillable = emptyList())
        assertNull(FormPartitionSelector.choose(listOf(empty), "cardNo"))
    }

    @Test
    fun `a lone partition is offered regardless of focus`() {
        val login = candidate(Kind.LOGIN, fillable = listOf("user", "pw"), decisive = listOf("pw"))
        assertEquals(Kind.LOGIN, FormPartitionSelector.choose(listOf(login), null))
        // Focus is on a field the partition does not own (a "remember me"
        // checkbox, a comment box) and must not change the answer.
        assertEquals(Kind.LOGIN, FormPartitionSelector.choose(listOf(login), "comment"))
    }

    // -- The mixed checkout, which is the whole reason this exists ----------

    @Test
    fun `focus on the address wins over a card number elsewhere on the page`() {
        // A Stripe/Shopify checkout: payment block and shipping address on one
        // screen. The user is in the address block.
        val card = candidate(
            kind = Kind.CARD,
            fillable = listOf("cardNo", "exp", "cvc"),
            decisive = listOf("cardNo"),
            order = 0,
        )
        val identity = candidate(
            kind = Kind.IDENTITY,
            fillable = listOf("street", "city", "zip", "country"),
            order = 4,
        )
        // Priority order would have said CARD here, because the card fields
        // come first in the tree.
        assertEquals(Kind.IDENTITY, FormPartitionSelector.choose(listOf(card, identity), "street"))
    }

    @Test
    fun `focus on the card number wins over an address elsewhere on the page`() {
        val card = candidate(
            kind = Kind.CARD,
            fillable = listOf("cardNo", "exp", "cvc"),
            decisive = listOf("cardNo"),
            order = 4,
        )
        val identity = candidate(
            kind = Kind.IDENTITY,
            fillable = listOf("street", "city", "zip", "country"),
            order = 0,
        )
        assertEquals(Kind.CARD, FormPartitionSelector.choose(listOf(card, identity), "cardNo"))
    }

    @Test
    fun `focus on the login box wins over a payment form on the same page`() {
        // Account creation on a checkout: sign-in, address and payment all
        // present. The user is in the sign-in block.
        val login = candidate(
            kind = Kind.LOGIN,
            fillable = listOf("user", "pw"),
            decisive = listOf("pw"),
            order = 4,
        )
        val card = candidate(
            kind = Kind.CARD,
            fillable = listOf("cardNo", "exp", "cvc"),
            decisive = listOf("cardNo"),
            order = 0,
        )
        assertEquals(Kind.LOGIN, FormPartitionSelector.choose(listOf(login, card), "user"))
    }

    @Test
    fun `focus moving between blocks changes the answer`() {
        // The same two candidates, resolved twice as the user works across the
        // page. This is the behaviour a fixed priority order cannot express.
        val card = candidate(Kind.CARD, listOf("cardNo", "exp"), decisive = listOf("cardNo"), order = 0)
        val identity = candidate(Kind.IDENTITY, listOf("street", "city", "zip"), order = 2)
        assertEquals(Kind.CARD, FormPartitionSelector.choose(listOf(card, identity), "cardNo"))
        assertEquals(Kind.IDENTITY, FormPartitionSelector.choose(listOf(card, identity), "city"))
    }

    // -- Focus that claims nothing -----------------------------------------

    @Test
    fun `focus on a field no partition owns does not pick a kind`() {
        // A "Leave a comment" box next to a login form. Nothing claims the
        // comment field, so focus contributes nothing and the anchors decide —
        // the suggestion stays on the login the user is looking at.
        val login = candidate(Kind.LOGIN, listOf("user", "pw"), decisive = listOf("pw"), order = 0)
        val identity = candidate(Kind.IDENTITY, listOf("street", "city"), order = 2)
        assertEquals(Kind.LOGIN, FormPartitionSelector.choose(listOf(login, identity), "comment"))
    }

    @Test
    fun `an unfocused page falls back to the strongest anchors`() {
        // First paint, before the user has touched anything. The password is
        // the strongest signal on the page, so the login wins even though the
        // address block is longer.
        val login = candidate(Kind.LOGIN, listOf("user", "pw"), decisive = listOf("pw"), order = 3)
        val identity = candidate(
            Kind.IDENTITY,
            fillable = listOf("street", "city", "zip", "country", "phone", "email"),
            order = 0,
        )
        assertEquals(Kind.LOGIN, FormPartitionSelector.choose(listOf(login, identity), null))
    }

    @Test
    fun `a card number outranks a longer address form on an unfocused page`() {
        val card = candidate(Kind.CARD, listOf("cardNo", "exp", "cvc"), decisive = listOf("cardNo"), order = 3)
        val identity = candidate(
            Kind.IDENTITY,
            fillable = listOf("street", "city", "zip", "country", "phone", "email"),
            order = 0,
        )
        assertEquals(Kind.CARD, FormPartitionSelector.choose(listOf(card, identity), null))
    }

    @Test
    fun `a login form beats a footer newsletter box`() {
        // Every site footer has a name+email newsletter form, and it often
        // comes earlier in the tree than the header's sign-in form. Without
        // the decisive-anchor weight, a two-field footer would out-score the
        // login on completeness alone and the user would be offered an address
        // record instead of their password.
        val login = candidate(Kind.LOGIN, listOf("user", "pw"), decisive = listOf("pw"), order = 1)
        val newsletter = candidate(Kind.IDENTITY, listOf("nlName", "nlEmail"), order = 0)
        assertEquals(Kind.LOGIN, FormPartitionSelector.choose(listOf(newsletter, login), null))
    }

    // -- Stability ----------------------------------------------------------

    @Test
    fun `identical candidates resolve to the earlier field list`() {
        // Two equally strong blocks and no focus: picking the later one every
        // time would be as arbitrary as picking the first, and less stable as
        // the page grows.
        val first = candidate(Kind.CARD, listOf("a", "b"), order = 0)
        val second = candidate(Kind.IDENTITY, listOf("c", "d"), order = 5)
        assertEquals(Kind.CARD, FormPartitionSelector.choose(listOf(first, second), null))
        // Same answer regardless of the order the parsers ran in.
        assertEquals(Kind.CARD, FormPartitionSelector.choose(listOf(second, first), null))
    }

    @Test
    fun `decisive fields outside the fillable set do not inflate a score`() {
        // A parser reporting passwords it will not actually write to must not
        // buy the score of a login form. "a" and "b" are both claimed as
        // decisive, so the candidate scores like a plain 2-field partition.
        val bogus = candidate(
            kind = Kind.LOGIN,
            fillable = listOf("a", "b"),
            decisive = listOf("pw", "pw2", "pw3"),
            order = 0,
        )
        val real = candidate(Kind.IDENTITY, fillable = listOf("street", "city", "zip"), order = 1)
        // Three claimed passwords, none of them writable, so nothing is
        // decisive: 2 fillable fields loses to a 3-field identity form.
        assertEquals(Kind.IDENTITY, FormPartitionSelector.choose(listOf(bogus, real), null))

        // Whereas a login that really will write a password wins the same page.
        val realLogin = candidate(Kind.LOGIN, fillable = listOf("a", "b"), decisive = listOf("b"), order = 0)
        assertEquals(Kind.LOGIN, FormPartitionSelector.choose(listOf(realLogin, real), null))
    }

    @Test
    fun `focus outranks an overwhelming anchor advantage`() {
        // Focus must dominate, so a huge address form cannot out-vote the one
        // field the user is in.
        // 40 fields, but identity has no decisive field, so its size is capped
        // and never reaches a single password's weight.
        val big = candidate(
            kind = Kind.IDENTITY,
            fillable = (0 until 40).map { "f$it" },
            order = 0,
        )
        val card = candidate(Kind.CARD, listOf("cardNo"), decisive = listOf("cardNo"), order = 30)
        assertEquals(Kind.CARD, FormPartitionSelector.choose(listOf(big, card), "cardNo"))
        assertEquals(Kind.IDENTITY, FormPartitionSelector.choose(listOf(big, card), "f39"))
    }
}
