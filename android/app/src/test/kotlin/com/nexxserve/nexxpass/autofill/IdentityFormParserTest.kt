package com.nexxserve.nexxpass.autofill

import com.nexxserve.nexxpass.autofill.IdentityFieldClassifier.IdentityRole
import com.nexxserve.nexxpass.autofill.LoginFormParser.FieldSnapshot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Identity form selection and field classification.
 *
 * The two failure modes these guard against are asymmetric, and both matter:
 * offering personal details on a form that is not asking for them (every
 * newsletter and every "leave a comment" box has a name field), and missing
 * them on a checkout that is.
 */
class IdentityFormParserTest {

    private val typeText = 0x00000001
    private val typeMultiLine = typeText or 0x00020000
    private val typePersonName = typeText or 0x00000060
    private val typePostalAddress = typeText or 0x00000070
    private val typeEmail = typeText or 0x00000020

    private fun field(
        key: String,
        id: String? = null,
        label: String? = null,
        autocomplete: String? = null,
        inputType: Int = typeText,
        htmlType: String? = null,
        androidHints: Array<String>? = null,
        options: List<String> = emptyList(),
        path: List<Int> = emptyList(),
        focused: Boolean = false,
    ) = FieldSnapshot(
        key = key,
        inputType = inputType,
        idEntry = id,
        contentDescription = label,
        htmlAutocomplete = autocomplete,
        htmlType = htmlType,
        autofillHints = androidHints,
        autofillType = if (options.isEmpty()) 1 else 2,
        autofillOptions = options,
        path = path,
        isFocused = focused,
    )

    // ── Classification ──────────────────────────────────────────────────

    @Test
    fun `explicit hints classify without heuristics`() {
        assertEquals(
            IdentityRole.FAMILY_NAME,
            IdentityFieldClassifier.classify(autofillHints = arrayOf("personNameFamily"))
        )
        assertEquals(
            IdentityRole.POSTAL_CODE,
            IdentityFieldClassifier.classify(autofillHints = arrayOf("postalCode"))
        )
        assertEquals(
            IdentityRole.STREET_ADDRESS,
            IdentityFieldClassifier.classify(autofillHints = arrayOf("streetAddress"))
        )
        // A `textPersonName` box with no id is the whole name, not a guess at
        // which half of it the user wants.
        assertEquals(
            IdentityRole.FULL_NAME,
            IdentityFieldClassifier.classify(inputType = typePersonName)
        )
    }

    @Test
    fun `html autocomplete tokens classify`() {
        assertEquals(
            IdentityRole.GIVEN_NAME,
            IdentityFieldClassifier.classify(htmlAutocomplete = "given-name")
        )
        assertEquals(
            IdentityRole.FAMILY_NAME,
            IdentityFieldClassifier.classify(htmlAutocomplete = "family-name")
        )
        assertEquals(
            IdentityRole.EXTENDED_ADDRESS,
            IdentityFieldClassifier.classify(htmlAutocomplete = "address-line2")
        )
        // A sectioned value: the most specific token must win over `region`.
        assertEquals(
            IdentityRole.STREET_ADDRESS,
            IdentityFieldClassifier.classify(htmlAutocomplete = "shipping street-address")
        )
        assertEquals(
            IdentityRole.COUNTRY,
            IdentityFieldClassifier.classify(htmlAutocomplete = "country")
        )
    }

