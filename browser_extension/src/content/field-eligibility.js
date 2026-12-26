// @ts-check
(function (root, factory) {
  const eligibility = factory();
  root.NexxPassFieldEligibility = eligibility;
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = eligibility;
  }
})(/** @type {any} */ (globalThis), function () {
  const ACCOUNT_CREATION_HINT =
    /\b(register|sign[\s_-]?up|create[-\s]?account|new[-\s]?password|confirm[-\s]?password|repeat[-\s]?password|retype[-\s]?password|reset[-\s]?password|forgot[-\s]?password|change[-\s]?password|old[-\s]?password|verify[-\s]?password)\b/i;
  const NON_LOGIN_HINT =
    /\b(search|query|filter|find|jump|browse|lookup|quick|channel|channels|people|member|members|message|messages|conversation|workspace|command|mention|thread|topic|coupon|promo|discount|billing|shipping|checkout|newsletter|contact|company|first[-\s]?name|last[-\s]?name|given[-\s]?name|family[-\s]?name|full[-\s]?name|display[-\s]?name|nickname|preferred[-\s]?name|profile|avatar|street|address|postal|zip|city|state|country|recipient|invite|share|comment|review|subject|department|organization|change[-\s]?username|new[-\s]?username)\b/i;
  // Login words beyond English, for field names, labels and buttons. Latin
  // scripts use word boundaries; other scripts can't (JavaScript's \b only
  // knows ASCII letters), so those match as plain substrings.
  const INTL_USERNAME_HINT = new RegExp(
    '(?<![\\p{L}\\p{N}])(benutzername|benutzer|anmeldename|utilisateur|identifiant|usuario|usuário|utente|nome utente|' +
    'gebruikersnaam|gebruiker|brukernavn|användarnamn|käyttäjätunnus|kullanıcı adı|nazwa użytkownika|' +
    'uživatelské jméno|felhasználónév)(?![\\p{L}\\p{N}])|логин|пользовател|имя пользователя|ユーザー名|ユーザid|用户名|使用者名稱|帐号|账号|帳號|아이디|사용자',
    'iu'
  );
  const INTL_EMAIL_HINT = new RegExp(
    '(?<![\\p{L}\\p{N}])(courriel|correo|adresse e mail|e mail adresse|telefon|téléphone|teléfono|telefono|handy|móvil|cellulare)(?![\\p{L}\\p{N}])|' +
    'почта|электронн|телефон|メール|電話|邮箱|邮件|手机|電子郵件|이메일|전화',
    'iu'
  );
  const INTL_LOGIN_ACTION = new RegExp(
    '(?<![\\p{L}\\p{N}])(connexion|se connecter|s identifier|anmelden|einloggen|anmeldung|iniciar sesión|iniciar sessão|acceder|entrar|' +
    'accedi|accesso|inloggen|aanmelden|logga in|logg inn|kirjaudu|giriş yap|zaloguj|přihlásit|bejelentkezés)(?![\\p{L}\\p{N}])|' +
    'войти|вход|ログイン|サインイン|登录|登入|로그인',
    'iu'
  );
  const INTL_SIGNUP_ACTION = new RegExp(
    '(?<![\\p{L}\\p{N}])(s inscrire|inscription|créer un compte|registrieren|registrierung|konto erstellen|registrarse|crear cuenta|' +
    'criar conta|registrati|crea account|registreren|account aanmaken|registrera|skapa konto|kayıt ol|zarejestruj|' +
    'zaregistrovat|regisztráció|réinitialiser|zurücksetzen|restablecer)(?![\\p{L}\\p{N}])|' +
    'регистрац|зарегистр|新規登録|会員登録|注册|註冊|회원가입',
    'iu'
  );
  const STRONG_USERNAME_HINT =
    /\b(username|userid|login|logon|sign[\s_-]?in)\b/i;
  const WEAK_USERNAME_HINT =
    /\b(user|account(?:id|name)?|identifier|email)\b/i;
  const OTP_HINT =
    /\b(otp|totp|hotp|2fa|two[-\s]?factor|two[-\s]?step|mfa|authenticator|verification[-\s]?code|verify[-\s]?code|security[-\s]?code|auth[-\s]?code|one[-\s]?time[-\s]?code|one[-\s]?time|passcode|token[-\s]?code|6[-\s]?digit|sms[-\s]?code|email[-\s]?code|confirmation[-\s]?code)\b/i;
  const OTP_EXCLUDE_HINT =
    /\b(cvc|cvv|csc|card|gift|device[-\s]?passcode|screen[-\s]?lock|unlock[-\s]?code|new[-\s]?passcode|confirm[-\s]?passcode|change[-\s]?passcode|atm|debit|credit|sim)\b/i;

  /**
   * An attribute, else the same-named DOM property, trimmed and lower-case.
   * @param {FieldLike | null | undefined} input
   * @param {string} property '' for attributes with no property
   * @param {string} attribute
   * @returns {string}
   */
  function value(input, property, attribute) {
    const attr = input?.getAttribute?.(attribute);
    const prop = input && property ? /** @type {Record<string, unknown>} */ (/** @type {unknown} */ (input))[property] : undefined;
    return String(attr ?? prop ?? '').trim().toLowerCase();
  }

  /** @param {FieldLike | null | undefined} input */
  function hintFor(input) {
    return [
      value(input, 'name', 'name'),
      value(input, 'id', 'id'),
      value(input, 'placeholder', 'placeholder'),
      value(input, '', 'aria-label'),
      value(input, '', 'data-testid')
    ].join(' ').replace(/[_-]+/g, ' ');
  }

  /** @param {FieldLike | null | undefined} input */
  function otpHintFor(input) {
    return [
      hintFor(input),
      value(input, 'autocomplete', 'autocomplete')
    ].join(' ');
  }

  /**
   * @param {FieldLike | null | undefined} input
   * @param {EligibilityOptions} [options]
   * @returns {boolean}
   */
  function isSearchOrComboboxControl(input, options = {}) {
    if (!input) return false;
    if (options.inSearchContainer) return true;

    const type = value(input, 'type', 'type');
    if (type === 'search') return true;

    const role = value(input, '', 'role');
    if (role === 'searchbox' || role === 'combobox' || role === 'spinbutton') {
      return true;
    }

    const ariaAutocomplete = value(input, '', 'aria-autocomplete');
    if (ariaAutocomplete === 'list' || ariaAutocomplete === 'both') {
      return true;
    }

    const ariaHasPopup = value(input, '', 'aria-haspopup');
    if (ariaHasPopup === 'listbox' || ariaHasPopup === 'menu' || ariaHasPopup === 'tree') {
      return true;
    }

    const inputMode = value(input, '', 'inputmode');
    const enterKeyHint = value(input, '', 'enterkeyhint');
    if (inputMode === 'search' || enterKeyHint === 'search') {
      return true;
    }

    return false;
  }

  /**
   * @param {FieldLike | null | undefined} input
   * @returns {boolean}
   */
  function hasOtpHint(input) {
    if (!input) return false;
    const hint = otpHintFor(input);
    if (OTP_EXCLUDE_HINT.test(hint)) return false;
    return OTP_HINT.test(hint);
  }

  /**
   * @param {FieldLike | null | undefined} input
   * @param {EligibilityOptions} [options]
   * @returns {boolean}
   */
  function isOtpCandidate(input, options = {}) {
    if (!input || input.disabled || input.readOnly) return false;
    if (isSearchOrComboboxControl(input, options)) return false;

    const type = value(input, 'type', 'type') || 'text';
    if (!['text', 'tel', 'number', 'password'].includes(type)) return false;

    const autocomplete = value(input, 'autocomplete', 'autocomplete').split(/\s+/);
    if (autocomplete.includes('one-time-code')) return true;

    return hasOtpHint(input);
  }

  /**
   * @param {FieldLike | null | undefined} input
   * @param {EligibilityOptions} [options]
   * @returns {boolean}
   */
  function isUsernameCandidate(input, options = {}) {
    if (!input || input.disabled || input.readOnly || options.isAccountCreationForm) {
      return false;
    }
    if (isOtpCandidate(input, options)) return false;

    const type = value(input, 'type', 'type') || 'text';
    if (!['text', 'email', 'tel'].includes(type)) return false;

    if (isSearchOrComboboxControl(input, options)) {
      return false;
    }

    const hint = hintFor(input);
    if (ACCOUNT_CREATION_HINT.test(hint) || NON_LOGIN_HINT.test(hint)) {
      return false;
    }

    const autocomplete = value(input, 'autocomplete', 'autocomplete').split(/\s+/);
    if (autocomplete.includes('username') || autocomplete.includes('webauthn')) {
      return true;
    }
    if (STRONG_USERNAME_HINT.test(hint) || INTL_USERNAME_HINT.test(hint)) return true;

    const hasLoginContext = Boolean(options.hasPasswordField || options.loginContext);
    if (!hasLoginContext) return false;

    return type === 'email' || type === 'tel' || WEAK_USERNAME_HINT.test(hint) || INTL_EMAIL_HINT.test(hint);
  }

  /**
   * @param {FieldLike | null | undefined} input
   * @param {EligibilityOptions} [options]
   * @returns {boolean}
   */
  function isLoginPasswordCandidate(input, options = {}) {
    if (!input || input.disabled || input.readOnly || options.isAccountCreationForm) {
      return false;
    }
    if ((value(input, 'type', 'type') || 'text') !== 'password') return false;
    if (isOtpCandidate(input, options)) return false;

    const autocomplete = value(input, 'autocomplete', 'autocomplete').split(/\s+/);
    if (autocomplete.includes('new-password')) return false;

    const hint = hintFor(input);
    return !ACCOUNT_CREATION_HINT.test(hint);
  }

  return {
    INTL_USERNAME_HINT,
    INTL_EMAIL_HINT,
    INTL_LOGIN_ACTION,
    INTL_SIGNUP_ACTION,
    isSearchOrComboboxControl,
    hasOtpHint,
    isOtpCandidate,
    isUsernameCandidate,
    isLoginPasswordCandidate
  };
});
