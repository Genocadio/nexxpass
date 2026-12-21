(function (root, factory) {
  const eligibility = factory();
  root.NexxPassFieldEligibility = eligibility;
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = eligibility;
  }
})(globalThis, function () {
  const ACCOUNT_CREATION_HINT =
    /\b(register|sign[\s_-]?up|create[-\s]?account|new[-\s]?password|confirm[-\s]?password|repeat[-\s]?password|retype[-\s]?password|reset[-\s]?password|forgot[-\s]?password|change[-\s]?password|old[-\s]?password|verify[-\s]?password)\b/i;
  const NON_LOGIN_HINT =
    /\b(search|query|filter|find|jump|browse|lookup|quick|channel|channels|people|member|members|message|messages|conversation|workspace|command|mention|thread|topic|coupon|promo|discount|billing|shipping|checkout|newsletter|contact|company|first[-\s]?name|last[-\s]?name|given[-\s]?name|family[-\s]?name|full[-\s]?name|display[-\s]?name|nickname|preferred[-\s]?name|profile|avatar|street|address|postal|zip|city|state|country|recipient|invite|share|comment|review|subject|department|organization|change[-\s]?username|new[-\s]?username)\b/i;
  const STRONG_USERNAME_HINT =
    /\b(username|userid|login|logon|sign[\s_-]?in)\b/i;
  const WEAK_USERNAME_HINT =
    /\b(user|account(?:id|name)?|identifier|email)\b/i;
  const OTP_HINT =
    /\b(otp|totp|hotp|2fa|two[-\s]?factor|two[-\s]?step|mfa|authenticator|verification[-\s]?code|verify[-\s]?code|security[-\s]?code|auth[-\s]?code|one[-\s]?time[-\s]?code|one[-\s]?time|passcode|token[-\s]?code|6[-\s]?digit|sms[-\s]?code|email[-\s]?code|confirmation[-\s]?code)\b/i;
  const OTP_EXCLUDE_HINT =
    /\b(cvc|cvv|csc|card|gift|device[-\s]?passcode|screen[-\s]?lock|unlock[-\s]?code|new[-\s]?passcode|confirm[-\s]?passcode|change[-\s]?passcode|atm|debit|credit|sim)\b/i;

  function value(input, property, attribute) {
    const attr = input?.getAttribute?.(attribute);
    return String(attr ?? input?.[property] ?? '').trim().toLowerCase();
  }

  function hintFor(input) {
    return [
      value(input, 'name', 'name'),
      value(input, 'id', 'id'),
      value(input, 'placeholder', 'placeholder'),
      value(input, '', 'aria-label'),
      value(input, '', 'data-testid')
    ].join(' ').replace(/[_-]+/g, ' ');
  }

  function otpHintFor(input) {
    return [
      hintFor(input),
      value(input, 'autocomplete', 'autocomplete')
    ].join(' ');
  }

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

  function hasOtpHint(input) {
    if (!input) return false;
    const hint = otpHintFor(input);
    if (OTP_EXCLUDE_HINT.test(hint)) return false;
    return OTP_HINT.test(hint);
  }

  function isOtpCandidate(input, options = {}) {
    if (!input || input.disabled || input.readOnly) return false;
    if (isSearchOrComboboxControl(input, options)) return false;

    const type = value(input, 'type', 'type') || 'text';
    if (!['text', 'tel', 'number', 'password'].includes(type)) return false;

    const autocomplete = value(input, 'autocomplete', 'autocomplete').split(/\s+/);
    if (autocomplete.includes('one-time-code')) return true;

    return hasOtpHint(input);
  }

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
    if (STRONG_USERNAME_HINT.test(hint)) return true;

    const hasLoginContext = Boolean(options.hasPasswordField || options.loginContext);
    if (!hasLoginContext) return false;

    return type === 'email' || type === 'tel' || WEAK_USERNAME_HINT.test(hint);
  }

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
    isSearchOrComboboxControl,
    hasOtpHint,
    isOtpCandidate,
    isUsernameCandidate,
    isLoginPasswordCandidate
  };
});
