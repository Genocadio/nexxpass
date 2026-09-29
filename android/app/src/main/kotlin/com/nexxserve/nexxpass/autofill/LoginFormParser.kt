package com.nexxserve.nexxpass.autofill

/**
 * Bitwarden / KeePassDX / 1Password-style login form detection.
 *
 * Suggestions and save prompts are offered only for a real login:
 * a password field, plus a username/email paired with it — or a focused
 * username/email on a two-step login page. Search boxes, comments, names,
 * addresses, OTP, and generic text are ignored.
 *
 * Free of `android.*` so it unit-tests on the JVM.
 */
internal object LoginFormParser {

    private const val TYPE_MASK_CLASS = 0x0000000f
    private const val TYPE_MASK_VARIATION = 0x00000ff0
    private const val TYPE_CLASS_TEXT = 0x00000001
    private const val TYPE_CLASS_PHONE = 0x00000003
    private const val TYPE_TEXT_FLAG_MULTI_LINE = 0x00020000
    private const val TYPE_TEXT_VARIATION_URI = 0x00000010
    private const val TYPE_TEXT_VARIATION_EMAIL_SUBJECT = 0x00000030
    private const val TYPE_TEXT_VARIATION_SHORT_MESSAGE = 0x00000040
    private const val TYPE_TEXT_VARIATION_LONG_MESSAGE = 0x00000050
    private const val TYPE_TEXT_VARIATION_PERSON_NAME = 0x00000060
    private const val TYPE_TEXT_VARIATION_POSTAL_ADDRESS = 0x00000070
    private const val TYPE_TEXT_VARIATION_FILTER = 0x000000b0

    enum class Role {
        IGNORE,
        PASSWORD,
        USERNAME,
        EMAIL,
        TEXT,
    }

    data class FieldSnapshot(
        val key: String,
        val inputType: Int = 0,
        val autofillHints: Array<String>? = null,
        val idEntry: String? = null,
        val hint: String? = null,
        val contentDescription: String? = null,
        val htmlType: String? = null,
        val htmlName: String? = null,
        val htmlId: String? = null,
        val htmlAutocomplete: String? = null,
        val isFocused: Boolean = false,
    )

    data class LoginSelection(
        val usernameKeys: List<String>,
        val passwordKeys: List<String>,
    )

    fun select(fields: List<FieldSnapshot>): LoginSelection? {
        if (fields.isEmpty()) return null
        val roles = fields.map { classify(it) }
        val passwords = keysWithRole(fields, roles, Role.PASSWORD)
        val usernames = keysWithRole(fields, roles, Role.USERNAME)
        val emails = keysWithRole(fields, roles, Role.EMAIL)

        if (passwords.isNotEmpty()) {
            val userKeys = when {
                usernames.isNotEmpty() -> usernames
                emails.isNotEmpty() -> emails
                else -> precedingIdentifier(fields, roles)
            }
            return LoginSelection(usernameKeys = userKeys, passwordKeys = passwords)
        }

        // Two-step login: only the focused identifier, never every email on the page,
        // and only when that identifier actually reads as a login field.
        val focusedIndex = fields.indexOfFirst { it.isFocused }
        if (focusedIndex >= 0) {
            val field = fields[focusedIndex]
            val role = roles[focusedIndex]
            if ((role == Role.USERNAME || role == Role.EMAIL) && hasLoginEvidence(field)) {
                return LoginSelection(
                    usernameKeys = listOf(field.key),
                    passwordKeys = emptyList(),
                )
            }
        }
        return null
    }

    /**
     * Whether a *lone* identifier (no password anywhere on screen) is worth a
     * suggestion.
     *
     * A password field is its own evidence — if one is present the screen is a
     * login by definition.  With no password to go on, the only thing that can
     * distinguish "sign in" from "subscribe to our newsletter" is the field's
     * own labelling, so at least one *login-specific* signal is required:
     *
     *  - `android:autofillHints="username"`, or
     *  - HTML `autocomplete="username"`, or
     *  - an id / name / hint / content description containing `user`, `login`,
     *    `identifier` or `account`.
     *
     * A bare `<input type="email">` or `inputType="textEmailAddress"` is *not*
     * enough.  Every newsletter, contact and feedback form in existence uses one,
     * and accepting it is what made the service appear to fire on any text field.
     */
    private fun hasLoginEvidence(field: FieldSnapshot): Boolean =
        AutofillFieldClassifier.hintsDeclareLoginIdentifier(field.autofillHints) ||
            AutofillFieldClassifier.htmlAutocompleteDeclaresLoginIdentifier(field.htmlAutocomplete) ||
            AutofillFieldClassifier.looksLikeLoginIdentifier(field.idEntry) ||
            AutofillFieldClassifier.looksLikeLoginIdentifier(field.htmlName) ||
            AutofillFieldClassifier.looksLikeLoginIdentifier(field.htmlId) ||
            AutofillFieldClassifier.looksLikeLoginIdentifier(field.hint) ||
            AutofillFieldClassifier.looksLikeLoginIdentifier(field.contentDescription)

