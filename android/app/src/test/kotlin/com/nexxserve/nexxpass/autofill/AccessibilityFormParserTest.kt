package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The accessibility fallback has to agree with the autofill path about what a
 * login or a card form is, or the same screen would offer different records
 * depending on which mechanism happened to see it. These tests pin that
 * agreement by reusing the same classifiers the autofill service uses.
 */
class AccessibilityFormParserTest {

    private val textPassword = 0x00000081 // TYPE_CLASS_TEXT | textPassword
    private val textVisiblePassword = 0x00000091
    private val textEmail = 0x00000021 // TYPE_CLASS_TEXT | textEmailAddress
    private val textNormal = 0x00000001

    private fun editable(
        id: String? = null,
        hint: String? = null,
        inputType: Int = textNormal,
    ) = AccessibilityNodeSnapshot(
        isEditable = true,
        className = "android.widget.EditText",
        inputType = inputType,
        idEntry = id,
        hint = hint,
    )

    private fun label(text: String) = AccessibilityNodeSnapshot(
        isEditable = false,
        className = "android.widget.TextView",
        hint = text,
    )

    @Test
    fun `a window with no editable field is not a form`() {
        val root = AccessibilityNodeSnapshot(children = listOf(label("Welcome back")))
        assertNull(AccessibilityFormParser.parse(root, "com.example.app"))
    }

    @Test
    fun `a search box alone is not a form`() {
        // A single ordinary text field is a comment box or a search bar as
        // often as it is a username, and offering a vault for it is the failure
        // mode this parser exists to avoid.
        val root = AccessibilityNodeSnapshot(
            children = listOf(editable(hint = "Search"))
        )
        assertNull(AccessibilityFormParser.parse(root, "com.example.app"))
    }

    @Test
    fun `username and password are a login form`() {
        val root = AccessibilityNodeSnapshot(children = listOf(
            editable(id = "com.example.app:id/email", inputType = textEmail),
            editable(id = "com.example.app:id/password", inputType = textPassword),
        ))
        val form = AccessibilityFormParser.parse(root, "com.example.app")
        assertNotNull(form)
        assertEquals("login", form!!.formKind)
        assertEquals(0, form.fieldFor("username")!!.index)
        assertEquals(1, form.fieldFor("password")!!.index)
    }

    @Test
    fun `a password-only form is still a login form`() {
        val root = AccessibilityNodeSnapshot(children = listOf(
            editable(id = "com.example.app:id/password", inputType = textVisiblePassword),
        ))
        val form = AccessibilityFormParser.parse(root, "com.example.app")
        assertNotNull(form)
        assertEquals("login", form!!.formKind)
        assertNull(form.fieldFor("username"))
        assertNotNull(form.fieldFor("password"))
    }

    @Test
    fun `a card form wins over a login form on a checkout screen`() {
        // A checkout screen has both. Offering logins on the payment half is
        // never what the user wants, so the card decides the form kind.
        val root = AccessibilityNodeSnapshot(children = listOf(
            editable(id = "email", inputType = textEmail),
            editable(id = "password", inputType = textPassword),
            editable(id = "cardNumber", hint = "Card number"),
            editable(id = "cvv", hint = "CVV"),
        ))
        val form = AccessibilityFormParser.parse(root, "shop.example")
        assertNotNull(form)
        assertEquals("card", form!!.formKind)
        assertNotNull(form.fieldFor("cardNumber"))
        assertNotNull(form.fieldFor("cardCode"))
        assertNull(form.fieldFor("username"))
    }

    @Test
    fun `an expiry field without a card number is not a card form`() {
        val root = AccessibilityNodeSnapshot(children = listOf(
            editable(id = "expiry", hint = "Expiry date"),
        ))
        // A bare expiry field is not a payment form, so nothing is offered.
        assertNull(AccessibilityFormParser.parse(root, "com.example.app"))
    }

    @Test
    fun `a combined expiry field keeps its own role`() {
        val root = AccessibilityNodeSnapshot(children = listOf(
            editable(id = "cardNumber", hint = "Card number"),
            editable(id = "expiry", hint = "MM/YY"),
        ))
        val form = AccessibilityFormParser.parse(root, "shop.example")
        assertNotNull(form)
        assertEquals("card", form!!.formKind)
        // `expDate` is what a single MM/YY field wants; the split roles are for
        // a separate month and year field.
        assertNotNull(form.fieldFor("expDate"))
        assertNull(form.fieldFor("expMonth"))
        assertNull(form.fieldFor("expYear"))
    }

    @Test
    fun `separate month and year fields get split roles`() {
        val root = AccessibilityNodeSnapshot(children = listOf(
            editable(id = "cardNumber", hint = "Card number"),
            editable(id = "expMonth", hint = "Expiry month"),
            editable(id = "expYear", hint = "Expiry year"),
        ))
        val form = AccessibilityFormParser.parse(root, "shop.example")
        assertNotNull(form)
        assertNotNull(form!!.fieldFor("expMonth"))
        assertNotNull(form.fieldFor("expYear"))
        assertNull(form.fieldFor("expDate"))
    }

    @Test
    fun `field indexes count every editable field, not just the filled ones`() {
        // A search box sits between the two credential fields. The ordinal has
        // to be the index among *all* editable fields, because that is what a
        // re-walk at fill time can reproduce.
        val root = AccessibilityNodeSnapshot(children = listOf(
            editable(id = "query", hint = "Search"),
            editable(id = "email", inputType = textEmail),
            editable(id = "password", inputType = textPassword),
        ))
        val form = AccessibilityFormParser.parse(root, "com.example.app")
        assertNotNull(form)
        assertEquals(1, form!!.fieldFor("username")!!.index)
        assertEquals(2, form.fieldFor("password")!!.index)
    }

    @Test
    fun `the package is carried through for native matching`() {
        val root = AccessibilityNodeSnapshot(children = listOf(
            editable(id = "password", inputType = textPassword),
        ))
        val form = AccessibilityFormParser.parse(root, "com.example.bank")
        assertEquals("com.example.bank", form!!.packageName)
    }

    @Test
    fun `a deeply nested tree is walked to a bounded depth`() {
        // A service that is always on must not be able to be made to recurse
        // without limit, so the walk stops at its cap instead of visiting a
        // 10,000-deep tree.
        var node: AccessibilityNodeSnapshot = editable(
            id = "com.example.app:id/password",
            inputType = textPassword,
        )
        repeat(500) { node = AccessibilityNodeSnapshot(children = listOf(node)) }
        val form = AccessibilityFormParser.parse(node, "com.example.app")
        // The credential is past the depth cap, so nothing is offered rather
        // than a partial form being filled.
        assertNull(form)
    }

    @Test
    fun `the walk visits parents before children and left to right`() {
        val root = AccessibilityNodeSnapshot(children = listOf(
            label("a"),
            AccessibilityNodeSnapshot(children = listOf(label("b"), label("c"))),
            label("d"),
        ))
        val hints = root.walk().map { it.second.hint }.toList()
        assertEquals(listOf(null, "a", null, "b", "c", "d"), hints)
    }

    @Test
    fun `a form re-detected identically is equal to the one before it`() {
        // The service only re-offers when the form changes, and that decision is
        // a plain equality check on the parsed form.
        fun build() = AccessibilityNodeSnapshot(children = listOf(
            editable(id = "email", inputType = textEmail),
            editable(id = "password", inputType = textPassword),
        ))
        val first = AccessibilityFormParser.parse(build(), "com.example.app")
        val second = AccessibilityFormParser.parse(build(), "com.example.app")
        assertEquals(first, second)
        assertTrue(first == second)
    }
}
