package com.nexxserve.nexxpass.autofill

/**
 * Decides which fields NexxPass is willing to offer credentials for.
 *
 * This is deliberately free of `android.*` imports so it can be unit-tested on
 * the JVM.  The `android.view.InputType` constants below are mirrored as plain
 * literals for that reason (they are compile-time constants in the framework and
 * have not changed since API 3).
 *
 * ## Why the input types are compared exactly
 *
 * `TYPE_TEXT_VARIATION_*` values are *not* independent bit flags — they are
 * packed into the `TYPE_MASK_VARIATION` (0x00000ff0) field and increment by
 * `0x10`.  Testing them with `inputType and TYPE_TEXT_VARIATION_PASSWORD != 0`
 * therefore matches every variation that happens to share a bit with the
 * constant, which for `textPassword` (0x80) is most of them:
 *
 * | variation                  | value | shares a bit with     |
 * |----------------------------|-------|-----------------------|
 * | `textUri` (browser bars)   | 0x10  | `numberPassword` 0x10 |
 * | `textEmailAddress`         | 0x20  | `textWebPassword`0xe0 |
 * | `textShortMessage`         | 0x40  | `textWebPassword`0xe0 |
 * | `textPersonName`           | 0x60  | `textWebPassword`0xe0 |
 * | `textVisiblePassword`      | 0x90  | `textPassword` 0x80   |
 * | `textWebEditText`          | 0xa0  | `textPassword` 0x80   |
 * | `textFilter` (search bars) | 0xb0  | `textPassword` 0x80   |
 * | `textPhonetic`             | 0xc0  | `textPassword` 0x80   |
 * | `textWebEmailAddress`      | 0xd0  | `textPassword` 0x80   |
 *
 * Taken together, *every* text variation except `textNormal` was classified as a
 * password field, so the service offered credentials on essentially any
 * `EditText` that did not use the default input type — search bars
 * (`textFilter`) and address bars (`textUri`) included.
 *
 * Comparisons must be exact and scoped to the input class
 * (`TYPE_CLASS_TEXT` / `TYPE_CLASS_NUMBER`).
 */
internal object AutofillFieldClassifier {

    // --- Mirrors of android.view.InputType ---
    private const val TYPE_MASK_CLASS = 0x0000000f
    private const val TYPE_MASK_VARIATION = 0x00000ff0

    private const val TYPE_CLASS_TEXT = 0x00000001
    private const val TYPE_CLASS_NUMBER = 0x00000002

    private const val TYPE_TEXT_VARIATION_EMAIL_ADDRESS = 0x00000020
    private const val TYPE_TEXT_VARIATION_PASSWORD = 0x00000080
    private const val TYPE_TEXT_VARIATION_VISIBLE_PASSWORD = 0x00000090
    private const val TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS = 0x000000d0
    private const val TYPE_TEXT_VARIATION_WEB_PASSWORD = 0x000000e0

    private const val TYPE_NUMBER_VARIATION_PASSWORD = 0x00000010

    /**
     * True only for input types that actually obscure text.
     *
     * `textFilter` (search bars), `textUri` (browser address bars),
     * `textEmailAddress`, `textWebEditText` and friends must all be excluded.
     */
    fun isPasswordInputType(inputType: Int): Boolean {
        val variation = inputType and TYPE_MASK_VARIATION
        return when (inputType and TYPE_MASK_CLASS) {
            TYPE_CLASS_TEXT ->
                variation == TYPE_TEXT_VARIATION_PASSWORD ||
                    variation == TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                    variation == TYPE_TEXT_VARIATION_WEB_PASSWORD
            TYPE_CLASS_NUMBER -> variation == TYPE_NUMBER_VARIATION_PASSWORD
            else -> false
        }
    }

    /**
     * True only for input types that are unambiguously an account identifier:
     * email addresses.  Plain `text` is *not* enough — that describes every
     * search box, comment field and note in existence.
     *
     * `textPersonName` is deliberately excluded: a vault holds no name data, so
     * offering to fill a saved *username* into a "Full name" field only puts the
     * wrong value in the wrong box.  Identifier fields that are plain text are
     * still recognised by their hint, idEntry or content description.
     */
    fun isUsernameInputType(inputType: Int): Boolean {
        if (isPasswordInputType(inputType)) return false
        if (inputType and TYPE_MASK_CLASS != TYPE_CLASS_TEXT) return false
        return when (inputType and TYPE_MASK_VARIATION) {
            TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
            TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS -> true
            else -> false
        }
    }

    /**
     * HTML `autocomplete` tokens that identify a username/email field.
     */
    private val USERNAME_AUTOCOMPLETE = listOf("username", "email")

    /**
     * Whether an `inputType` declares an email address.
     *
     * Wider than [isUsernameInputType] on purpose: a plain `textEmailAddress`
     * box is as much a personal-detail field as a login field, and
     * [IdentityFieldClassifier] needs to tell it apart from a `text` box that
     * merely happens to sit on a checkout page.
     */
    fun isEmailInputType(inputType: Int): Boolean =
        inputType and TYPE_MASK_CLASS == TYPE_CLASS_TEXT &&
            (inputType and TYPE_MASK_VARIATION) in EMAIL_INPUT_VARIATIONS