    fun classify(field: FieldSnapshot): Role {
        if (shouldIgnore(field)) return Role.IGNORE
        if (AutofillFieldClassifier.hintsLookLikeOtp(field.autofillHints)) return Role.IGNORE
        if (isOtpIdentifier(field)) return Role.IGNORE

        if (AutofillFieldClassifier.isPasswordInputType(field.inputType)) return Role.PASSWORD
        if (AutofillFieldClassifier.hintsLookLikePassword(field.autofillHints)) return Role.PASSWORD
        if (AutofillFieldClassifier.htmlLooksLikePassword(
                field.htmlType, field.htmlName, field.htmlId, field.htmlAutocomplete
            )
        ) {
            return Role.PASSWORD
        }
        if (AutofillFieldClassifier.looksLikePasswordIdentifier(field.idEntry)) {
            return Role.PASSWORD
        }

        if (AutofillFieldClassifier.hintsLookLikeUsername(field.autofillHints) &&
            !AutofillFieldClassifier.hintsLookLikeEmailOnly(field.autofillHints)
        ) {
            return Role.USERNAME
        }
        if (AutofillFieldClassifier.htmlLooksLikeUsername(
                field.htmlType, field.htmlName, field.htmlId, field.htmlAutocomplete
            ) && field.htmlType?.lowercase() != "email"
        ) {
            return Role.USERNAME
        }
        if (looksLikeUsernameId(field.idEntry)) return Role.USERNAME

        if (AutofillFieldClassifier.isUsernameInputType(field.inputType) ||
            field.htmlType?.lowercase() == "email" ||
            AutofillFieldClassifier.hintsLookLikeEmailOnly(field.autofillHints) ||
            AutofillFieldClassifier.hintsLookLikeUsername(field.autofillHints)
        ) {
            return Role.EMAIL
        }

        if (isGenericText(field)) return Role.TEXT
        return Role.IGNORE
    }

    private fun shouldIgnore(field: FieldSnapshot): Boolean {
        if (AutofillFieldClassifier.isNonTextHtmlType(field.htmlType)) return true
        val htmlType = field.htmlType?.lowercase()
        if (htmlType == "search" || htmlType == "url" || htmlType == "tel") return true
        if (field.inputType and TYPE_MASK_CLASS == TYPE_CLASS_PHONE) return true
        if (field.inputType and TYPE_TEXT_FLAG_MULTI_LINE != 0) return true
        val variation = field.inputType and TYPE_MASK_VARIATION
        if (field.inputType and TYPE_MASK_CLASS == TYPE_CLASS_TEXT) {
            when (variation) {
                TYPE_TEXT_VARIATION_URI,
                TYPE_TEXT_VARIATION_EMAIL_SUBJECT,
                TYPE_TEXT_VARIATION_SHORT_MESSAGE,
                TYPE_TEXT_VARIATION_LONG_MESSAGE,
                TYPE_TEXT_VARIATION_PERSON_NAME,
                TYPE_TEXT_VARIATION_POSTAL_ADDRESS,
                TYPE_TEXT_VARIATION_FILTER -> return true
            }
        }
        if (looksLikeSearch(field)) return true
        return false
    }

    private fun looksLikeSearch(field: FieldSnapshot): Boolean {
        val parts = listOfNotNull(
            field.idEntry, field.hint, field.contentDescription,
            field.htmlName, field.htmlId, field.htmlType,
        )
        return parts.any { AutofillFieldClassifier.looksLikeSearchIdentifier(it) }
    }

    private fun isOtpIdentifier(field: FieldSnapshot): Boolean {
        val parts = listOfNotNull(field.idEntry, field.hint, field.htmlName, field.htmlId)
        return parts.any { AutofillFieldClassifier.looksLikeOtpIdentifier(it) }
    }

    private fun looksLikeUsernameId(idEntry: String?): Boolean {
        if (idEntry.isNullOrBlank()) return false
        val compact = idEntry.lowercase().filter { it.isLetterOrDigit() }
        return compact == "username" ||
            compact == "user" ||
            compact == "userid" ||
            compact == "login" ||
            compact == "loginemail" ||
            compact.contains("username") ||
            compact == "email" ||
            compact.contains("userlogin")
    }

    private fun isGenericText(field: FieldSnapshot): Boolean {
        if (AutofillFieldClassifier.isPasswordInputType(field.inputType)) return false
        val cls = field.inputType and TYPE_MASK_CLASS
        if (cls == TYPE_CLASS_TEXT || field.inputType == 0) return true
        val htmlType = field.htmlType?.lowercase()
        return htmlType == "text" || htmlType == "email" || htmlType.isNullOrEmpty()
    }

    private fun keysWithRole(
        fields: List<FieldSnapshot>,
        roles: List<Role>,
        role: Role,
    ): List<String> =
        fields.indices.filter { roles[it] == role }.map { fields[it].key }

    /**
     * KeePassDX/Bitwarden heuristic: the text field immediately before the
     * first password is the username when the page set no hints.
     */
    private fun precedingIdentifier(
        fields: List<FieldSnapshot>,
        roles: List<Role>,
    ): List<String> {
        val passwordIndex = roles.indexOf(Role.PASSWORD)
        if (passwordIndex <= 0) return emptyList()
        for (i in (passwordIndex - 1) downTo 0) {
            when (roles[i]) {
                Role.USERNAME, Role.EMAIL, Role.TEXT -> return listOf(fields[i].key)
                Role.PASSWORD, Role.IGNORE -> continue
            }
        }
        return emptyList()
    }
}
