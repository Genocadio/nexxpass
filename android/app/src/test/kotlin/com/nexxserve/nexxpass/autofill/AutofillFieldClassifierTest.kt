package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Regression tests for the decision "should NexxPass offer to fill this field?".
 *
 * The service used to test the `TYPE_TEXT_VARIATION_*` constants as if they were
 * independent bit flags.  Since they are packed into `TYPE_MASK_VARIATION` and
 * increment by `0x10` (URI 0x10, email 0x20, … visiblePassword 0x90, filter 0xb0,
 * webPassword 0xe0), bitwise-ANDing them matched almost every variation — so
 * every `EditText` that did not use the default input type was treated as a
 * password field.  These tests pin the corrected, exact behaviour.
 */
class AutofillFieldClassifierTest {

    // Mirrors of android.view.InputType, spelled out so the assertions document
    // the exact real-world input types under test.  Values verified against
    // android.jar (`javap -constants android.text.InputType`).
    private object T {
        const val CLASS_TEXT = 0x00000001
        const val CLASS_NUMBER = 0x00000002
        const val CLASS_PHONE = 0x00000003
        const val CLASS_DATETIME = 0x00000004

        const val FLAG_MULTI_LINE = 0x00020000
        const val FLAG_CAP_SENTENCES = 0x00004000
        const val FLAG_AUTO_CORRECT = 0x00008000

        const val TEXT_NORMAL = 0x00000000
        const val TEXT_URI = 0x00000010
        const val TEXT_EMAIL_ADDRESS = 0x00000020
        const val TEXT_EMAIL_SUBJECT = 0x00000030
        const val TEXT_SHORT_MESSAGE = 0x00000040
        const val TEXT_LONG_MESSAGE = 0x00000050
        const val TEXT_PERSON_NAME = 0x00000060
        const val TEXT_POSTAL_ADDRESS = 0x00000070
        const val TEXT_PASSWORD = 0x00000080
        const val TEXT_VISIBLE_PASSWORD = 0x00000090
        const val TEXT_WEB_EDIT_TEXT = 0x000000a0
        const val TEXT_FILTER = 0x000000b0
        const val TEXT_PHONETIC = 0x000000c0
        const val TEXT_WEB_EMAIL_ADDRESS = 0x000000d0
        const val TEXT_WEB_PASSWORD = 0x000000e0

        const val NUMBER_NORMAL = 0x00000000
        const val NUMBER_PASSWORD = 0x00000010

        fun text(variation: Int) = CLASS_TEXT or variation
        fun number(variation: Int) = CLASS_NUMBER or variation
    }

    // ---------------------------------------------------------------------
    // Password input types
    // ---------------------------------------------------------------------

    @Test
    fun `only text variations that hide their content are password fields`() {
        val hidden = setOf(
            T.TEXT_PASSWORD,
            T.TEXT_VISIBLE_PASSWORD,
            T.TEXT_WEB_PASSWORD
        )
        val variations = mapOf(
            "textNormal" to T.TEXT_NORMAL,
            "textUri" to T.TEXT_URI,
            "textEmailAddress" to T.TEXT_EMAIL_ADDRESS,
            "textEmailSubject" to T.TEXT_EMAIL_SUBJECT,
            "textShortMessage" to T.TEXT_SHORT_MESSAGE,
            "textLongMessage" to T.TEXT_LONG_MESSAGE,
            "textPersonName" to T.TEXT_PERSON_NAME,
            "textPostalAddress" to T.TEXT_POSTAL_ADDRESS,
            "textPassword" to T.TEXT_PASSWORD,
            "textVisiblePassword" to T.TEXT_VISIBLE_PASSWORD,
            "textWebEditText" to T.TEXT_WEB_EDIT_TEXT,
            "textFilter" to T.TEXT_FILTER,
            "textPhonetic" to T.TEXT_PHONETIC,
            "textWebEmailAddress" to T.TEXT_WEB_EMAIL_ADDRESS,
            "textWebPassword" to T.TEXT_WEB_PASSWORD
        )

        for ((label, variation) in variations) {
            assertEquals(
                "$label (0x%02x)".format(variation),
                variation in hidden,
                AutofillFieldClassifier.isPasswordInputType(T.text(variation))
            )
        }
    }

    @Test
    fun `search bars are not password fields`() {
        // android:inputType="textFilter" — the in-app search bar case.
        assertFalse(AutofillFieldClassifier.isPasswordInputType(T.text(T.TEXT_FILTER)))
        // A SearchView with autocorrect/caps flags layered on top of textFilter.
        val searchBar = T.text(T.TEXT_FILTER) or T.FLAG_AUTO_CORRECT or T.FLAG_CAP_SENTENCES
        assertFalse(AutofillFieldClassifier.isPasswordInputType(searchBar))
    }

    @Test
    fun `browser address bars are not password fields`() {
        // Chrome's omnibox and every URL field: android:inputType="textUri".
        assertFalse(AutofillFieldClassifier.isPasswordInputType(T.text(T.TEXT_URI)))
    }