    private val EMAIL_INPUT_VARIATIONS = listOf(
        TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
        TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS,
    )

    /** The HTML autocomplete token vocabulary for secrets (spec-defined words). */
    private val PASSWORD_AUTOCOMPLETE = listOf("password", "passwd", "pwd")

    /**
     * Tokens that identify a secret on their own, matched after separators are
     * stripped so `pass code` and `passcode` compare equal.
     */
    private val PASSWORD_TOKENS =
        listOf("password", "passwd", "passcode", "passphrase", "pwd")

    /**
     * Tokens that only identify a secret when they stand alone as a word.
     *
     * `pass` must match "pass" but not "passenger", "passport" or "bypass".
     * Standalone `pin` is **not** treated as a login password — that is how
     * OTP / PIN-entry fields were mistaken for passwords.
     */
    private val WEAK_PASSWORD_TOKENS = listOf("pass")

    private val WEAK_PASSWORD_PATTERNS =
        WEAK_PASSWORD_TOKENS.map { Regex("(^|[^a-z0-9])$it([^a-z0-9]|$)") }

    /**
     * True when an id, hint, content description or HTML attribute names a
     * secret.
     */
    fun looksLikePasswordIdentifier(value: String?): Boolean {
        if (value.isNullOrBlank()) return false
        val raw = value.lowercase()
        val compact = raw.filter { it.isLetterOrDigit() }
        if (PASSWORD_TOKENS.any { compact.contains(it) }) return true
        return WEAK_PASSWORD_PATTERNS.any { it.containsMatchIn(raw) }
    }

    /**
     * True when an HTML `<input>` / `<textarea>` carries explicit evidence of
     * being a password field.
     */
    fun htmlLooksLikePassword(
        type: String?,
        name: String?,
        id: String?,
        autocomplete: String?
    ): Boolean {
        if (type?.lowercase() == "password") return true
        if (PASSWORD_AUTOCOMPLETE.any { autocomplete?.lowercase()?.contains(it) == true }) return true
        if (looksLikePasswordIdentifier(name)) return true
        if (looksLikePasswordIdentifier(id)) return true
        return false
    }

    /**
     * True when an HTML `<input>` / `<textarea>` carries explicit evidence of
     * being a username/email field.
     *
     * Note the absence of a bare `type == "text"` case: `<input type="text">` is
     * what a web search box looks like (`<input type="text" name="q">`), so it
     * must not be treated as a credential field on its own.
     */
    fun htmlLooksLikeUsername(
        type: String?,
        name: String?,
        id: String?,
        autocomplete: String?
    ): Boolean {
        val htmlType = type?.lowercase()
        if (htmlType == "password") return false
        if (htmlType == "email") return true
        if (USERNAME_AUTOCOMPLETE.any { autocomplete?.lowercase()?.contains(it) == true }) return true
        if (USERNAME_AUTOCOMPLETE.any { name?.lowercase()?.contains(it) == true }) return true
        if (USERNAME_AUTOCOMPLETE.any { id?.lowercase()?.contains(it) == true }) return true
        if (name?.lowercase()?.contains("login") == true || id?.lowercase()?.contains("login") == true) return true
        return false
    }

    /**
     * True when an HTML field looks like either half of a credential pair.
     */
    fun htmlLooksLikeCredentialField(
        type: String?,
        name: String?,
        id: String?,
        autocomplete: String?
    ): Boolean =
        htmlLooksLikePassword(type, name, id, autocomplete) ||
            htmlLooksLikeUsername(type, name, id, autocomplete)

    // Lowercased substrings of the Android AutofillHints / HTML autocomplete
    // tokens that identify a secret. OTP is handled separately — filling a
    // saved password into an SMS code box is the wrong behaviour.
    private val PASSWORD_HINT_FRAGMENTS =
        listOf("password", "passwd", "passcode", "pwd")

    private val USERNAME_HINT_FRAGMENTS = listOf("username")

    private val EMAIL_HINT_FRAGMENTS = listOf("email")

    private val OTP_HINT_FRAGMENTS = listOf(
        "onetimecode", "otp", "totp", "2facode", "smscode",
        "verificationcode", "mfacode", "twofactor", "twofa", "authcode",
        "securitycode", "authenticatorcode", "confirmationcode", "emailcode"
    )

    fun hintsLookLikePassword(hints: Array<out String>?): Boolean = hints
        ?.any { hint -> PASSWORD_HINT_FRAGMENTS.any { normaliseHint(hint).contains(it) } } == true

    fun hintsLookLikeUsername(hints: Array<out String>?): Boolean = hints
        ?.any { hint ->
            val n = normaliseHint(hint)
            USERNAME_HINT_FRAGMENTS.any { n.contains(it) } || EMAIL_HINT_FRAGMENTS.any { n.contains(it) }
        } == true

