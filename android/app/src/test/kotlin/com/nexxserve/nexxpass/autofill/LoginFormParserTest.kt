package com.nexxserve.nexxpass.autofill

import com.nexxserve.nexxpass.autofill.LoginFormParser.FieldSnapshot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The contract for "should NexxPass offer anything on this screen?".
 *
 * This module decides whether *any* suggestion or save prompt can appear, so it
 * is the single most important guard against the failure mode reported in the
 * field: the service offering credentials on ordinary text fields.
 *
 * The rule, matching 1Password / Bitwarden / KeePassDX:
 *
 *  - a **password** field means the screen is a login, full stop;
 *  - otherwise, only a **focused identifier that itself reads as a login**
 *    qualifies — a bare `<input type="email">` (newsletter, contact form,
 *    feedback popup) does not;
 *  - everything else is ignored.
 */
class LoginFormParserTest {

    // Mirrors of android.view.InputType (see AutofillFieldClassifierTest for the
    // derivation of these values).
    private object T {
        const val CLASS_TEXT = 0x00000001
        const val CLASS_PHONE = 0x00000003
        const val FLAG_MULTI_LINE = 0x00020000
        const val TEXT_NORMAL = 0x00000000
        const val TEXT_URI = 0x00000010
        const val TEXT_EMAIL_ADDRESS = 0x00000020
        const val TEXT_EMAIL_SUBJECT = 0x00000030
        const val TEXT_LONG_MESSAGE = 0x00000050
        const val TEXT_PERSON_NAME = 0x00000060
        const val TEXT_PASSWORD = 0x00000080
        const val TEXT_FILTER = 0x000000b0
        const val TEXT_WEB_EDIT_TEXT = 0x000000a0

        fun text(variation: Int, flags: Int = 0) = CLASS_TEXT or variation or flags
    }

    // -- Helpers -------------------------------------------------------------

    private fun field(
        key: String,
        inputType: Int = 0,
        hints: Array<String>? = null,
        idEntry: String? = null,
        hint: String? = null,
        contentDescription: String? = null,
        visibleLabel: String? = null,
        htmlType: String? = null,
        htmlName: String? = null,
        htmlId: String? = null,
        htmlAutocomplete: String? = null,
        focused: Boolean = false,
        path: List<Int> = emptyList(),
        webDomain: String? = null,
    ) = FieldSnapshot(
        key = key,
        inputType = inputType,
        autofillHints = hints,
        idEntry = idEntry,
        hint = hint,
        contentDescription = contentDescription,
        visibleLabel = visibleLabel,
        htmlType = htmlType,
        htmlName = htmlName,
        htmlId = htmlId,
        htmlAutocomplete = htmlAutocomplete,
        isFocused = focused,
        path = path,
        webDomain = webDomain,
    )

    // -- Password forms always qualify ---------------------------------------