    @Test
    fun `plain and flagged text fields are not password fields`() {
        assertFalse(AutofillFieldClassifier.isPasswordInputType(T.text(T.TEXT_NORMAL)))
        val multilineNote = T.text(T.TEXT_NORMAL) or T.FLAG_MULTI_LINE
        assertFalse(AutofillFieldClassifier.isPasswordInputType(multilineNote))
    }

    @Test
    fun `web view text fields are not password fields`() {
        // Every WebView <input type="text"> reports textWebEditText.
        assertFalse(AutofillFieldClassifier.isPasswordInputType(T.text(T.TEXT_WEB_EDIT_TEXT)))
    }

    @Test
    fun `non-text input classes are not password fields`() {
        assertFalse(AutofillFieldClassifier.isPasswordInputType(0))
        assertFalse(AutofillFieldClassifier.isPasswordInputType(T.CLASS_PHONE))
        assertFalse(AutofillFieldClassifier.isPasswordInputType(T.CLASS_DATETIME))
        assertFalse(AutofillFieldClassifier.isPasswordInputType(T.number(T.NUMBER_NORMAL)))
    }

    @Test
    fun `the number password variation is detected`() {
        assertTrue(AutofillFieldClassifier.isPasswordInputType(T.number(T.NUMBER_PASSWORD)))
    }

    // ---------------------------------------------------------------------
    // Username input types
    // ---------------------------------------------------------------------