    fun hintsLookLikeEmailOnly(hints: Array<out String>?): Boolean {
        if (hints.isNullOrEmpty()) return false
        val hasEmail = hints.any { EMAIL_HINT_FRAGMENTS.any { frag -> normaliseHint(it).contains(frag) } }
        val hasUsername = hints.any { USERNAME_HINT_FRAGMENTS.any { frag -> normaliseHint(it).contains(frag) } }
        return hasEmail && !hasUsername
    }

    fun hintsLookLikeOtp(hints: Array<out String>?): Boolean = hints
        ?.any { hint -> OTP_HINT_FRAGMENTS.any { normaliseHint(hint).contains(it) } } == true

    fun looksLikeOtpIdentifier(value: String?): Boolean {
        if (value.isNullOrBlank()) return false
        val compact = value.lowercase().filter { it.isLetterOrDigit() }
        return OTP_HINT_FRAGMENTS.any { compact.contains(it) } ||
            compact.contains("onetime") ||
            compact == "otp" ||
            compact == "totp"
    }

    // ------------------------------------------------------------------ //
    // "Is this really a login field?" evidence
    // ------------------------------------------------------------------ //

    /**
     * Tokens that identify a field as a *login* identifier.
     *
     * `email`, `mail` and `name` are deliberately absent.  A newsletter box, a
     * contact form, a "get 10% off" popup and a login form all label their text
     * box "email"; that is exactly the ambiguity that made the service offer
     * credentials on ordinary text fields.  `username` / `login` / `identifier`
     * / `account` / `user` are words only a credential form uses.
     */
    private val LOGIN_IDENTIFIER_TOKENS =
        listOf("username", "userid", "userlogin", "login", "signin", "identifier")

    /**
     * Words that turn a lone "username" / "account" box into a profile, settings
     * or banking field rather than a login identifier.  A "change username"
     * box, a display-name field and an account-number field must never invite
     * a saved login into them.
     */
    private val LOGIN_IDENTIFIER_REJECT = listOf(
        "change", "new", "current", "display", "profile", "nickname",
        "recipient", "accountnumber", "accountno", "iban", "routing",
        "holder", "company", "organization", "newsletter", "contact",
        "subject", "message", "invite", "search"
    )

    /**
     * True when an id, hint or content description names a login identifier.
     *
     * Used only to decide whether a *lone* identifier field (one with no
     * password beside it) is worth a suggestion — see [LoginFormParser].
     */
    fun looksLikeLoginIdentifier(value: String?): Boolean {
        if (value.isNullOrBlank()) return false
        val compact = value.lowercase().filter { it.isLetterOrDigit() }
        if (compact.isEmpty()) return false
        if (LOGIN_IDENTIFIER_REJECT.any { compact.contains(it) }) return false
        if (LOGIN_IDENTIFIER_TOKENS.any { compact.contains(it) }) return true
        if (compact == "user") return true
        return compact == "account" ||
            compact == "accountemail" ||
            compact == "accountid" ||
            compact == "accountname" ||
            compact == "accountusername"
    }

    /**
     * Android `autofillHints` values that explicitly declare a login identifier.
     *
     * `AUTOFILL_HINT_EMAIL_ADDRESS` is excluded on purpose: it is the single most
     * commonly mis-declared hint (newsletter and contact forms set it too), so it
     * cannot on its own justify a suggestion.
     */
    private val LOGIN_HINT_FRAGMENTS = listOf("username")

    fun hintsDeclareLoginIdentifier(hints: Array<out String>?): Boolean = hints
        ?.any { hint -> LOGIN_HINT_FRAGMENTS.any { normaliseHint(hint).contains(it) } } == true

    /** HTML `autocomplete` tokens that declare a login identifier. */
    private val LOGIN_AUTOCOMPLETE = listOf("username")

    fun htmlAutocompleteDeclaresLoginIdentifier(autocomplete: String?): Boolean =
        autocomplete != null &&
            LOGIN_AUTOCOMPLETE.any { autocomplete.lowercase().contains(it) }

    fun looksLikeSearchIdentifier(value: String?): Boolean {
        if (value.isNullOrBlank()) return false
        val compact = value.lowercase().filter { it.isLetterOrDigit() }
        return compact.contains("search") || compact == "q" || compact == "query"
    }

    /**
     * Lowercase the hint and drop separators so the camel-case Android form
     * ("oneTimeCode") and the hyphenated HTML form ("one-time-code") compare
     * equal.
     */
    private fun normaliseHint(hint: String): String =
        hint.lowercase().filter { it.isLetterOrDigit() }

    /**
     * HTML `type` values that are never text-entry fields, and so must never be
     * offered a credential or counted as fillable.
     */
    private val NON_TEXT_HTML_TYPES =
        setOf("submit", "button", "hidden", "image", "reset", "checkbox", "radio", "file")

    fun isNonTextHtmlType(type: String?): Boolean = type != null && type in NON_TEXT_HTML_TYPES
}
