/**
 * NexxPass content script: Field detection: finds login, sign-up/change-password, 2FA, card and
 * identity fields (including open shadow roots) and decides which get the
 * NexxPass icon.
 */

nexxpassMixin(class FormDetectorDetection {
  /**
   * Scan page (and open Shadow DOM trees) for login forms, 2FA/OTP inputs, payment card forms, and identity/address forms
   */
  scanForForms() {
    this._cleanupStaleOverlays();

    const forms = this._querySelectorAllDeep('form');
    forms.forEach(form => {
      this._analyzeForm(form);
    });

    // Standalone password fields (SPAs & Web Components without <form>)
    const passwordInputs = this._querySelectorAllDeep('input[type="password"]');
    passwordInputs.forEach(input => {
      if (!input._nexxpassOverlay && !this.detectedForms.has(input)) {
        this._analyzeStandalonePasswordField(input);
      }
    });

    // Standalone / email-first login inputs (e.g. multi-step sign-in)
    // Scope facts are computed once per scope per scan, not once per input
    // (that made a scan quadratic on pages with many fields).
    const scopeFacts = new Map();
    const factsFor = (scope) => {
      if (!scope) return { isAccountCreationForm: false, hasPasswordField: false };
      let facts = scopeFacts.get(scope);
      if (!facts) {
        const isAccountCreationForm = this._isAccountCreationForm(scope);
        const hasPasswordField = this._querySelectorAllDeep('input[type="password"]', scope)
          .some(el => this._isInputVisible(el) && this._isLoginPasswordCandidate(el, isAccountCreationForm));
        facts = { isAccountCreationForm, hasPasswordField };
        scopeFacts.set(scope, facts);
      }
      return facts;
    };
    const emailOrUserInputs = this._querySelectorAllDeep('input').filter(input => {
      const type = (input.getAttribute('type') || 'text').toLowerCase();
      if (!['text', 'email', 'tel'].includes(type)) return false;
      const form = input.form || this._closestDeep(input, 'form');
      const scope = form || this._closestDeep(input, 'fieldset, [role="form"], section, main');
      const { isAccountCreationForm, hasPasswordField } = factsFor(scope);
      return this._isUsernameCandidate(input, {
        hasPasswordField,
        loginContext: this._hasLoginFormContext(form),
        isAccountCreationForm
      });
    });
    emailOrUserInputs.forEach(input => {
      // Part of an address / contact form (no password): a profile field, not a login.
      if (this._profileFields?.has(input)) return;
      if (!input._nexxpassOverlay && this._isInputVisible(input) && !this._isOtpInput(input)) {
        const existing = Array.from(this.detectedForms.values()).find(
          f => f.usernameInputs?.includes(input)
        );
        if (existing) {
          this._attachAutofillOverlay(existing);
        } else {
          const scopeForm = input.form || this._closestDeep(input, 'form') || null;
          const scopeContainer = scopeForm || this._closestDeep(input, 'fieldset, [role="form"], section, main') || document;
          const siblingPasswords = this._querySelectorAllDeep('input[type="password"]', scopeContainer).filter(
            el => this._isInputVisible(el) && this._isLoginPasswordCandidate(el, this._isAccountCreationForm(scopeForm))
          );
          const fields = {
            formKind: 'login',
            usernameInputs: [input],
            passwordInputs: siblingPasswords,
            otpInputs: [],
            submitButton: (scopeForm && this._querySelectorDeep('button[type="submit"], input[type="submit"]', scopeForm)) || null,
            form: scopeForm
          };
          this.detectedForms.set(input, fields);
          this._attachAutofillOverlay(fields);
        }
      }
    });

    // Sign-up, reset and change-password fields: offer a generated password
    this._scanForNewPasswordFields();

    // Scan for 2FA / Authenticator OTP inputs
    this._scanForOtpFields();

    // Scan for Payment Card & Identity fields (even outside <form>)
    this._scanForCardAndIdentityFields();

    // Fields the user chose by hand win over detection (manual.js)
    this._applyFieldOverrides();
  }

  /** Page context for SignupDetect around one password field. */
  _newPasswordContext(field) {
    const form = field.form || this._closestDeep(field, 'form');
    const scope = form || this._closestDeep(field, 'fieldset, [role="form"], section, main') || document;
    const passwordFields = this._querySelectorAllDeep('input[type="password"]', scope).filter(
      el => el === field || (this._isInputVisible(el) && !this._isOtpInput(el))
    );
    const links = this._querySelectorAllDeep('a[href], label', scope).slice(0, 80);
    const hasTermsLink = links.some(el =>
      /\b(terms|privacy|conditions|agree|tos|policy)\b/i.test(`${el.textContent || ''} ${el.getAttribute('href') || ''}`)
    ) || this._querySelectorAllDeep('input[type="checkbox"]', scope).some(el =>
      /\b(terms|privacy|agree|tos|consent)\b/i.test(`${el.name || ''} ${el.id || ''} ${el.getAttribute('aria-label') || ''}`)
    );
    const hasNameField = this._querySelectorAllDeep('input', scope).some(el => {
      const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
      if (/\b(given-name|family-name|additional-name|name|nickname)\b/.test(ac)) return true;
      return /\b(first[\s_-]?name|last[\s_-]?name|full[\s_-]?name|given[\s_-]?name|family[\s_-]?name|surname)\b/i
        .test(`${el.name || ''} ${el.id || ''} ${el.placeholder || ''}`.replace(/([a-z])([A-Z])/g, '$1 $2'));
    });
    return {
      form,
      scope,
      passwordFields,
      isAccountCreationForm: this._isAccountCreationForm(form || (scope !== document ? scope : null)),
      hasTermsLink,
      hasNameField,
      url: window.location.href
    };
  }

  /**
   * Puts the NexxPass icon on password fields that set a password (sign-up,
   * reset, change form), where the menu offers a generated password.
   */
  _scanForNewPasswordFields() {
    if (typeof NexxPassSignupDetect === 'undefined') return;
    const passwordInputs = this._querySelectorAllDeep('input[type="password"]');
    for (const input of passwordInputs) {
      if (input._nexxpassOverlay) continue;
      if (!this._isInputVisible(input) || this._isOtpInput(input)) continue;
      const ctx = this._newPasswordContext(input);
      if (!NexxPassSignupDetect.isNewPasswordField(input, ctx)) continue;
      const targets = NexxPassSignupDetect.newPasswordTargets(ctx.passwordFields);
      if (!targets.includes(input)) continue;
      const currentInputs = ctx.passwordFields.filter(el => NexxPassSignupDetect.isCurrentPasswordField(el));
      // The new account's email field: offered the email saved in an identity.
      const emailInput = ctx.isAccountCreationForm && !currentInputs.length
        ? this._querySelectorAllDeep('input', ctx.scope).find(el => this._isInputVisible(el) &&
            ((el.getAttribute('type') || '').toLowerCase() === 'email' ||
             /\bemail\b/.test((el.getAttribute('autocomplete') || '').toLowerCase())))
        : null;
      const fields = {
        formKind: 'signup',
        newPasswordInputs: targets,
        // A change form's current-password field is what a saved login fills.
        passwordInputs: currentInputs,
        usernameInputs: emailInput ? [emailInput] : [],
        otpInputs: [],
        form: ctx.form || null
      };
      this._attachAutofillOverlay(fields, [targets[0]]);
    }
  }

  _isUsernameCandidate(input, options = {}) {
    if (this._isOtpInput(input) || this._isCardInput(input)) return false;
    const inSearchContainer = Boolean(
      options.inSearchContainer ||
      this._closestDeep(input, '[role="search"], [role="combobox"], search')
    );
    return NexxPassFieldEligibility.isUsernameCandidate(input, {
      ...options,
      inSearchContainer
    });
  }

  _isLoginPasswordCandidate(input, isAccountCreationForm = false) {
    return !this._isOtpInput(input) &&
      NexxPassFieldEligibility.isLoginPasswordCandidate(input, { isAccountCreationForm });
  }

  _isAccountCreationForm(form) {
    if (!form) return false;
    if (this._querySelectorAllDeep('input[type="password"]', form).some(input =>
      (input.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/).includes('new-password')
    )) {
      return true;
    }
    const formHint = [
      form.getAttribute?.('action') || '',
      form.id || '',
      form.getAttribute?.('name') || '',
      typeof form.className === 'string' ? form.className : ''
    ].join(' ').toLowerCase();
    if (/\b(register|sign[\s_-]?up|create[-\s]?account|reset[-\s]?password|forgot[-\s]?password)\b/.test(formHint) ||
        NexxPassFieldEligibility.INTL_SIGNUP_ACTION.test(formHint.replace(/[_-]+/g, ' '))) {
      return true;
    }
    const submitLabels = this._querySelectorAllDeep(
      'button[type="submit"], input[type="submit"]',
      form
    ).map(button => `${button.textContent || ''} ${button.value || ''}`).join(' ').toLowerCase();
    return /\b(create account|sign up|register|reset password|forgot password)\b/.test(submitLabels) ||
      NexxPassFieldEligibility.INTL_SIGNUP_ACTION.test(submitLabels.replace(/['’]/g, ' '));
  }

  _hasLoginFormContext(form) {
    if (!form || this._isAccountCreationForm(form)) return false;
    const formHint = [
      form.getAttribute?.('action') || '',
      form.id || '',
      form.getAttribute?.('name') || '',
      typeof form.className === 'string' ? form.className : ''
    ].join(' ').toLowerCase();
    if (/\b(login|logon|sign[\s_-]?in|auth|session)\b/.test(formHint)) return true;
    const submitLabels = this._querySelectorAllDeep(
      'button[type="submit"], input[type="submit"]',
      form
    ).map(button => `${button.textContent || ''} ${button.value || ''}`).join(' ').toLowerCase();
    return /\b(sign in|log in|continue to sign in)\b/.test(submitLabels) ||
      NexxPassFieldEligibility.INTL_LOGIN_ACTION.test(submitLabels.replace(/['’]/g, ' '));
  }

  _isSearchControl(input) {
    return NexxPassFieldEligibility.isSearchOrComboboxControl(input, {
      inSearchContainer: Boolean(this._closestDeep(input, '[role="search"], [role="combobox"], search'))
    });
  }

  _isOtpInput(input) {
    if (!input || this._isSearchControl(input)) return false;
    return NexxPassFieldEligibility.isOtpCandidate(input);
  }

  _isCardInput(input) {
    if (!input || input.disabled || input.readOnly) return false;
    const ac = (input.getAttribute('autocomplete') || '').toLowerCase();
    if (['cc-number', 'cc-name', 'cc-exp', 'cc-exp-month', 'cc-exp-year', 'cc-csc'].includes(ac)) {
      return true;
    }
    const hint = `${input.name || ''} ${input.id || ''} ${input.placeholder || ''} ${input.getAttribute('aria-label') || ''}`.toLowerCase();
    return /card[-_\s]?num|cc[-_\s]?num|cardnumber|card[-_\s]?holder|name[-_\s]?on[-_\s]?card/.test(hint);
  }

  /**
   * Scan for 2FA / Authenticator OTP inputs (single field or 6-box segmented inputs)
   */
  _scanForOtpFields() {
    const allInputs = this._querySelectorAllDeep('input').filter(
      el => this._isInputVisible(el)
    );

    // 1. Segmented multi-box OTP inputs (e.g. 6 adjacent maxlength="1" boxes).
    //    Boxes are grouped per form/container so unrelated boxes on the page are never merged.
    const segmentedInputs = new Set();
    const singleCharInputs = allInputs.filter(el => {
      if (this._isCardInput(el)) return false;
      const maxLen = parseInt(el.getAttribute('maxlength') || '0', 10);
      const type = (el.getAttribute('type') || 'text').toLowerCase();
      return maxLen === 1 && ['text', 'tel', 'number'].includes(type);
    });
    const groups = new Map();
    const nearestGroupContainer = (el) => {
      // Many OTP UIs wrap each digit box in its own div. Walk up until the
      // ancestor holds a full 4-8 box group instead of stopping at the parent.
      let node = el.parentElement;
      for (let depth = 0; node && depth < 4; depth++, node = node.parentElement) {
        const count = singleCharInputs.filter(b => node.contains(b)).length;
        if (count >= 4 && count <= 8) return node;
        if (count > 8) break;
      }
      return el.form || this._closestDeep(el, 'form, [role="form"], fieldset') || el.parentElement;
    };
    for (const el of singleCharInputs) {
      const container = nearestGroupContainer(el);
      if (!container) continue;
      if (!groups.has(container)) groups.set(container, []);
      groups.get(container).push(el);
    }
    for (const [container, boxes] of groups.entries()) {
      if (boxes.length < 4 || boxes.length > 8) continue;
      const hintParts = [];
      let scope = container;
      for (let depth = 0; scope && depth < 3; depth++, scope = scope.parentElement) {
        hintParts.push(
          scope.id || '',
          typeof scope.className === 'string' ? scope.className : '',
          scope.getAttribute?.('data-testid') || '',
          scope.getAttribute?.('aria-label') || ''
        );
      }
      const containerHint = hintParts.join(' ').toLowerCase();
      const hasSignal =
        boxes.some(el => this._isOtpInput(el)) ||
        /\b(otp|totp|2fa|mfa|verification|authenticator|one[-_\s]?time|security[_-]?code|auth[_-]?code)\b/.test(containerHint);
      if (!hasSignal) continue;
      if (boxes.some(el => el._nexxpassOverlay)) continue;
      boxes.forEach(el => segmentedInputs.add(el));
      const anchor = boxes[boxes.length - 1];
      const scopeForm = anchor.form || this._closestDeep(anchor, 'form') || null;
      const fields = {
        formKind: 'totp',
        usernameInputs: [],
        passwordInputs: [],
        otpInputs: boxes,
        submitButton: (scopeForm && this._querySelectorDeep('button[type="submit"], input[type="submit"]', scopeForm)) || null,
        form: scopeForm
      };
      this.detectedForms.set(anchor, fields);
      this._attachAutofillOverlay(fields, [anchor]);
    }

    // 2. Single OTP input fields
    for (const input of allInputs) {
      if (input._nexxpassOverlay || segmentedInputs.has(input)) continue;
      if (this._isOtpInput(input)) {
        const scopeForm = input.form || this._closestDeep(input, 'form') || null;
        const fields = {
          formKind: 'totp',
          usernameInputs: [],
          passwordInputs: [],
          otpInputs: [input],
          submitButton: (scopeForm && this._querySelectorDeep('button[type="submit"], input[type="submit"]', scopeForm)) || null,
          form: scopeForm
        };
        this.detectedForms.set(input, fields);
        this._attachAutofillOverlay(fields, [input]);
      }
    }
  }

  /**
   * Scan for Payment Card and Identity / Address forms
   */
  _scanForCardAndIdentityFields() {
    const allInputs = this._querySelectorAllDeep('input').filter(
      el => this._isInputVisible(el) && !el._nexxpassOverlay && !this._isSearchControl(el)
    );
    if (allInputs.length === 0) return;

    // autocomplete can carry a section and a purpose ("shipping street-address").
    const acTokens = (el) => (el.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/).filter(Boolean);
    // What a field is called: its name, id, placeholder, aria-label, and the
    // text of its own <label>s (many forms name fields "field_12" and say
    // what they are only in the label).
    const labelOf = (el) => {
      const own = [...(el.labels || [])].map(l => l.textContent || '');
      if (!own.length && el.id) {
        const root = el.getRootNode?.() || document;
        try {
          const esc = typeof CSS !== 'undefined' && typeof CSS.escape === 'function'
            ? CSS.escape(el.id) : el.id.replace(/"/g, '\\"');
          root.querySelectorAll?.(`label[for="${esc}"]`).forEach(l => own.push(l.textContent || ''));
        } catch (_) {}
      }
      const by = (el.getAttribute('aria-labelledby') || '').split(/\s+/).filter(Boolean)
        .map(id => (el.getRootNode?.() || document).getElementById?.(id)?.textContent || '');
      return [...own, ...by].join(' ');
    };
    const hintOf = (el) =>
      `${el.name || ''} ${el.id || ''} ${el.placeholder || ''} ${el.getAttribute('aria-label') || ''} ${el.getAttribute('data-testid') || ''} ${labelOf(el)}`
        .replace(/\s+/g, ' ').toLowerCase();
    const findInput = (pool, acList, regex, exclude = null) => pool.find(el => {
      if (acTokens(el).some(t => acList.includes(t))) return true;
      const hint = hintOf(el);
      return regex.test(hint) && !(exclude && exclude.test(hint));
    });
    // A field that is an email, a username or a second address line is never
    // the street ("Email address", "IP address", "Address line 2").
    const NOT_STREET = /mail|user|login|\bip\b|url|web|address[-_\s]?(2|two)\b|line[-_\s]?2|apt|suite|unit/;
    const STREET = /street|\baddress\b|address[-_\s]?(1|one)\b|address[-_\s]?line|\baddr\b/;
    // "Name" on its own is the full name; a first, last, user, company or
    // card name is not.
    const FULL_NAME = /full[-_\s]?name|your[-_\s]?name|(^|\s)name(\s|$)/;
    const NOT_FULL_NAME = /first|last|given|family|sur|middle|user|company|business|org|card|file|nick|display/;
    // Native and custom ARIA dropdowns (React Select, Radix, MUI) are filled too.
    const visibleSelects = (scope) => this._querySelectorAllDeep('select', scope).filter(el => this._isInputVisible(el));
    const visibleCustomSelects = (scope) =>
      this._querySelectorAllDeep('[role="combobox"], [aria-haspopup="listbox"]', scope).filter(
        el => el.tagName !== 'SELECT' && !el.disabled && el.getAttribute('aria-disabled') !== 'true' && this._isInputVisible(el)
      );

    // Payment Card detection (including standalone hosted payment iframes like
    // Stripe Elements / Braintree / Adyen / Shopify where cc-number, cc-exp,
    // and cc-csc live in separate sibling iframes).
    const inSubframe = window.self !== window.top;
    const allSelects = visibleSelects(document);
    const allCustomSelects = visibleCustomSelects(document);
    const cardNumberInput = findInput(allInputs, ['cc-number'], /card[-_\s]?num|cc[-_\s]?num|cardnumber/);
    const standaloneHolder = findInput(allInputs, ['cc-name'], /card[-_\s]?holder|name[-_\s]?on[-_\s]?card|cc[-_\s]?name/);
    const standaloneExp = findInput(allInputs, ['cc-exp'], /exp(ir|iry)?|mm\s*\/\s*yy/);
    const standaloneExpMonth = findInput([...allInputs, ...allSelects, ...allCustomSelects], ['cc-exp-month'], /exp[-_\s]?month/);
    const standaloneExpYear = findInput([...allInputs, ...allSelects, ...allCustomSelects], ['cc-exp-year'], /exp[-_\s]?year/);
    const standaloneCvc = findInput(allInputs, ['cc-csc'], /cvc|cvv|csc|security[-_\s]?code/);
    const hasStrongSubframeCard = inSubframe && Boolean(
      standaloneExp || standaloneCvc || standaloneHolder || (standaloneExpMonth && standaloneExpYear)
    );
    const cardAnchor = cardNumberInput ||
      (hasStrongSubframeCard ? (standaloneHolder || standaloneExp || standaloneCvc || standaloneExpMonth) : null) ||
      (!inSubframe && standaloneHolder && (standaloneExp || standaloneCvc) ? standaloneHolder : null);
    if (cardAnchor && !cardAnchor._nexxpassOverlay) {
      const scope = cardAnchor.form || this._closestDeep(cardAnchor, 'form, section, fieldset, div') || document.body;
      const scopedInputs = this._querySelectorAllDeep('input', scope).filter(
        el => this._isInputVisible(el)
      );
      const holderInput = findInput(scopedInputs, ['cc-name'], /card[-_\s]?holder|name[-_\s]?on[-_\s]?card|cc[-_\s]?name/) || standaloneHolder;
      const scopedSelects = visibleSelects(scope);
      const scopedCustomSelects = visibleCustomSelects(scope);
      const expInput = findInput(scopedInputs, ['cc-exp'], /exp(ir|iry)?|mm\s*\/\s*yy/) || standaloneExp;
      const expMonthInput = findInput([...scopedInputs, ...scopedSelects, ...scopedCustomSelects], ['cc-exp-month'], /exp[-_\s]?month/) || standaloneExpMonth;
      const expYearInput = findInput([...scopedInputs, ...scopedSelects, ...scopedCustomSelects], ['cc-exp-year'], /exp[-_\s]?year/) || standaloneExpYear;
      const cvcInput = findInput(scopedInputs, ['cc-csc'], /cvc|cvv|csc|security[-_\s]?code/) || standaloneCvc;

      const fields = {
        formKind: 'card',
        usernameInputs: [],
        passwordInputs: [],
        otpInputs: [],
        cardInputs: {
          cardNumber: cardNumberInput || null,
          cardholderName: holderInput || null,
          exp: expInput || null,
          expMonth: expMonthInput || null,
          expYear: expYearInput || null,
          cardCode: cvcInput || null
        },
        form: cardAnchor.form || scope
      };
      this.detectedForms.set(cardAnchor, fields);
      const iconTargets = [cardNumberInput, holderInput].filter(Boolean);
      this._attachAutofillOverlay(fields, iconTargets.length ? iconTargets : [cardAnchor]);
    }

    // Identity / address / contact detection. Only on strong signals: an
    // address (street or postcode), first and last name together, or two or
    // more fields the page itself labels with standard autocomplete values
    // (name, email, tel…). A lone email or phone field is not a profile form.
    const IDENTITY_AC = ['name', 'given-name', 'family-name', 'email', 'tel', 'street-address', 'address-line1',
      'address-line2', 'postal-code', 'address-level1', 'address-level2', 'organization', 'country', 'country-name'];
    const identityAcCount = (pool) => new Set(pool.flatMap(el => acTokens(el).filter(t => IDENTITY_AC.includes(t)))).size;
    const findAllInputs = (pool, acList, regex, exclude = null) => pool.filter(el => {
      if (acTokens(el).some(t => acList.includes(t))) return true;
      const hint = hintOf(el);
      return regex.test(hint) && !(exclude && exclude.test(hint));
    });
    const identityAnchors = [
      ...findAllInputs(allInputs, ['street-address', 'address-line1'], STREET, NOT_STREET),
      ...findAllInputs(allInputs, ['given-name'], /first[-_\s]?name|given[-_\s]?name/),
      ...findAllInputs(allInputs, ['name'], FULL_NAME, NOT_FULL_NAME),
      ...allInputs.filter(el => acTokens(el).some(t => IDENTITY_AC.includes(t)))
    ];
    const seenIdentityScopes = new Set();
    for (const anchorIdentity of identityAnchors) {
      if (!anchorIdentity || anchorIdentity._nexxpassOverlay) continue;
      const scope = anchorIdentity.form || this._closestDeep(anchorIdentity, 'form, section, fieldset, main, div') || document.body;
      if (seenIdentityScopes.has(scope)) continue;
      seenIdentityScopes.add(scope);
      const scopedInputs = this._querySelectorAllDeep('input', scope).filter(
        el => this._isInputVisible(el) && !this._isSearchControl(el)
      );
      const scopedSelects = visibleSelects(scope);
      const scopedCustomSelects = visibleCustomSelects(scope);
      const scopedFields = [...scopedInputs, ...scopedSelects, ...scopedCustomSelects];
      const scopedStreetInput = findInput(scopedInputs, ['street-address', 'address-line1'], STREET, NOT_STREET);
      const scopedFullNameInput = findInput(scopedInputs, ['name'], FULL_NAME, NOT_FULL_NAME);
      const scopedGivenNameInput = findInput(scopedInputs, ['given-name'], /first[-_\s]?name|given[-_\s]?name/);
      const scopedFamilyNameInput = findInput(scopedInputs, ['family-name'], /last[-_\s]?name|family[-_\s]?name|surname/);
      const scopedPostalInput = findInput(scopedInputs, ['postal-code'], /zip|postal|post[-_\s]?code/);
      const hasAddress = Boolean(scopedStreetInput || scopedPostalInput);
      const strong = hasAddress || Boolean(scopedGivenNameInput && scopedFamilyNameInput) ||
        identityAcCount(scopedFields) >= 2;
      if (!strong) continue;
      // Name + email + password is a sign-up form: that is offered the saved
      // email (inline menu), not a whole identity. With an address it is both.
      const hasPassword = scopedInputs.some(el => (el.getAttribute('type') || '').toLowerCase() === 'password');
      if (hasPassword && !hasAddress) continue;

      const fields = {
        formKind: 'identity',
        usernameInputs: [],
        passwordInputs: [],
        otpInputs: [],
        identityInputs: {
          fullName: scopedFullNameInput || null,
          givenName: scopedGivenNameInput || null,
          familyName: scopedFamilyNameInput || null,
          email: findInput(scopedInputs, ['email'], /e-?mail/) || null,
          phone: findInput(scopedInputs, ['tel'], /phone|mobile|\btel\b|telephone/) || null,
          streetAddress: scopedStreetInput || null,
          extendedAddress: findInput(scopedInputs, ['address-line2'], /address[-_\s]?2|apt|suite|unit/) || null,
          locality: findInput(scopedInputs, ['address-level2'], /city|town|locality/) || null,
          region: findInput(scopedFields, ['address-level1'], /state|province|region/) || null,
          postalCode: scopedPostalInput || null,
          country: findInput(scopedFields, ['country', 'country-name'], /country/) || null,
          company: findInput(scopedInputs, ['organization'], /company|org/) || null
        },
        form: anchorIdentity.form || scope
      };
      const anchorField = scopedStreetInput || scopedGivenNameInput || scopedFullNameInput ||
        Object.values(fields.identityInputs).find(el => el && el.tagName === 'INPUT') || anchorIdentity;
      // Its email / phone fields looked like a username to the login scan
      // (no password here): they belong to this form.
      this._profileFields = this._profileFields || new WeakSet();
      for (const el of Object.values(fields.identityInputs)) {
        if (!el) continue;
        this._profileFields.add(el);
        const meta = this.overlays.get(el);
        const login = meta?.fields || this.detectedForms.get(el);
        if (login?.formKind === 'login' && !login.passwordInputs?.length) {
          if (meta) this._removeOverlay(el, meta);
          this.detectedForms.delete(el);
        }
      }
      // Already known (its icon may be hidden by a setting): keep the first.
      if (anchorField._nexxpassOverlay || this.detectedForms.get(anchorField)?.formKind === 'identity') continue;
      this.detectedForms.set(anchorField, fields);
      this._attachAutofillOverlay(fields, [anchorField]);
    }
  }

  /**
   * Analyze a <form> element to detect login/OTP/card/identity fields (including Shadow DOM children)
   */
  _analyzeForm(form) {
    const fields = {
      formKind: 'login',
      usernameInputs: [],
      passwordInputs: [],
      otpInputs: [],
      submitButton: null,
      form: form
    };

    const isAccountCreationForm = this._isAccountCreationForm(form);
    const passwordInputs = this._querySelectorAllDeep('input[type="password"]', form).filter(
      el => this._isInputVisible(el) && this._isLoginPasswordCandidate(el, isAccountCreationForm)
    );
    if (passwordInputs.length === 0) {
      this.detectedForms.delete(form);
      return;
    }

    fields.passwordInputs = passwordInputs;

    const allInputs = this._querySelectorAllDeep('input', form);
    const passwordIndex = allInputs.indexOf(passwordInputs[0]);
    if (passwordIndex > 0) {
      const candidates = allInputs
        .slice(0, passwordIndex)
        .filter(el => this._isUsernameCandidate(el, {
          hasPasswordField: true,
          loginContext: this._hasLoginFormContext(form),
          isAccountCreationForm
        }) && this._isInputVisible(el));
      if (candidates.length > 0) {
        fields.usernameInputs = [candidates[candidates.length - 1]];
      }
    }

    const submitButton = this._querySelectorDeep('button[type="submit"], input[type="submit"]', form);
    if (submitButton) {
      fields.submitButton = submitButton;
    }

    if (fields.usernameInputs.length > 0 || fields.passwordInputs.length > 0) {
      this.detectedForms.set(form, fields);
      this._attachAutofillOverlay(fields);
    }
  }

  /**
   * Analyze a standalone password field (for SPAs and Web Components without <form>)
   */
  _analyzeStandalonePasswordField(passwordInput) {
    const form = passwordInput.form || this._closestDeep(passwordInput, 'form');
    const scope = form || this._closestDeep(passwordInput, 'fieldset, [role="form"], section, main');
    const isAccountCreationForm = this._isAccountCreationForm(scope);
    if (!this._isInputVisible(passwordInput) ||
        !this._isLoginPasswordCandidate(passwordInput, isAccountCreationForm)) return;
    const fields = {
      formKind: 'login',
      usernameInputs: [],
      passwordInputs: [passwordInput],
      otpInputs: [],
      submitButton: null,
      form: scope || null
    };

    const allInputs = this._querySelectorAllDeep('input', scope || document);
    const idx = allInputs.indexOf(passwordInput);
    for (let i = idx - 1; i >= 0; i--) {
      const el = allInputs[i];
      if (this._isUsernameCandidate(el, {
        hasPasswordField: true,
        loginContext: this._hasLoginFormContext(form),
        isAccountCreationForm
      }) && this._isInputVisible(el)) {
        fields.usernameInputs.push(el);
        break;
      }
    }

    this.detectedForms.set(passwordInput, fields);
    this._attachAutofillOverlay(fields);
  }

  _isInputVisible(input) {
    if (!input || !input.isConnected || input.disabled || input.readOnly ||
        (input.getAttribute('type') || '').toLowerCase() === 'hidden') return false;
    const style = window.getComputedStyle(input);
    if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) {
      return false;
    }
    // Also hidden through a parent (opacity, visibility, content-visibility).
    if (typeof input.checkVisibility === 'function' &&
        !input.checkVisibility({ opacityProperty: true, visibilityProperty: true, contentVisibilityAuto: true })) {
      return false;
    }
    const rect = input.getBoundingClientRect();
    if (rect.width < 32 || rect.height < 16) return false;
    // Parked off the page (left: -9999px and friends) where no one can scroll to it.
    if (rect.right + window.scrollX <= 0 || rect.bottom + window.scrollY <= 0) return false;
    return true;
  }
});