    @Test
    fun `email variations are username fields`() {
        assertTrue(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_EMAIL_ADDRESS)))
        assertTrue(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_WEB_EMAIL_ADDRESS)))
    }

    @Test
    fun `generic text variations are not username fields`() {
        assertFalse(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_NORMAL)))
        assertFalse(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_URI)))
        assertFalse(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_FILTER)))
        assertFalse(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_EMAIL_SUBJECT)))
        assertFalse(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_POSTAL_ADDRESS)))
        assertFalse(AutofillFieldClassifier.isUsernameInputType(0))
    }

    @Test
    fun `a name field is not treated as a username field`() {
        // A vault holds no name data, so filling a "Full name" box with a saved
        // username would be a wrong-value bug, not a convenience.
        assertFalse(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_PERSON_NAME)))
    }

    @Test
    fun `a password field is never also a username field`() {
        assertFalse(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_PASSWORD)))
        assertFalse(AutofillFieldClassifier.isUsernameInputType(T.text(T.TEXT_WEB_PASSWORD)))
    }

    // ---------------------------------------------------------------------
    // HTML field heuristics
    // ---------------------------------------------------------------------

    @Test
    fun `web search inputs are not credential fields`() {
        // <input type="text" name="q"> — Google, Bing, and most site search boxes.
        assertFalse(AutofillFieldClassifier.htmlLooksLikeCredentialField("text", "q", null, null))
        // <input type="search" id="searchInput">
        assertFalse(AutofillFieldClassifier.htmlLooksLikeCredentialField("search", null, "searchInput", null))
        // The old behaviour treated a bare type="text" as a username field.
        assertFalse(AutofillFieldClassifier.htmlLooksLikeUsername("text", "q", null, null))
    }

    @Test
    fun `html password fields are detected`() {
        assertTrue(AutofillFieldClassifier.htmlLooksLikePassword("password", null, null, null))
        assertTrue(AutofillFieldClassifier.htmlLooksLikePassword("text", "passwd", null, null))
        assertTrue(AutofillFieldClassifier.htmlLooksLikePassword("text", null, "userPassword", null))
        assertTrue(AutofillFieldClassifier.htmlLooksLikePassword(null, null, null, "current-password"))
        assertTrue(AutofillFieldClassifier.htmlLooksLikePassword(null, null, null, "new-password"))
    }

    @Test
    fun `html username fields are detected`() {
        assertTrue(AutofillFieldClassifier.htmlLooksLikeUsername("email", null, null, null))
        assertTrue(AutofillFieldClassifier.htmlLooksLikeUsername("text", "username", null, null))
        assertTrue(AutofillFieldClassifier.htmlLooksLikeUsername("text", null, "emailInput", null))
        assertTrue(AutofillFieldClassifier.htmlLooksLikeUsername("text", null, null, "username"))
        assertTrue(AutofillFieldClassifier.htmlLooksLikeUsername("text", "user_login", null, null))
    }

    @Test
    fun `html search and message fields are never credential fields`() {
        assertFalse(AutofillFieldClassifier.htmlLooksLikeUsername("search", "q", null, null))
        assertFalse(AutofillFieldClassifier.htmlLooksLikeUsername("text", "comment", "commentBox", null))
        assertFalse(AutofillFieldClassifier.htmlLooksLikeUsername("text", "destination", null, null))
        assertFalse(AutofillFieldClassifier.htmlLooksLikePassword("text", "comment", null, null))
        assertFalse(AutofillFieldClassifier.htmlLooksLikePassword("search", "q", null, null))
    }

    @Test
    fun `a password type is not a username field and vice versa`() {
        assertFalse(AutofillFieldClassifier.htmlLooksLikeUsername("password", "password", null, null))
        assertTrue(AutofillFieldClassifier.htmlLooksLikeCredentialField("password", null, null, null))
        assertTrue(AutofillFieldClassifier.htmlLooksLikeCredentialField(null, null, null, "username"))
    }

    @Test
    fun `non text html types are never fillable`() {
        for (type in listOf("submit", "button", "hidden", "image", "reset", "checkbox", "radio", "file")) {
            assertTrue("$type should not be fillable", AutofillFieldClassifier.isNonTextHtmlType(type))
        }
        assertFalse(AutofillFieldClassifier.isNonTextHtmlType("text"))
        assertFalse(AutofillFieldClassifier.isNonTextHtmlType("password"))
        assertFalse(AutofillFieldClassifier.isNonTextHtmlType(null))
    }

    // ---------------------------------------------------------------------
    // Identifier matching (ids, hints, content descriptions, HTML attributes)
    // ---------------------------------------------------------------------

    @Test
    fun `credential identifiers are recognised`() {
        for (value in listOf(
            "password", "Password", "password_field", "user_password", "userPassword",
            "et_password", "passwd", "pwd", "txtPwd", "Passcode", "pass code",
            "passphrase"
        )) {
            assertTrue(
                "'$value' should look like a password identifier",
                AutofillFieldClassifier.looksLikePasswordIdentifier(value)
            )
        }
    }

    @Test
    fun `words that merely contain pass or pin are not credential identifiers`() {
        // Each of these was classified as a password field by the old
        // `contains("pass")` / `contains("pin")` checks, which registered a save
        // for a screen holding no credentials at all.
        for (value in listOf(
            "Passenger name", "passenger_name", "Passport number", "passportNo",
            "Bypass", "bypassToken", "Shipping address", "shipping_name",
            "Pinned message", "Spinner", "Typing indicator", "Compass",
            "Enter PIN", "PIN number", "pin", "pincode"
        )) {
            assertFalse(
                "'$value' should not look like a password identifier",
                AutofillFieldClassifier.looksLikePasswordIdentifier(value)
            )
        }
    }

    @Test
    fun `blank identifiers are not credential identifiers`() {
        assertFalse(AutofillFieldClassifier.looksLikePasswordIdentifier(null))
        assertFalse(AutofillFieldClassifier.looksLikePasswordIdentifier(""))
        assertFalse(AutofillFieldClassifier.looksLikePasswordIdentifier("   "))
    }

    @Test
    fun `html attribute matching is word aware`() {
        assertTrue(AutofillFieldClassifier.htmlLooksLikePassword("text", "pass", null, null))
        assertTrue(AutofillFieldClassifier.htmlLooksLikePassword("text", null, "user_password", null))
        // ...but a passenger form is not a login form.
        assertFalse(AutofillFieldClassifier.htmlLooksLikePassword("text", "passenger", null, null))
        assertFalse(AutofillFieldClassifier.htmlLooksLikePassword("text", null, "passportNumber", null))
        assertFalse(AutofillFieldClassifier.htmlLooksLikePassword("text", null, "shippingAddress", null))
    }

    // ---------------------------------------------------------------------
    // Autofill hints
    // ---------------------------------------------------------------------

    @Test
    fun `credential autofill hints are recognised`() {
        assertTrue(AutofillFieldClassifier.hintsLookLikeUsername(arrayOf("username")))
        assertTrue(AutofillFieldClassifier.hintsLookLikeUsername(arrayOf("emailAddress")))
        assertTrue(AutofillFieldClassifier.hintsLookLikePassword(arrayOf("password")))
        assertTrue(AutofillFieldClassifier.hintsLookLikePassword(arrayOf("newPassword")))
        assertFalse(AutofillFieldClassifier.hintsLookLikePassword(arrayOf("oneTimeCode")))
        assertFalse(AutofillFieldClassifier.hintsLookLikePassword(arrayOf("one-time-code")))
        assertTrue(AutofillFieldClassifier.hintsLookLikeOtp(arrayOf("oneTimeCode")))
        assertTrue(AutofillFieldClassifier.hintsLookLikeOtp(arrayOf("one-time-code")))
    }

    @Test
    fun `non-credential autofill hints are ignored`() {
        assertFalse(AutofillFieldClassifier.hintsLookLikeUsername(arrayOf("searchTerm")))
        assertFalse(AutofillFieldClassifier.hintsLookLikePassword(arrayOf("searchTerm")))
        assertFalse(AutofillFieldClassifier.hintsLookLikeUsername(arrayOf("personName", "postalAddress")))
        assertFalse(AutofillFieldClassifier.hintsLookLikePassword(arrayOf("postalAddress")))
        assertFalse(AutofillFieldClassifier.hintsLookLikeUsername(null))
        assertFalse(AutofillFieldClassifier.hintsLookLikePassword(null))
        assertFalse(AutofillFieldClassifier.hintsLookLikeUsername(emptyArray()))
    }
}
