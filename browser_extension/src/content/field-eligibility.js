(function (root, factory) {
  const eligibility = factory();
  root.NexxPassFieldEligibility = eligibility;
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = eligibility;
  }
})(globalThis, function () {
  const ACCOUNT_CREATION_HINT =
    /\b(register|sign[\s_-]?up|create[-\s]?account|new[-\s]?password|confirm[-\s]?password|reset[-\s]?password|forgot[-\s]?password)\b/i;
  const NON_LOGIN_HINT =
    /\b(search|query|filter|find|jump|browse|lookup|quick|channel|channels|people|member|members|message|messages|conversation|workspace|command|mention|thread|topic|coupon|promo|discount|billing|shipping|checkout|newsletter|contact|company|first[-_\s]?name|last[-_\s]?name|given[-_\s]?name|family[-_\s]?name|street|address|postal|zip|city|state|country)\b/i;
  const STRONG_USERNAME_HINT =
    /\b(username|userid|login|logon|sign[\s_-]?in)\b/i;
  const WEAK_USERNAME_HINT =
    /\b(user|account(?:id|name)?|identifier|email)\b/i;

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

  function isUsernameCandidate(input, options = {}) {
    if (!input || input.disabled || input.readOnly || options.isAccountCreationForm) {
      return false;
    }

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

    const autocomplete = value(input, 'autocomplete', 'autocomplete').split(/\s+/);
    if (autocomplete.includes('new-password')) return false;

    const hint = hintFor(input);
    return !ACCOUNT_CREATION_HINT.test(hint);
  }

  return {
    isSearchOrComboboxControl,
    isUsernameCandidate,
    isLoginPasswordCandidate
  };
});