    @Test
    fun `a password field is a login and pairs with the identifier above it`() {
        val selection = LoginFormParser.select(
            listOf(
                field("user", inputType = T.text(T.TEXT_NORMAL), htmlType = "text", htmlName = "username"),
                field("pass", inputType = T.text(T.TEXT_PASSWORD), htmlType = "password"),
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("user"), selection!!.usernameKeys)
        assertEquals(listOf("pass"), selection.passwordKeys)
    }

    @Test
    fun `a password with no labelled identifier still offers a fill`() {
        val selection = LoginFormParser.select(
            listOf(field("pass", inputType = T.text(T.TEXT_PASSWORD)))
        )
        assertNotNull(selection)
        assertEquals(listOf("pass"), selection!!.passwordKeys)
    }

    @Test
    fun `the text field immediately before a password is treated as the username`() {
        // The page set no hints at all — the classic unlabelled two-field login.
        val selection = LoginFormParser.select(
            listOf(
                field("a", inputType = T.text(T.TEXT_NORMAL)),
                field("b", inputType = T.text(T.TEXT_PASSWORD)),
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("a"), selection!!.usernameKeys)
    }

    @Test
    fun `a web password input is detected even without an input type`() {
        // WebView/Chrome report autofillType TEXT with inputType 0 for HTML inputs.
        val selection = LoginFormParser.select(
            listOf(field("pass", htmlType = "password", htmlName = "passwd"))
        )
        assertNotNull(selection)
        assertEquals(listOf("pass"), selection!!.passwordKeys)
    }

    // -- Lone identifiers: the false-positive guard --------------------------

    @Test
    fun `a lone bare email input is not a login`() {
        // <input type="email"> — newsletter sign-up, contact form, feedback box.
        assertNull(
            LoginFormParser.select(
                listOf(field("e", inputType = T.text(T.TEXT_EMAIL_ADDRESS), htmlType = "email", focused = true))
            )
        )
    }

    @Test
    fun `a lone email box labelled newsletter is not a login`() {
        assertNull(
            LoginFormParser.select(
                listOf(
                    field(
                        "e",
                        inputType = T.text(T.TEXT_EMAIL_ADDRESS),
                        htmlType = "email",
                        htmlId = "newsletter-email",
                        htmlName = "newsletter_email",
                        focused = true,
                    )
                )
            )
        )
    }

    @Test
    fun `the emailAddress autofill hint alone is not enough`() {
        // Deliberately conservative: android:autofillHints="emailAddress" is the
        // most commonly mis-declared hint, so it cannot by itself justify a
        // suggestion on a screen with no password.
        assertNull(
            LoginFormParser.select(
                listOf(field("e", inputType = T.text(T.TEXT_EMAIL_ADDRESS), hints = arrayOf("emailAddress"), focused = true))
            )
        )
    }

    @Test
    fun `an unfocused lone identifier with login evidence offers a fill`() {
        // Returning-user flow: the site prefills the email, shows only a
        // "Next" button, and never focuses the box — focus cannot be the only
        // path to a suggestion when the screen holds exactly one identifier
        // that reads as a login field.
        val selection = LoginFormParser.select(
            listOf(field("u", idEntry = "username", inputType = T.text(T.TEXT_NORMAL)))
        )
        assertNotNull(selection)
        assertEquals(listOf("u"), selection!!.usernameKeys)
        assertTrue(selection.passwordKeys.isEmpty())
    }

    @Test
    fun `an unfocused lone identifier without login evidence never offers a fill`() {
        // A bare email box with nothing else on screen: newsletter, contact
        // form, feedback popup. Evidence — not focus — is what rules these
        // out, so dropping the focus requirement costs nothing here.
        assertNull(
            LoginFormParser.select(
                listOf(field("e", inputType = T.text(T.TEXT_EMAIL_ADDRESS), htmlType = "email"))
            )
        )
    }

    @Test
    fun `several unfocused identifiers never offer a fill`() {
        // Ambiguous which one the user means — and the screen is most often a
        // signup form (email plus confirm email), where firing would invite a
        // saved login into the middle of a registration.
        assertNull(
            LoginFormParser.select(
                listOf(
                    field("u", idEntry = "username", inputType = T.text(T.TEXT_NORMAL)),
                    field(
                        "e",
                        inputType = T.text(T.TEXT_EMAIL_ADDRESS),
                        htmlType = "email",
                        htmlId = "account_email",
                    ),
                )
            )
        )
    }

    @Test
    fun `focus on a non-identifier field vetoes the lone unfocused identifier`() {
        // The user is typing into another real field; no offer may appear
        // under it. (The focused path returns null for any non-identifier.)
        assertNull(
            LoginFormParser.select(
                listOf(
                    field("c", inputType = T.text(T.TEXT_NORMAL), idEntry = "coupon", focused = true),
                    field("u", idEntry = "username", inputType = T.text(T.TEXT_NORMAL)),
                )
            )
        )
    }

    @Test
    fun `a lone identifier with login evidence does offer a two-step fill`() {
        // Google/Microsoft/Amazon style step 1: autocomplete="username".
        val selection = LoginFormParser.select(
            listOf(
                field(
                    "id1",
                    inputType = T.text(T.TEXT_EMAIL_ADDRESS),
                    htmlType = "email",
                    htmlName = "identifier",
                    htmlId = "identifierId",
                    htmlAutocomplete = "username",
                    focused = true,
                )
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("id1"), selection!!.usernameKeys)
        assertTrue(selection.passwordKeys.isEmpty())
    }

    @Test
    fun `a lone identifier recognised by its id offers a two-step fill`() {
        for (idEntry in listOf("username", "userNameField", "login", "account_email", "user_id")) {
            val selection = LoginFormParser.select(
                listOf(field("k", inputType = T.text(T.TEXT_EMAIL_ADDRESS), idEntry = idEntry, focused = true))
            )
            assertNotNull("id '$idEntry' should be recognised as a login identifier", selection)
        }
    }

    @Test
    fun `an explicit username autofill hint offers a two-step fill`() {
        val selection = LoginFormParser.select(
            listOf(field("k", inputType = T.text(T.TEXT_NORMAL), hints = arrayOf("username"), focused = true))
        )
        assertNotNull(selection)
        assertEquals(listOf("k"), selection!!.usernameKeys)
    }

    // -- Fields that must never be offered -----------------------------------

    @Test
    fun `a search box is never a login`() {
        assertNull(
            LoginFormParser.select(
                listOf(field("s", inputType = T.text(T.TEXT_FILTER), idEntry = "search", focused = true))
            )
        )
        assertNull(
            LoginFormParser.select(
                listOf(field("s", htmlType = "search", htmlName = "q", focused = true))
            )
        )
    }

    @Test
    fun `a browser address bar is never a login`() {
        assertNull(
            LoginFormParser.select(
                listOf(field("url", inputType = T.text(T.TEXT_URI), focused = true))
            )
        )
    }

    @Test
    fun `plain text, comments and names are never logins`() {
        assertNull(LoginFormParser.select(
            listOf(field("n", inputType = T.text(T.TEXT_NORMAL), focused = true))
        ))
        assertNull(LoginFormParser.select(
            listOf(field("c", inputType = T.text(T.TEXT_NORMAL, T.FLAG_MULTI_LINE), htmlType = "textarea", focused = true))
        ))
        assertNull(LoginFormParser.select(
            listOf(field("name", inputType = T.text(T.TEXT_PERSON_NAME), focused = true))
        ))
        assertNull(LoginFormParser.select(
            listOf(field("subj", inputType = T.text(T.TEXT_EMAIL_SUBJECT), focused = true))
        ))
    }

    @Test
    fun `a phone field is never a login`() {
        assertNull(LoginFormParser.select(
            listOf(field("tel", inputType = T.CLASS_PHONE, focused = true))
        ))
    }

    @Test
    fun `one-time-code and pin fields are never logins`() {
        assertNull(LoginFormParser.select(
            listOf(field("otp", inputType = T.text(T.TEXT_NORMAL), hints = arrayOf("oneTimeCode"), focused = true))
        ))
        assertNull(LoginFormParser.select(
            listOf(field("otp", inputType = T.text(T.TEXT_NORMAL), htmlName = "otp", focused = true))
        ))
        assertNull(LoginFormParser.select(
            listOf(field("pin", inputType = T.text(T.TEXT_NORMAL), idEntry = "pin", focused = true))
        ))
    }

    @Test
    fun `a password field beside an OTP field still offers the login`() {
        // The OTP must be dropped without killing the fill for the real password.
        val selection = LoginFormParser.select(
            listOf(
                field("user", inputType = T.text(T.TEXT_NORMAL), htmlName = "username"),
                field("otp", inputType = T.text(T.TEXT_NORMAL), htmlName = "otp"),
                field("pass", inputType = T.text(T.TEXT_PASSWORD)),
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("pass"), selection!!.passwordKeys)
        assertEquals(listOf("user"), selection.usernameKeys)
    }

    @Test
    fun `an empty screen yields nothing`() {
        assertNull(LoginFormParser.select(emptyList()))
    }

    // -- Multi-form pages: exactly one form is filled ------------------------

    /**
     * A login form and a signup form on one page. Both have a password field;
     * the flat parser would return both, and the service would then fill the
     * saved password into the signup boxes. The focused form must win.
     */
    @Test
    fun `a signup form is never offered a saved login even when it has focus`() {
        val selection = LoginFormParser.selectForm(
            listOf(
                field("login_user", inputType = T.text(T.TEXT_NORMAL), htmlName = "username", path = listOf(0, 0, 0)),
                field("login_pass", inputType = T.text(T.TEXT_PASSWORD), path = listOf(0, 0, 1)),
                field("signup_email", inputType = T.text(T.TEXT_EMAIL_ADDRESS), htmlType = "email", path = listOf(0, 1, 0)),
                field("signup_pass", inputType = T.text(T.TEXT_PASSWORD), path = listOf(0, 1, 1), focused = true),
                field("signup_confirm", inputType = T.text(T.TEXT_PASSWORD), path = listOf(0, 1, 2)),
            )
        )
        // Two password boxes in one container means signup, not login.
        assertNull(selection)
    }

    @Test
    fun `a new-password field is never classified as a login password`() {
        val roles = LoginFormParser.rolesFor(
            listOf(
                field("user", inputType = T.text(T.TEXT_NORMAL), htmlName = "username"),
                field("new_pass", inputType = T.text(T.TEXT_PASSWORD), htmlName = "new_password"),
            )
        )
        assertEquals(LoginFormParser.Role.USERNAME, roles[0])
        assertEquals(LoginFormParser.Role.IGNORE, roles[1])
        assertNull(LoginFormParser.select(listOf(
            field("user", inputType = T.text(T.TEXT_NORMAL), htmlName = "username"),
            field("new_pass", inputType = T.text(T.TEXT_PASSWORD), htmlName = "new_password"),
        )))
    }

    @Test
    fun `otp wording in labels and descriptions is ignored as a credential field`() {
        for (field in listOf(
            field("c1", inputType = T.text(T.TEXT_NORMAL), hint = "Verification code"),
            field("c2", inputType = T.text(T.TEXT_NORMAL), htmlName = "verification_code"),
            field("c3", inputType = T.text(T.TEXT_NORMAL), visibleLabel = "Two-factor code"),
            field("c4", inputType = T.text(T.TEXT_NORMAL), contentDescription = "Authenticator code"),
        )) {
            assertEquals(LoginFormParser.Role.IGNORE, LoginFormParser.classify(field))
        }
    }

    @Test
    fun `profile and account number fields are not lone login identifiers`() {
        for (idEntry in listOf("change_username", "display_name", "account_number", "nickname", "profile_user")) {
            assertNull(
                LoginFormParser.select(
                    listOf(field("f", inputType = T.text(T.TEXT_EMAIL_ADDRESS), idEntry = idEntry, focused = true))
                )
            )
        }
    }

    @Test
    fun `with no focus the first form in tree order is chosen`() {
        val selection = LoginFormParser.selectForm(
            listOf(
                field("login_user", inputType = T.text(T.TEXT_NORMAL), htmlName = "username", path = listOf(0, 0, 0)),
                field("login_pass", inputType = T.text(T.TEXT_PASSWORD), path = listOf(0, 0, 1)),
                field("signup_pass", inputType = T.text(T.TEXT_PASSWORD), path = listOf(0, 1, 1)),
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("login_pass"), selection!!.passwordKeys)
        assertEquals(listOf("login_user"), selection.usernameKeys)
    }

    @Test
    fun `a focused login field selects the login form even when signup comes first`() {
        val selection = LoginFormParser.selectForm(
            listOf(
                field("signup_pass", inputType = T.text(T.TEXT_PASSWORD), path = listOf(0, 0, 1), focused = true),
                field("signup_email", inputType = T.text(T.TEXT_EMAIL_ADDRESS), htmlType = "email", path = listOf(0, 0, 0)),
                field("login_pass", inputType = T.text(T.TEXT_PASSWORD), path = listOf(0, 1, 1)),
                field("login_user", inputType = T.text(T.TEXT_NORMAL), htmlName = "username", path = listOf(0, 1, 0)),
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("signup_pass"), selection!!.passwordKeys)
        assertEquals(listOf("signup_email"), selection.usernameKeys)
    }

    @Test
    fun `selected keys include the whole form but only credentials are filled`() {
        val selection = LoginFormParser.selectForm(
            listOf(
                field("u", inputType = T.text(T.TEXT_NORMAL), htmlName = "username", path = listOf(0, 0)),
                field("remember_hint", inputType = T.text(T.TEXT_NORMAL), hint = "Remember me code", path = listOf(0, 1, 0)),
                field("p", inputType = T.text(T.TEXT_PASSWORD), path = listOf(0, 2)),
                field("other_pass", inputType = T.text(T.TEXT_PASSWORD), path = listOf(1, 0)),
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("p"), selection!!.passwordKeys)
        assertEquals(listOf("u"), selection.usernameKeys)
        // The container [0] holds one password, so every field under it —
        // including the non-credential one — belongs to the selected form.
        assertTrue(selection.selectedKeys.contains("remember_hint"))
        assertTrue(selection.selectedKeys.none { it == "other_pass" })
    }

    @Test
    fun `a two-step username screen still yields the focused identifier`() {
        val selection = LoginFormParser.selectForm(
            listOf(
                field(
                    "identifier",
                    inputType = T.text(T.TEXT_EMAIL_ADDRESS),
                    htmlType = "email",
                    htmlAutocomplete = "username",
                    focused = true,
                    path = listOf(0, 1, 0),
                )
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("identifier"), selection!!.usernameKeys)
        assertTrue(selection.passwordKeys.isEmpty())
    }

    @Test
    fun `fields without a path fall back to the flat selection`() {
        val selection = LoginFormParser.selectForm(
            listOf(
                field("user", inputType = T.text(T.TEXT_NORMAL), htmlName = "username"),
                field("pass", inputType = T.text(T.TEXT_PASSWORD)),
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("pass"), selection!!.passwordKeys)
        assertEquals(listOf("user"), selection.usernameKeys)
    }

    // -- Recovering a password box that declares nothing ---------------------
    //
    // A `<label>Password</label>` with no `type=password`, no `autocomplete`,
    // no `id` and no `name` is the most common way a login form escapes
    // detection. `classify` can only see those five signals, so it calls the
    // field generic text; `rolesFor` recovers it, the same pass Bitwarden
    // calls `updateForMissingPasswordFields`.

    @Test
    fun `a label-only password box is recovered and paired with the identifier above it`() {
        val selection = LoginFormParser.select(
            listOf(
                field("user", inputType = T.text(T.TEXT_NORMAL), htmlType = "text", htmlName = "username"),
                field("pass", inputType = T.text(T.TEXT_NORMAL), htmlType = "text", hint = "Password"),
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("pass"), selection!!.passwordKeys)
        assertEquals(listOf("user"), selection.usernameKeys)
    }

    @Test
    fun `the label can arrive as a content description instead of a hint`() {
        val roles = LoginFormParser.rolesFor(
            listOf(
                field("pass", inputType = T.text(T.TEXT_NORMAL), htmlType = "text", contentDescription = "Password"),
            )
        )
        assertEquals(LoginFormParser.Role.PASSWORD, roles.single())
    }

    @Test
    fun `the recovered password box is grouped by its container like any other`() {
        val selection = LoginFormParser.selectForm(
            listOf(
                field(
                    "user",
                    inputType = T.text(T.TEXT_NORMAL),
                    htmlName = "username",
                    focused = true,
                    path = listOf(0, 1, 0),
                ),
                field(
                    "pass",
                    inputType = T.text(T.TEXT_NORMAL),
                    htmlType = "text",
                    hint = "Password",
                    path = listOf(0, 1, 1),
                ),
                // A different container on the same page, also holding a
                // label-only password box. Only the focused one is filled.
                field(
                    "otherPass",
                    inputType = T.text(T.TEXT_NORMAL),
                    htmlType = "text",
                    hint = "Password",
                    path = listOf(0, 2, 0),
                ),
            )
        )
        assertNotNull(selection)
        assertEquals(listOf("pass"), selection!!.passwordKeys)
        assertEquals(listOf("user"), selection.usernameKeys)
    }

    @Test
    fun `a confirm password on a signup form is never promoted`() {
        // The screen already has a real password, so the all-or-nothing rule
        // applies: promoting the confirm box would let one saved credential
        // fill both, and the two would disagree whenever the user had reused
        // an old password.
        val roles = LoginFormParser.rolesFor(
            listOf(
                field("pass", inputType = T.text(T.TEXT_PASSWORD)),
                field(
                    "confirm",
                    inputType = T.text(T.TEXT_NORMAL),
                    htmlType = "text",
                    hint = "Confirm password",
                ),
            )
        )
        assertEquals(LoginFormParser.Role.PASSWORD, roles[0])
        assertEquals(LoginFormParser.Role.TEXT, roles[1])

        // A screen with a confirm-password box is a signup form, so no saved
        // login is offered for it.
        val selection = LoginFormParser.select(
            listOf(
                field("user", inputType = T.text(T.TEXT_NORMAL), htmlName = "username"),
                field("pass", inputType = T.text(T.TEXT_PASSWORD)),
                field("confirm", inputType = T.text(T.TEXT_NORMAL), hint = "Confirm password"),
            )
        )
        assertNull(selection)
    }

    @Test
    fun `a search box named for passwords is never promoted`() {
        // "Search password" is a search box. Promoting it is the classic
        // failure of this pass, so the search check runs before the term check.
        val roles = LoginFormParser.rolesFor(
            listOf(
                field(
                    "q",
                    inputType = T.text(T.TEXT_NORMAL),
                    htmlType = "text",
                    idEntry = "searchPassword",
                    hint = "Search password",
                ),
            )
        )
        assertEquals(LoginFormParser.Role.IGNORE, roles.single())
        assertNull(LoginFormParser.select(listOf(field("q", idEntry = "searchPassword", htmlType = "search", hint = "Search password"))))
    }

    @Test
    fun `an OTP box named for passwords is never promoted`() {
        val roles = LoginFormParser.rolesFor(
            listOf(
                field(
                    "otp",
                    inputType = T.text(T.TEXT_NORMAL),
                    htmlType = "text",
                    idEntry = "otpPassword",
                    hint = "One-time code",
                ),
            )
        )
        assertEquals(LoginFormParser.Role.IGNORE, roles.single())
    }

    @Test
    fun `a phone number field named for passwords is never promoted`() {
        val roles = LoginFormParser.rolesFor(
            listOf(
                field(
                    "tel",
                    inputType = T.CLASS_PHONE,
                    idEntry = "passwordRecoveryPhone",
                ),
            )
        )
        assertEquals(LoginFormParser.Role.IGNORE, roles.single())
    }

    @Test
    fun `a multi-line box named for passwords is never promoted`() {
        // A `<textarea>` cannot take a password: the framework rejects the
        // whole response, so "Password notes" and "password requirements"
        // must stay out of the password set.
        val roles = LoginFormParser.rolesFor(
            listOf(
                field(
                    "notes",
                    inputType = T.text(T.TEXT_NORMAL, T.FLAG_MULTI_LINE),
                    hint = "Password requirements",
                ),
            )
        )
        assertEquals(LoginFormParser.Role.IGNORE, roles.single())
    }

    @Test
    fun `an explicit password input type is still classified without any label`() {
        // The promotion pass must not become the only way a password is found:
        // a field with no name at all is still a password by its type.
        val roles = LoginFormParser.rolesFor(
            listOf(field("pass", inputType = T.text(T.TEXT_PASSWORD)))
        )
        assertEquals(LoginFormParser.Role.PASSWORD, roles.single())
    }
}
