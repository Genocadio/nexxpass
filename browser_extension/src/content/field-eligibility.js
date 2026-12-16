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
    /\b(search|query|filter|coupon|promo|discount|billing|shipping|checkout|newsletter|contact|company|first[-_\s]?name|last[-_\s]?name|given[-_\s]?name|family[-_\s]?name|street|address|postal|zip|city|state|country)\b/i;
  const USERNAME_HINT =
    /\b(user(?:name)?|userid|login|logon|account(?:id|name)?|identifier|sign[\s_-]?in)\b/i;

  function value(input, property, attribute) {
    const attr = input?.getAttribute?.(attribute);
    return String(attr ?? input?.[property] ?? '').trim().toLowerCase();
  }

  function hintFor(input) {
    return [
      value(input, 'name', 'name'),
      value(input, 'id', 'id'),
      value(input, 'placeholder', 'placeholder'),
      value(input, '', 'aria-label')
    ].join(' ').replace(/[_-]+/g, ' ');
  }

  function isUsernameCandidate(input, options = {}) {
    if (!input || input.disabled || input.readOnly || options.isAccountCreationForm) {
      return false;
    }

    const type = value(input, 'type', 'type') || 'text';
    if (!['text', 'email', 'tel'].includes(type)) return false;

    const hint = hintFor(input);
    if (ACCOUNT_CREATION_HINT.test(hint) || NON_LOGIN_HINT.test(hint)) {
      return false;
    }

    const autocomplete = value(input, 'autocomplete', 'autocomplete').split(/\s+/);
    if (autocomplete.includes('username') || autocomplete.includes('webauthn')) {
      return true;
    }
    if (USERNAME_HINT.test(hint)) return true;

    const emailHint = /\bemail\b/.test(hint);
    return (type === 'email' || type === 'tel' || emailHint) &&
      Boolean(options.hasPasswordField || options.loginContext);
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

  return { isUsernameCandidate, isLoginPasswordCandidate };
});