    @Test
    fun `naming heuristics classify`() {
        assertEquals(IdentityRole.FULL_NAME, IdentityFieldClassifier.classify(idEntry = "name"))
        assertEquals(
            IdentityRole.FULL_NAME,
            IdentityFieldClassifier.classify(idEntry = "fullName")
        )
        assertEquals(IdentityRole.FAMILY_NAME, IdentityFieldClassifier.classify(idEntry = "surname"))
        assertEquals(IdentityRole.GIVEN_NAME, IdentityFieldClassifier.classify(idEntry = "first_name"))
        assertEquals(
            IdentityRole.MIDDLE_NAME,
            IdentityFieldClassifier.classify(idEntry = "middle_name")
        )
        assertEquals(
            "address line 2 must not be claimed as the street",
            IdentityRole.EXTENDED_ADDRESS,
            IdentityFieldClassifier.classify(idEntry = "address_line_2")
        )
        assertEquals(
            IdentityRole.STREET_ADDRESS,
            IdentityFieldClassifier.classify(idEntry = "address_line_1")
        )
        assertEquals(IdentityRole.LOCALITY, IdentityFieldClassifier.classify(idEntry = "city"))
        assertEquals(IdentityRole.REGION, IdentityFieldClassifier.classify(idEntry = "state"))
        assertEquals(IdentityRole.POSTAL_CODE, IdentityFieldClassifier.classify(idEntry = "postcode"))
        assertEquals(IdentityRole.PHONE, IdentityFieldClassifier.classify(idEntry = "phoneNumber"))
        assertEquals(IdentityRole.COMPANY, IdentityFieldClassifier.classify(idEntry = "companyName"))
        assertEquals(IdentityRole.SSN, IdentityFieldClassifier.classify(idEntry = "ssn"))
        assertEquals(IdentityRole.PASSPORT, IdentityFieldClassifier.classify(idEntry = "passportNumber"))
        assertEquals(
            IdentityRole.LICENSE,
            IdentityFieldClassifier.classify(idEntry = "driversLicense")
        )
    }

    @Test
    fun `a login identifier is never a personal detail field`() {
        // The `name` word inside `username` is the whole reason this guard
        // exists: a filled "Full name" box is a corrupted login form.
        assertEquals(IdentityRole.IGNORE, IdentityFieldClassifier.classify(idEntry = "username"))
        assertEquals(IdentityRole.IGNORE, IdentityFieldClassifier.classify(idEntry = "loginName"))
        assertEquals(
            IdentityRole.IGNORE,
            IdentityFieldClassifier.classify(idEntry = "account_identifier")
        )
        assertEquals(IdentityRole.IGNORE, IdentityFieldClassifier.classify(idEntry = "otpCode"))
        // An email box *is* an identity field, though.
        assertEquals(
            IdentityRole.EMAIL,
            IdentityFieldClassifier.classify(idEntry = "email", inputType = typeEmail)
        )
    }

    @Test
    fun `sensitive identifiers need specific terms`() {
        // "state" is a region; "estate" must not be read as a passport.
        assertEquals(IdentityRole.IGNORE, IdentityFieldClassifier.classify(idEntry = "estate"))
        assertEquals(IdentityRole.IGNORE, IdentityFieldClassifier.classify(idEntry = "nickname"))
        assertEquals(IdentityRole.IGNORE, IdentityFieldClassifier.classify(idEntry = "filename"))
        assertEquals(IdentityRole.IGNORE, IdentityFieldClassifier.classify(idEntry = "message"))
    }

    @Test
    fun `every role maps to the key the vault writes under`() {
        // The Rust side keys `fill_record_identity` by these exact strings;
        // a rename on either side silently stops filling that field.
        assertEquals("full_name", IdentityRole.FULL_NAME.secretKey)
        assertEquals("postal_code", IdentityRole.POSTAL_CODE.secretKey)
        assertEquals("passport_number", IdentityRole.PASSPORT.secretKey)
        assertEquals("license_number", IdentityRole.LICENSE.secretKey)
        assertEquals("", IdentityRole.IGNORE.secretKey)
    }

    // ── Form selection ──────────────────────────────────────────────────

    @Test
    fun `a single name field is not an identity form`() {
        // The threshold that stops the service firing on every newsletter box.
        assertNull(IdentityFormParser.selectForm(listOf(field("name", id = "name"))))
        assertNull(IdentityFormParser.selectForm(listOf(field("name", id = "name", path = listOf(0, 1)))))
    }

    @Test
    fun `a name plus a city is an identity form`() {
        val selection = IdentityFormParser.selectForm(
            listOf(
                field("name", id = "fullName", path = listOf(0, 1, 0)),
                field("city", id = "city", path = listOf(0, 1, 1)),
            )
        )
        assertEquals(listOf("name"), selection?.fullNameKeys)
        assertEquals(listOf("city"), selection?.localityKeys)
        assertTrue(selection!!.isFillable)
    }

