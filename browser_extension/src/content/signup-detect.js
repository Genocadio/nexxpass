/**
 * Decides whether a password field SETS a password (sign-up, reset, change
 * form) so NexxPass can offer a generated one there, and generates it within
 * the field's own rules.
 *
 * Structural signals carry the decision so non-English pages work: the
 * autocomplete token, a password + confirm pair, a current-password sibling,
 * a terms link, name fields. Words only add weight. A field that is itself a
 * current password is never a new-password field.
 *
 * DOM-free apart from reading attributes, so it runs under node for tests.
 * content.js gathers the page context (other password fields in the scope,
 * links, name inputs) and passes it in.
 */
// @ts-check
(function (root, factory) {
  const api = factory();
  root.NexxPassSignupDetect = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(/** @type {any} */ (globalThis), function () {
  'use strict';

  const THRESHOLD = 100;
  const WEIGHTS = {
    newPasswordToken: 100, // autocomplete="new-password"
    newPasswordHint: 100, // the field calls itself new/confirm/create password
    confirmPair: 100, // 2+ non-current password fields in scope
    changeForm: 100, // a current-password sibling next to this field
    accountCreationForm: 60, // form action / id / submit label says sign up, register, reset
    termsLink: 40,
    nameField: 30,
    signupUrl: 40,
    passwordPolicy: 20 // minlength >= 8 or a pattern on the field
  };

  const CURRENT_PASSWORD_HINT =
    /\b(old|current|existing|previous)[\s_-]?(password|pass|pwd)\b|\bcurrent[\s_-]?pw\b/i;
  const NEW_PASSWORD_HINT =
    /\b(new|confirm|confirmation|repeat|retype|re[\s_-]?enter|verify|choose|create|set)[\s_-]?(password|pass|pwd)\b|\bpassword[\s_-]?(confirm|confirmation|repeat|again|2)\b/i;
  const SIGNUP_URL =
    /\/(sign[-_]?up|register|registration|join|create[-_]?account|new[-_]?account|enroll|onboarding|reset[-_]?password|password[-_]?reset|set[-_]?password|change[-_]?password)(\/|$|\?|#|\.)/i;

  /**
   * @param {FieldLike | null | undefined} input
   * @param {string} name
   * @returns {string} trimmed, lower-case
   */
  function attr(input, name) {
    return String(input?.getAttribute?.(name) ?? '').trim().toLowerCase();
  }

  /** @param {FieldLike | null | undefined} input */
  function autocompleteTokens(input) {
    return attr(input, 'autocomplete').split(/\s+/).filter(Boolean);
  }

  /** @param {FieldLike | null | undefined} input */
  function hintFor(input) {
    return [
      attr(input, 'name'),
      attr(input, 'id'),
      attr(input, 'placeholder'),
      attr(input, 'aria-label'),
      attr(input, 'data-testid'),
      String(input?.labelText || '').toLowerCase()
    ].join(' ').replace(/[_-]+/g, ' ');
  }

  /**
   * @param {FieldLike | null | undefined} input
   * @returns {input is FieldLike}
   */
  function isPasswordInput(input) {
    return Boolean(input) && attr(input, 'type') === 'password';
  }

  /**
   * The field asks for the password the user has now (login or change form).
   * @param {FieldLike | null | undefined} input
   * @returns {boolean}
   */
  function isCurrentPasswordField(input) {
    if (!isPasswordInput(input)) return false;
    const tokens = autocompleteTokens(input);
    if (tokens.includes('current-password')) return true;
    if (tokens.includes('new-password')) return false;
    return CURRENT_PASSWORD_HINT.test(hintFor(input));
  }

  /**
   * Scores whether `field` sets a new password.
   * ctx: {
   *   passwordFields: visible password inputs in the same form/scope (incl. field),
   *   isAccountCreationForm, hasTermsLink, hasNameField: booleans,
   *   url: page URL string
   * }
   * @param {FieldLike | null | undefined} field
   * @param {SignupContext} [ctx]
   * @returns {{ score: number, signals: string[] }}
   */
  function scoreNewPasswordField(field, ctx = {}) {
    if (!isPasswordInput(field) || field.disabled || field.readOnly) return { score: 0, signals: [] };
    if (isCurrentPasswordField(field)) return { score: 0, signals: ['current-password'] };

    /** @type {string[]} */
    const signals = [];
    let score = 0;
    /** @param {keyof typeof WEIGHTS} name */
    const add = (name) => {
      signals.push(name);
      score += WEIGHTS[name];
    };

    if (autocompleteTokens(field).includes('new-password')) add('newPasswordToken');
    if (NEW_PASSWORD_HINT.test(hintFor(field))) add('newPasswordHint');

    const others = (ctx.passwordFields || []).filter((el) => el && el !== field);
    const currentSiblings = others.filter(isCurrentPasswordField);
    const newSiblings = others.filter((el) => !isCurrentPasswordField(el));
    if (currentSiblings.length > 0) add('changeForm');
    if (newSiblings.length > 0) add('confirmPair');

    if (ctx.isAccountCreationForm) add('accountCreationForm');
    if (ctx.hasTermsLink) add('termsLink');
    if (ctx.hasNameField) add('nameField');
    if (ctx.url && SIGNUP_URL.test(String(ctx.url))) add('signupUrl');

    const minLength = Number.parseInt(attr(field, 'minlength'), 10);
    if ((Number.isFinite(minLength) && minLength >= 8) || attr(field, 'pattern')) add('passwordPolicy');

    return { score, signals };
  }

  /**
   * @param {FieldLike | null | undefined} field
   * @param {SignupContext} [ctx]
   */
  function isNewPasswordField(field, ctx) {
    return scoreNewPasswordField(field, ctx).score >= THRESHOLD;
  }

  /**
   * The fields a generated password goes into: the new + confirm fields of
   * the scope, never a current-password field.
   * @param {ReadonlyArray<FieldLike | null | undefined> | null | undefined} passwordFields
   * @returns {FieldLike[]}
   */
  function newPasswordTargets(passwordFields) {
    /** @type {FieldLike[]} */
    const out = [];
    for (const el of passwordFields || []) {
      if (isPasswordInput(el) && !isCurrentPasswordField(el)) out.push(el);
    }
    return out;
  }

  // --- Generation -------------------------------------------------------

  const LOWER = 'abcdefghijkmnopqrstuvwxyz'; // no l
  const UPPER = 'ABCDEFGHJKLMNPQRSTUVWXYZ'; // no I, O
  const DIGITS = '23456789'; // no 0, 1
  const SYMBOLS = '!@#$%^&*-_=+?';
  const DEFAULT_LENGTH = 20;
  const MIN_LENGTH = 8;
  const MAX_LENGTH = 64;

  /** @typedef {(n: number) => Uint8Array} RandomBytes */

  /** @type {RandomBytes} */
  function defaultRandomBytes(n) {
    const buf = new Uint8Array(n);
    globalThis.crypto.getRandomValues(buf);
    return buf;
  }

  /**
   * Unbiased index in [0, n) by rejection sampling.
   * @param {number} n
   * @param {RandomBytes} randomBytes
   * @returns {number}
   */
  function randomIndex(n, randomBytes) {
    const limit = Math.floor(256 / n) * n;
    for (;;) {
      const bytes = randomBytes(16);
      for (const b of bytes) {
        if (b < limit) return b % n;
      }
    }
  }

  /**
   * @param {number} length
   * @param {string[]} pools one character from each, the rest from all
   * @param {RandomBytes} randomBytes
   * @returns {string}
   */
  function buildPassword(length, pools, randomBytes) {
    const all = pools.join('');
    const chars = pools.map((pool) => pool[randomIndex(pool.length, randomBytes)]);
    while (chars.length < length) chars.push(all[randomIndex(all.length, randomBytes)]);
    for (let i = chars.length - 1; i > 0; i--) {
      const j = randomIndex(i + 1, randomBytes);
      [chars[i], chars[j]] = [chars[j], chars[i]];
    }
    return chars.join('');
  }

  /**
   * @param {string | undefined} pattern the field's HTML pattern attribute
   * @returns {RegExp | null}
   */
  function compilePattern(pattern) {
    if (!pattern) return null;
    for (const flags of ['v', 'u']) {
      try {
        return new RegExp(`^(?:${pattern})$`, flags);
      } catch (_) {
        // try the next flag set
      }
    }
    return null;
  }

  /**
   * A strong password that fits the field: within its minlength/maxlength and,
   * when it has one, its pattern. Returns null when the field cannot take a
   * password of at least MIN_LENGTH characters.
   * constraints: { minLength, maxLength, pattern } (any may be missing)
   * prefs: the user's choices from the menu's "Password options"; the
   * field's own rules win over them (a pattern that needs symbols gets them).
   * @param {PasswordConstraints} [constraints]
   * @param {RandomBytes} [randomBytes]
   * @param {GeneratorPrefs} [prefs]
   * @returns {string | null}
   */
  function generatePassword(constraints = {}, randomBytes = defaultRandomBytes, prefs = {}) {
    const max = constraints.maxLength;
    const maxLength = typeof max === 'number' && Number.isFinite(max) && max > 0 ? max : Infinity;
    const min = constraints.minLength;
    const minLength = typeof min === 'number' && Number.isFinite(min) ? min : 0;
    const wanted = typeof prefs.length === 'number' && Number.isFinite(prefs.length)
      ? Math.max(MIN_LENGTH, Math.min(MAX_LENGTH, Math.round(prefs.length)))
      : DEFAULT_LENGTH;
    let length = Math.max(wanted, minLength);
    if (length > maxLength) length = maxLength;
    if (length < MIN_LENGTH || length < minLength) return null;

    const pattern = compilePattern(constraints.pattern);
    const preferred = [
      LOWER,
      ...(prefs.upper === false ? [] : [UPPER]),
      ...(prefs.digits === false ? [] : [DIGITS]),
      ...(prefs.symbols === false ? [] : [SYMBOLS])
    ];
    const poolSets = [
      preferred,
      [LOWER, UPPER, DIGITS, SYMBOLS],
      [LOWER, UPPER, DIGITS],
      [LOWER, DIGITS],
      [LOWER, UPPER]
    ];
    for (const pools of poolSets) {
      if (pools.length > length) continue;
      for (let attempt = 0; attempt < 8; attempt++) {
        const candidate = buildPassword(length, pools, randomBytes);
        if (!pattern || pattern.test(candidate)) return candidate;
      }
    }
    return null;
  }

  /**
   * @param {FieldLike | null | undefined} input
   * @returns {PasswordConstraints}
   */
  function constraintsOf(input) {
    /** @param {string} name */
    const num = (name) => {
      const v = Number.parseInt(attr(input, name), 10);
      return Number.isFinite(v) && v > 0 ? v : undefined;
    };
    return {
      minLength: num('minlength'),
      maxLength: num('maxlength'),
      pattern: String(input?.getAttribute?.('pattern') ?? '') || undefined
    };
  }

  return {
    THRESHOLD,
    WEIGHTS,
    DEFAULT_LENGTH,
    MIN_LENGTH,
    MAX_LENGTH,
    isCurrentPasswordField,
    scoreNewPasswordField,
    isNewPasswordField,
    newPasswordTargets,
    generatePassword,
    constraintsOf
  };
});
