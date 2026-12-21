package com.nexxserve.nexxpass.autofill

/**
 * Bitwarden / KeePassDX / 1Password-style login form detection.
 *
 * Suggestions and save prompts are offered only for a real login:
 * a password field, plus a username/email paired with it — or a lone
 * username/email on a two-step login page: focused, or, when a returning-user
 * flow prefills it and shows only a "Next" button, the screen's only one.
 * Search boxes, comments, names, addresses, OTP, and generic text are ignored.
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
    private const val TYPE_AUTOFILL_TEXT = 0x01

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
        /**
         * The nearest visible text label above or beside this field.
         *
         * The framework sets [hint] from `setHint()` and [contentDescription]
         * from the accessibility label, so a native app that labels its fields
         * with a separate `TextView` — which is the Android convention and how
         * a Material `TextInputLayout` is built — supplies neither. The walk in
         * [NexxPassAutofillService] fills this from the closest preceding
         * `TextView` so a labelled native field is as readable as a WebView one
         * with an `aria-label`.
         *
         * Never the field's own value: a box holding a card number must not be
         * classified by the card number already in it.
         */
        val visibleLabel: String? = null,
        val htmlType: String? = null,
        val htmlName: String? = null,
        val htmlId: String? = null,
        val htmlAutocomplete: String? = null,
        val isFocused: Boolean = false,
        /**
         * `View.AUTOFILL_TYPE_*` of the node, or 0 when the framework did not
         * type it. Month/year spinners arrive as `AUTOFILL_TYPE_LIST` (2) and
         * carry their choices in [autofillOptions]; they are collected so
         * [CardFormParser] can see them, and ignored here.
         */
        val autofillType: Int = 0,
        /** The node's `autofillOptions`, as strings. Empty for text fields. */
        val autofillOptions: List<String> = emptyList(),
        /**
         * Position of the node in the window tree (child index per level).
         * Used to group fields into forms — see [selectForm].
         */
        val path: List<Int> = emptyList(),
        /**
         * Web domain this field belongs to, inherited from the nearest
         * ancestor that declares one (WebView/Chrome expose it per node for
         * cross-origin frames). `null` for native app fields.
         */
        val webDomain: String? = null,
    )

    data class LoginSelection(
        val usernameKeys: List<String>,
        val passwordKeys: List<String>,
        /**
         * Every key that belongs to the selected form, including fields that
         * are neither username nor password (e.g. a "remember me" text field
         * inside the same container). Anything left out must not be filled.
         */
        val selectedKeys: List<String> = emptyList(),
    )

    /**
     * Bitwarden-style form selection: pick **one** form on the screen and
     * return only its fields.
     *
     * A page can hold several credential forms at once — a login form, a
     * signup form, a newsletter box, a change-password form. The flat
     * [select] would happily return every password field on the page, and the
     * autofill service would then pour the saved password into all of them
     * (signup fields included). Like Bitwarden, this entry point groups the
     * fields by their nearest common container so exactly one form is filled:
     *
     *  - a form is a node subtree that contains at least one password field;
     *  - the form containing the focused field wins;
     *  - otherwise the first form in tree order wins (deterministic);
     *  - a screen with no password at all falls back to the lone-identifier
     *    rule of [select] (two-step logins).
     *
     * Fields with no [FieldSnapshot.path] (callers that did not build the tree)
     * fall back to the flat [select] behaviour.
     */
    fun selectForm(fields: List<FieldSnapshot>): LoginSelection? {
        if (fields.isEmpty()) return null
        if (fields.all { it.path.isEmpty() }) {
            if (fields.any { isAccountSetupField(it) }) return null
            return select(fields)?.withSelectedKeys()
        }

        val roles = rolesFor(fields)
        val passwordPaths = fields.indices
            .filter { roles[it] == Role.PASSWORD }
            .map { fields[it].path }
        if (passwordPaths.isEmpty()) {
            // Two-step login: only the focused identifier, as in [select].
            if (fields.any { isAccountSetupField(it) }) return null
            return select(fields)?.withSelectedKeys()
        }

        // A form is identified by the *parent* of its password fields, so the
        // password fields themselves and their siblings share one key.
        val passwordParents = passwordPaths.map { it.dropLast(1) }
        if (passwordParents.any { it.isEmpty() }) {
            // A password field sitting directly under the window root: there is
            // no container to group by, so keep the flat behaviour.
            if (fields.any { isAccountSetupField(it) }) return null
            return select(fields)?.withSelectedKeys()
        }

        val allGroupKeys = fields.map { groupKeyOf(it.path, passwordParents) }
        val groupByPassword = fields.indices
            .filter { roles[it] == Role.PASSWORD }
            .groupBy { allGroupKeys[it] }
        // Signup and change-password forms are not logins: two or more password
        // boxes in one container, or a box whose own name says new/confirm/
        // change password.  Offering a saved login there fills every box with
        // the old password and is a false suggestion.
        val setupGroups = groupByPassword
            .filter { (_, indices) ->
                indices.size >= 2 || indices.any { isAccountSetupField(fields[it]) }
            }
            .keys
        val focusedIndex = fields.indexOfFirst { it.isFocused }
        if (focusedIndex >= 0 && allGroupKeys[focusedIndex] in setupGroups) return null

        val loginPasswordPaths = fields.indices
            .filter { roles[it] == Role.PASSWORD && allGroupKeys[it] !in setupGroups }
            .map { fields[it].path }
        if (loginPasswordPaths.isEmpty()) return null

        val loginPasswordParents = loginPasswordPaths.map { it.dropLast(1) }
        val groupKeys = fields.map { groupKeyOf(it.path, loginPasswordParents) }
        val passwordGroups = groupKeys.filter { it.isNotEmpty() }.toSet()
        if (passwordGroups.isEmpty()) return null

        val selectedKey = when {
            focusedIndex >= 0 && groupKeys[focusedIndex] in passwordGroups ->
                groupKeys[focusedIndex]
            passwordGroups.size == 1 -> passwordGroups.first()
            // Several forms, none focused: the first in tree order, so a
            // suggestion still appears and exactly one form is filled.
            else -> groupKeys.first { it in passwordGroups }
        }

        val group = fields.filterIndexed { index, _ -> groupKeys[index] == selectedKey }
        val selection = select(group) ?: return null
        return selection.copy(selectedKeys = group.map { it.key })
    }

    private fun LoginSelection.withSelectedKeys(): LoginSelection =
        if (selectedKeys.isEmpty()) {
            copy(selectedKeys = usernameKeys + passwordKeys)
        } else {
            this
        }

    /**
     * Deepest prefix of [path] that is also a prefix of some password field's
     * *parent* path. Empty when the field is not inside any credential form.
     */
    private fun groupKeyOf(path: List<Int>, passwordParents: List<List<Int>>): List<Int> {
        var key: List<Int> = emptyList()
        for (length in 1..path.size) {
            val prefix = path.subList(0, length)
            if (passwordParents.any { parent ->
                    parent.size >= length && parent.subList(0, length) == prefix
                }
            ) {
                key = prefix
            }
        }
        return key
    }

    /**
     * Classify every field, then apply Bitwarden's
     * `updateForMissingPasswordFields` pass.
     *
     * ## Why this exists
     *
     * [classify] only calls a field a password when the *type* says so
     * (`textPassword`), or when the HTML says so, or when its `autofillId`
     * carries a password term. Plenty of real sites ship a password box as a
     * plain `text` input labelled only by its placeholder or `<label>` — a
     * `<label>Password</label>` with no `autocomplete`, no `id` and no `name`
     * is the single most common way a login form escapes detection.
     *
     * Bitwarden records `hasPasswordTerms` on every view while walking the
     * tree, and promotes such a field to `PASSWORD` when the walk found no
     * password at all. This is that pass, at the point where the roles are
     * needed.
     *
     * The promotion is deliberately all-or-nothing: a *second* password field
     * on a screen that already has one is almost always a "confirm password"
     * on a signup form, and promoting it would let one saved credential fill
     * both boxes.
     */
    fun rolesFor(fields: List<FieldSnapshot>): List<Role> {
        val roles = fields.map { classify(it) }
        if (roles.any { it == Role.PASSWORD }) return roles
        return fields.mapIndexed { index, field ->
            if (promotablePasswordTerm(field)) Role.PASSWORD else roles[index]
        }
    }

    /**
     * Whether a field is a text box whose *name* says "password" and nothing
     * else disqualifies it.
     *
     * A field already recognised as a search box, an OTP box, a URL bar or any
     * non-text type is never promoted: "Search password" is a search box, and
     * turning it into a password field is how this pass would misfire.
     */
    private fun promotablePasswordTerm(field: FieldSnapshot): Boolean {
        if (isOtpIdentifier(field)) return false
        if (isAccountSetupField(field)) return false
        if (looksLikeSearch(field)) return false
        if (field.autofillType != 0 && field.autofillType != TYPE_AUTOFILL_TEXT) return false
        if (AutofillFieldClassifier.isNonTextHtmlType(field.htmlType)) return false
        val htmlType = field.htmlType?.lowercase()
        if (htmlType == "search" || htmlType == "url" || htmlType == "tel") return false
        if (field.inputType and TYPE_MASK_CLASS == TYPE_CLASS_PHONE) return false
        // A `<textarea>` cannot accept a password, and the autofill framework
        // rejects the whole response if a dataset tries. "Password notes" and
        // "password requirements" are multi-line by design, so without this
        // guard they would be promoted and the fill would silently fail.
        if (field.inputType and TYPE_TEXT_FLAG_MULTI_LINE != 0) return false
        return hasPasswordTerms(field)
    }

    /**
     * Whether any of the field's names carry a password term.
     *
     * Wider than the `classify` password checks on purpose: this is the
     * recovery path for fields that declare nothing but a label.
     */
    /**
     * Whether any of the field's names carry a password term.
     *
     * Wider than the `classify` password checks on purpose: this is the
     * recovery path for fields that declare nothing but a label.
     *
     * [FieldSnapshot.visibleLabel] is included because a native app that
     * labels its field with a static `TextView` says "Password" exactly as
     * often as a page sets a `placeholder`. It is safe here and only here: the
     * all-or-nothing rule in [rolesFor] means this runs when the screen has no
     * password at all, so there is no real password for a label to be mistaken
     * for. [classify] deliberately does not consult it.
     */
    fun hasPasswordTerms(field: FieldSnapshot): Boolean =
        AutofillFieldClassifier.looksLikePasswordIdentifier(field.idEntry) ||
            AutofillFieldClassifier.looksLikePasswordIdentifier(field.hint) ||
            AutofillFieldClassifier.looksLikePasswordIdentifier(field.contentDescription) ||
            AutofillFieldClassifier.looksLikePasswordIdentifier(field.visibleLabel) ||
            AutofillFieldClassifier.looksLikePasswordIdentifier(field.htmlName) ||
            AutofillFieldClassifier.looksLikePasswordIdentifier(field.htmlId) ||
            AutofillFieldClassifier.looksLikePasswordIdentifier(field.htmlAutocomplete)

    fun select(fields: List<FieldSnapshot>): LoginSelection? {
        if (fields.isEmpty()) return null
        // A screen with a new/confirm/change password box is a signup or a
        // password change, not a login. Offering a saved login there fills
        // every password box with the old password.
        if (fields.any { isAccountSetupField(it) }) return null
        val roles = rolesFor(fields)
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

        // Two-step login, no password anywhere on screen. A focused identifier
        // that reads as a login field is the first path; when *nothing* is
        // focused — which is exactly what a returning-user flow looks like:
        // the site prefills the email, shows only a "Next" button, and never
        // touches the caret — the screen's *only* identifier qualifies, same
        // evidence gate. Two or more identifiers are ambiguous (signup's
        // email + confirm email, profile forms), a bare email box with no
        // login evidence is still the newsletter it always was, and any
        // focused field that is not an identifier means the user is typing
        // somewhere else — the gate is the evidence, not the focus, but
        // focus still vetoes.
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
            return null
        }
        val identifiers = fields.indices.filter {
            roles[it] == Role.USERNAME || roles[it] == Role.EMAIL
        }
        if (identifiers.size == 1) {
            val field = fields[identifiers.single()]
            if (hasLoginEvidence(field)) {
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
            AutofillFieldClassifier.looksLikeLoginIdentifier(field.contentDescription) ||
            AutofillFieldClassifier.looksLikeLoginIdentifier(field.visibleLabel)

    fun classify(field: FieldSnapshot): Role {
        if (shouldIgnore(field)) return Role.IGNORE
        if (AutofillFieldClassifier.hintsLookLikeOtp(field.autofillHints)) return Role.IGNORE
        if (isOtpIdentifier(field)) return Role.IGNORE

        val passwordLike =
            AutofillFieldClassifier.isPasswordInputType(field.inputType) ||
                AutofillFieldClassifier.hintsLookLikePassword(field.autofillHints) ||
                AutofillFieldClassifier.htmlLooksLikePassword(
                    field.htmlType, field.htmlName, field.htmlId, field.htmlAutocomplete
                ) ||
                AutofillFieldClassifier.looksLikePasswordIdentifier(field.idEntry)
        if (passwordLike) {
            return if (isAccountSetupField(field)) Role.IGNORE else Role.PASSWORD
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
        // Spinners, dates and toggles are collected for [CardFormParser] but
        // are never credential fields, and a month dropdown is not a username.
        if (field.autofillType != 0 && field.autofillType != TYPE_AUTOFILL_TEXT) return true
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
            // A native "Search" heading above the box is a search field. The
            // label is only a veto here — it can rule a field out, never
            // promote one — so a section heading cannot invent a login.
            field.visibleLabel,
        )
        return parts.any { AutofillFieldClassifier.looksLikeSearchIdentifier(it) }
    }

    private fun isOtpIdentifier(field: FieldSnapshot): Boolean {
        val parts = listOfNotNull(
            field.idEntry, field.hint, field.htmlName, field.htmlId,
            field.contentDescription, field.visibleLabel, field.htmlAutocomplete
        )
        return parts.any { AutofillFieldClassifier.looksLikeOtpIdentifier(it) }
    }

    private val ACCOUNT_SETUP_PATTERN = Regex(
        "(new[\\s_-]?password|new[\\s_-]?passcode|new[\\s_-]?pin|" +
            "confirm[\\s_-]?password|confirm[\\s_-]?passcode|confirm[\\s_-]?pin|" +
            "password[\\s_-]?(confirm|repeat|retype)|repeat[\\s_-]?password|" +
            "retype[\\s_-]?password|create[\\s_-]?password|change[\\s_-]?password|" +
            "old[\\s_-]?password|reset[\\s_-]?password|" +
            "\\b(confirm|repeat|retype)\\b)"
    )

    /**
     * True when a field belongs to a signup or change-password form.
     *
     * Such forms are never logins: no saved credential may be suggested or
     * filled into them.  Only the field's own names are checked here; the
     * form-level check in [selectForm] also catches a plain password plus a
     * plain confirm box that carry no wording at all.
     */
    fun isAccountSetupField(field: FieldSnapshot): Boolean {
        val text = listOfNotNull(
            field.idEntry, field.hint, field.contentDescription, field.visibleLabel,
            field.htmlName, field.htmlId, field.htmlAutocomplete
        ).joinToString(" ").lowercase()
        if (text.isEmpty()) return false
        return ACCOUNT_SETUP_PATTERN.containsMatchIn(text)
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