    @Test
    fun `a phone alone is not an identity form`() {
        // "Call us" and every footer has a phone; it is not an anchor.
        assertNull(
            IdentityFormParser.selectForm(
                listOf(
                    field("phone", id = "phone", path = listOf(0, 1, 0)),
                    field("tel2", id = "contactPhone", path = listOf(0, 1, 1)),
                )
            )
        )
    }

    @Test
    fun `only the focused address form is selected`() {
        // Billing and shipping side by side: filling both with one saved record
        // would silently rewrite the delivery address.
        val fields = listOf(
            field("b-name", id = "billName", path = listOf(0, 0, 0)),
            field("b-city", id = "billCity", path = listOf(0, 0, 1)),
            field("s-name", id = "shipName", path = listOf(0, 1, 0), focused = true),
            field("s-city", id = "shipCity", path = listOf(0, 1, 1)),
        )
        val selection = IdentityFormParser.selectForm(fields)
        assertEquals(listOf("s-name"), selection?.fullNameKeys)
        assertEquals(listOf("s-city"), selection?.localityKeys)
        assertEquals(
            "the billing form must be left out entirely",
            setOf("s-name", "s-city"),
            selection?.selectedKeys?.toSet()
        )
    }

    @Test
    fun `with no focus the first form in tree order wins`() {
        val fields = listOf(
            field("b-name", id = "billName", path = listOf(0, 0, 0)),
            field("b-city", id = "billCity", path = listOf(0, 0, 1)),
            field("s-name", id = "shipName", path = listOf(0, 1, 0)),
            field("s-city", id = "shipCity", path = listOf(0, 1, 1)),
        )
        val selection = IdentityFormParser.selectForm(fields)
        assertEquals(listOf("b-name"), selection?.fullNameKeys)
    }

    @Test
    fun `a full checkout address classifies every role`() {
        val fields = listOf(
            field("email", id = "email", inputType = typeEmail, path = listOf(0, 1, 0)),
            field("first", id = "firstName", path = listOf(0, 1, 1)),
            field("last", id = "lastName", path = listOf(0, 1, 2)),
            field("line1", id = "address1", path = listOf(0, 1, 3)),
            field("line2", id = "address2", path = listOf(0, 1, 4)),
            field("city", id = "city", path = listOf(0, 1, 5)),
            field("state", id = "state", path = listOf(0, 1, 6)),
            field("zip", id = "zip", path = listOf(0, 1, 7)),
            field("country", id = "country", path = listOf(0, 1, 8), options = listOf("GB", "US")),
        )
        val selection = IdentityFormParser.selectForm(fields)!!
        assertEquals(listOf("email"), selection.emailKeys)
        assertEquals(listOf("first"), selection.givenNameKeys)
        assertEquals(listOf("last"), selection.familyNameKeys)
        assertEquals(listOf("line1"), selection.streetAddressKeys)
        assertEquals(listOf("line2"), selection.extendedAddressKeys)
        assertEquals(listOf("city"), selection.localityKeys)
        assertEquals(listOf("state"), selection.regionKeys)
        assertEquals(listOf("zip"), selection.postalCodeKeys)
        assertEquals(listOf("country"), selection.countryKeys)
    }

    @Test
    fun `formatting-only roles are never offered for save`() {
        val selection = IdentityFormParser.selectForm(
            listOf(
                field("title", id = "honorificPrefix", path = listOf(0, 1, 0)),
                field("first", id = "givenName", path = listOf(0, 1, 1)),
                field("last", id = "familyName", path = listOf(0, 1, 2)),
                field("middle", id = "middleName", path = listOf(0, 1, 3)),
            )
        )!!
        assertEquals("a prefix is still filled", listOf("title"), selection.prefixKeys)
        val savable = selection.savableTargets.flatMap { it.second }
        assertTrue("a prefix is formatting, not identity", "title" !in savable)
        assertTrue("a middle initial is formatting, not identity", "middle" !in savable)
        assertTrue("first" in savable)
        assertTrue("last" in savable)
    }

    @Test
    fun `a multi-line address box is its own role`() {
        val fields = listOf(
            field("addr", id = "shippingAddress", inputType = typeMultiLine, path = listOf(0, 1, 0)),
            field("city", id = "city", path = listOf(0, 1, 1)),
        )
        val selection = IdentityFormParser.selectForm(fields)
        assertEquals(listOf("addr"), selection?.fullAddressKeys)
    }
}
