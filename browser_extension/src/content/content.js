/**
 * NexxPass Content Script
 *
 * Runs on every web page. Responsible for:
 * - Detecting login, 2FA/OTP, payment card, and identity forms (including SPAs & multi-step logins)
 * - Rendering in-page auto-suggestion icons with real-time Vault Locked red dot indicator
 * - Displaying in-page autofill popover (Passkeys, Logins, live 2FA TOTP codes, Cards, Identities)
 * - Capturing submitted Logins (with multi-step username memory & custom fields), Cards, and Identities
 * - Detecting & capturing 2FA Authenticator setup keys (otpauth:// URIs, QR codes, Base32 setup keys)
 * - Coordinating WebAuthn passkey registration, authentication, and conditional UI ceremonies
 */

const SPLIT_LOGIN_STORAGE_KEY = '__nexxpass_split_login_v1';
const RECENT_TOTP_STORAGE_KEY = '__nexxpass_recent_totp_v1';
const OBSERVED_FORM_ATTRIBUTES = [
  'action', 'autocomplete', 'aria-label', 'class', 'disabled', 'hidden', 'id',
  'name', 'placeholder', 'readonly', 'style', 'type'
];

class FormDetector {
  constructor() {
    this.detectedForms = new Map(); // Map of key element -> form descriptor
    this.overlays = new Map(); // Map of input element -> { overlay, button, lockDot, fields }
    this.activePopover = null;
    this.activePopoverContext = null;
    this._lastFilled = null;
    this.vaultStatus = 'locked'; // Default to locked until confirmed unlocked
    this.conditionalWebAuthn = null; // Active conditional mediation WebAuthn request on page
    this.dismissedTotpSecrets = new Set();
    this.activeTotpSecretBanner = null;
    this.observedShadowRoots = new Set();
    this.mutationObserver = null;
    this.intersectionObserver = null;
    this._repositionRaf = null;
    this._totpScanTimer = null;
    this._boundReposition = () => this._scheduleReposition();
    this._boundWindowFocus = () => this._refreshVaultStatus();
    this._boundOutsideClick = (e) => {
      const target = this._eventTargetDeep(e);
      if (
        this.activePopover &&
        !this.activePopover.contains(target) &&
        !this._closestDeep(target, '.nexxpass-autofill-overlay')
      ) {
        this._closePopover();
      }
    };
  }

  /**
   * Shadow DOM & Web Components traversal helpers (pierces open shadowRoot trees)
   */
  _eventTargetDeep(event) {
    if (typeof event?.composedPath === 'function') {
      const path = event.composedPath();
      if (path && path.length > 0 && path[0]?.nodeType === 1) {
        return path[0];
      }
    }
    return event?.target || null;
  }

  _getActiveElementDeep(root = document) {
    let active = root?.activeElement || null;
    let depth = 0;
    while (active?.shadowRoot?.activeElement && depth < 10) {
      active = active.shadowRoot.activeElement;
      depth++;
    }
    return active;
  }

  _containsDeep(container, node) {
    if (!container || !node) return false;
    let cur = node;
    let depth = 0;
    while (cur && depth < 30) {
      if (cur === container) return true;
      cur = cur.parentNode || cur.host || null;
      depth++;
    }
    return false;
  }

  _closestDeep(node, selector) {
    let cur = node;
    let depth = 0;
    while (cur && cur !== document && depth < 30) {
      if (cur.nodeType === 1 && cur.matches?.(selector)) {
        return cur;
      }
      cur = cur.parentElement || cur.getRootNode?.()?.host || null;
      depth++;
    }
    return null;
  }

  _observeShadowRoot(shadowRoot) {
    if (!shadowRoot || this.observedShadowRoots.has(shadowRoot)) return;
    this.observedShadowRoots.add(shadowRoot);
    if (this.mutationObserver) {
      try {
        this.mutationObserver.observe(shadowRoot, {
          childList: true,
          subtree: true,
          attributes: true,
          attributeFilter: OBSERVED_FORM_ATTRIBUTES
        });
      } catch (_) {}
    }
  }

  _querySelectorAllDeep(selector, root = document, maxDepth = 6) {
    const results = [];
    const seen = new Set();

    const visit = (scope, depth) => {
      if (!scope || depth > maxDepth) return;
      try {
        const direct = scope.querySelectorAll?.(selector);
        if (direct) {
          for (const el of direct) {
            if (!seen.has(el)) {
              seen.add(el);
              results.push(el);
            }
          }
        }
      } catch (_) {}

      if (depth >= maxDepth) return;
      try {
        const allNodes = scope.querySelectorAll?.('*');
        if (!allNodes) return;
        for (const el of allNodes) {
          if (el.shadowRoot) {
            this._observeShadowRoot(el.shadowRoot);
            visit(el.shadowRoot, depth + 1);
          }
        }
      } catch (_) {}
    };

    visit(root, 0);
    return results;
  }

  _querySelectorDeep(selector, root = document) {
    const matches = this._querySelectorAllDeep(selector, root, 6);
    return matches[0] || null;
  }

  /**
   * Start monitoring the page for forms, OTP inputs, passkeys, and 2FA setup keys
   */
  start() {
    console.log('[NexxPass] Content script started');

    // Initial scan on page load
    this.scanForForms();
    this._scheduleTotpSetupScan();

    // Monitor for dynamically added forms (SPAs)
    this._setupMutationObserver();

    // Keep overlays aligned with inputs on scroll/resize
    window.addEventListener('scroll', this._boundReposition, { capture: true, passive: true });
    window.addEventListener('resize', this._boundReposition, { passive: true });
    window.addEventListener('focus', this._boundWindowFocus, { passive: true });
    document.addEventListener('click', this._boundOutsideClick, true);
    document.addEventListener('submit', (e) => this._onFormSubmit(e.target), true);
    document.addEventListener('click', (e) => this._onPotentialSubmitClick(e), true);
    window.addEventListener('message', (e) => this._onWebAuthnMessage(e));

    // Listen for messages from popup/background
    chrome.runtime.onMessage.addListener((request, sender, sendResponse) => {
      this._handleMessage(request, sendResponse);
      return true;
    });

    // Signal to background that content script is ready and retrieve live vaultStatus + pendingSave
    this._safeSendMessage({
      type: 'contentScriptReady',
      url: window.location.href,
      domain: window.location.hostname
    }).then((resp) => {
      if (resp?.vaultStatus) {
        this._setVaultStatus(resp.vaultStatus);
      } else {
        this._refreshVaultStatus();
      }
      if (resp?.pendingSave?.capture) {
        this._renderSaveBanner(resp.pendingSave.capture, resp.pendingSave.matchedCredential || null);
      }
    });
  }

  /**
   * Update vault lock status and immediately refresh all auto-suggestion icon lock dots
   */
  _setVaultStatus(status) {
    const normalized = status === 'unlocked' ? 'unlocked' : 'locked';
    this.vaultStatus = normalized;
    this._updateAllOverlayLockDots();
  }

  async _refreshVaultStatus() {
    const resp = await this._safeSendMessage({ type: 'getVaultStatus' });
    if (resp?.success && resp.data?.status) {
      this._setVaultStatus(resp.data.status);
    } else {
      this._setVaultStatus('locked');
    }
  }

  _updateAllOverlayLockDots() {
    const isLocked = this.vaultStatus !== 'unlocked';
    for (const [input, meta] of this.overlays.entries()) {
      if (!input.isConnected) {
        this._removeOverlay(input, meta);
        continue;
      }
      if (meta.lockDot) {
        meta.lockDot.style.display = isLocked ? 'block' : 'none';
      }
      if (meta.logo) {
        meta.logo.style.opacity = isLocked ? '0.76' : '1';
      }
      if (meta.button) {
        const label = isLocked
          ? 'NexxPass (Vault Locked — Click to Unlock)'
          : 'Autofill with NexxPass';
        meta.button.title = label;
        meta.button.setAttribute('aria-label', label);
      }
    }
  }

  async _safeSendMessage(message) {
    if (typeof chrome === 'undefined' || !chrome.runtime?.id) {
      return {
        success: false,
        error: {
          code: 'CONTEXT_INVALIDATED',
          message: 'NexxPass extension was reloaded. Please refresh this page.'
        }
      };
    }
    try {
      const resp = await chrome.runtime.sendMessage(message);
      return resp || {
        success: false,
        error: { message: 'Open NexxPass desktop app to continue.' }
      };
    } catch (err) {
      const msg = err?.message || '';
      const invalidated = msg.includes('Extension context invalidated') || !chrome.runtime?.id;
      return {
        success: false,
        error: {
          code: invalidated ? 'CONTEXT_INVALIDATED' : 'RUNTIME_ERROR',
          message: invalidated
            ? 'NexxPass extension was reloaded. Please refresh this page.'
            : (msg || 'NexxPass extension is reconnecting. Please try again.')
        }
      };
    }
  }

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
    const emailOrUserInputs = this._querySelectorAllDeep('input').filter(input => {
      const form = input.form || this._closestDeep(input, 'form');
      const scope = form || this._closestDeep(input, 'fieldset, [role="form"], section, main');
      const isAccountCreationForm = this._isAccountCreationForm(scope);
      const hasPasswordField = Boolean(scope && this._querySelectorAllDeep(
        'input[type="password"]',
        scope
      ).some(el => this._isInputVisible(el) &&
        this._isLoginPasswordCandidate(el, isAccountCreationForm)));
      return this._isUsernameCandidate(input, {
        hasPasswordField,
        loginContext: this._hasLoginFormContext(form),
        isAccountCreationForm
      });
    });
    emailOrUserInputs.forEach(input => {
      if (!input._nexxpassOverlay && this._isInputVisible(input) && !this._isOtpInput(input)) {
        const existing = Array.from(this.detectedForms.values()).find(
          f => f.usernameInputs?.includes(input)
        );
        if (existing) {
          this._attachAutofillOverlay(existing);
        } else {
          const scopeForm = input.form || this._closestDeep(input, 'form') || null;
          const fields = {
            formKind: 'login',
            usernameInputs: [input],
            passwordInputs: [],
            otpInputs: [],
            submitButton: (scopeForm && this._querySelectorDeep('button[type="submit"], input[type="submit"]', scopeForm)) || null,
            form: scopeForm
          };
          this.detectedForms.set(input, fields);
          this._attachAutofillOverlay(fields);
        }
      }
    });

    // Scan for 2FA / Authenticator OTP inputs
    this._scanForOtpFields();

    // Scan for Payment Card & Identity fields (even outside <form>)
    this._scanForCardAndIdentityFields();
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
    if (/\b(register|sign[\s_-]?up|create[-\s]?account|reset[-\s]?password|forgot[-\s]?password)\b/.test(formHint)) {
      return true;
    }
    const submitLabels = this._querySelectorAllDeep(
      'button[type="submit"], input[type="submit"]',
      form
    ).map(button => `${button.textContent || ''} ${button.value || ''}`).join(' ').toLowerCase();
    return /\b(create account|sign up|register|reset password|forgot password)\b/.test(submitLabels);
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
    return /\b(sign in|log in|continue to sign in)\b/.test(submitLabels);
  }

  _isSearchControl(input) {
    return NexxPassFieldEligibility.isSearchOrComboboxControl(input, {
      inSearchContainer: Boolean(this._closestDeep(input, '[role="search"], [role="combobox"], search'))
    });
  }

  _isOtpInput(input) {
    if (!input || input.disabled || input.readOnly || this._isSearchControl(input)) return false;
    const type = (input.getAttribute('type') || 'text').toLowerCase();
    if (!['text', 'tel', 'number', 'password'].includes(type)) return false;
    const ac = (input.getAttribute('autocomplete') || '').toLowerCase();
    if (ac.includes('one-time-code')) return true;

    const hint = [
      input.name || '',
      input.id || '',
      input.placeholder || '',
      input.getAttribute('aria-label') || '',
      input.getAttribute('data-testid') || ''
    ].join(' ').toLowerCase();

    if (/\b(otp|totp|2fa|two[-_\s]?factor|mfa|authenticator|verification[-_\s]?code|security[-_\s]?code|auth[-_\s]?code|one[-_\s]?time|passcode|token[-_\s]?code|6[-_\s]?digit)\b/.test(hint)) {
      // Avoid matching credit card CVC
      if (/cvc|cvv|csc|card/.test(hint)) return false;
      return true;
    }
    return false;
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

    // 1. Single OTP input fields
    for (const input of allInputs) {
      if (input._nexxpassOverlay) continue;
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

    // 2. Segmented multi-box OTP inputs (e.g. 6 adjacent maxlength="1" boxes)
    const singleCharInputs = allInputs.filter(el => {
      const maxLen = parseInt(el.getAttribute('maxlength') || '0', 10);
      const type = (el.getAttribute('type') || 'text').toLowerCase();
      return maxLen === 1 && ['text', 'tel', 'number'].includes(type);
    });

    if (singleCharInputs.length >= 4 && singleCharInputs.length <= 8) {
      const anchor = singleCharInputs[singleCharInputs.length - 1];
      if (!anchor._nexxpassOverlay) {
        const scopeForm = anchor.form || this._closestDeep(anchor, 'form') || null;
        const fields = {
          formKind: 'totp',
          usernameInputs: [],
          passwordInputs: [],
          otpInputs: singleCharInputs,
          submitButton: (scopeForm && this._querySelectorDeep('button[type="submit"], input[type="submit"]', scopeForm)) || null,
          form: scopeForm
        };
        this.detectedForms.set(anchor, fields);
        this._attachAutofillOverlay(fields, [anchor]);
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

    const findInput = (pool, acList, regex) => pool.find(el => {
      const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
      const hint = `${el.name || ''} ${el.id || ''} ${el.placeholder || ''} ${el.getAttribute('aria-label') || ''}`.toLowerCase();
      return acList.includes(ac) || regex.test(hint);
    });

    // Payment Card detection
    const cardNumberInput = findInput(allInputs, ['cc-number'], /card[-_\s]?num|cc[-_\s]?num|cardnumber/);
    if (cardNumberInput && !cardNumberInput._nexxpassOverlay) {
      const scope = cardNumberInput.form || this._closestDeep(cardNumberInput, 'form, section, fieldset, div') || document.body;
      const scopedInputs = this._querySelectorAllDeep('input', scope).filter(
        el => this._isInputVisible(el)
      );
      const holderInput = findInput(scopedInputs, ['cc-name'], /card[-_\s]?holder|name[-_\s]?on[-_\s]?card|cc[-_\s]?name/);
      const expInput = findInput(scopedInputs, ['cc-exp'], /exp(ir|iry)?|mm\s*\/\s*yy/);
      const expMonthInput = findInput(scopedInputs, ['cc-exp-month'], /exp[-_\s]?month/);
      const expYearInput = findInput(scopedInputs, ['cc-exp-year'], /exp[-_\s]?year/);
      const cvcInput = findInput(scopedInputs, ['cc-csc'], /cvc|cvv|csc|security[-_\s]?code/);

      const fields = {
        formKind: 'card',
        usernameInputs: [],
        passwordInputs: [],
        otpInputs: [],
        cardInputs: {
          cardNumber: cardNumberInput,
          cardholderName: holderInput || null,
          exp: expInput || null,
          expMonth: expMonthInput || null,
          expYear: expYearInput || null,
          cardCode: cvcInput || null
        },
        form: cardNumberInput.form || scope
      };
      this.detectedForms.set(cardNumberInput, fields);
      this._attachAutofillOverlay(fields, [cardNumberInput, holderInput].filter(Boolean));
    }

    // Identity / Address detection
    const streetInput = findInput(allInputs, ['street-address', 'address-line1'], /street|address[-_\s]?1|address[-_\s]?line/);
    const fullNameInput = findInput(allInputs, ['name'], /full[-_\s]?name/);
    const givenNameInput = findInput(allInputs, ['given-name'], /first[-_\s]?name|given[-_\s]?name/);

    const anchorIdentity = streetInput || givenNameInput || fullNameInput;
    if (anchorIdentity && !anchorIdentity._nexxpassOverlay) {
      const scope = anchorIdentity.form || this._closestDeep(anchorIdentity, 'form, section, fieldset, main, div') || document.body;
      const scopedInputs = this._querySelectorAllDeep('input', scope).filter(
        el => this._isInputVisible(el)
      );
      const scopedStreetInput = findInput(scopedInputs, ['street-address', 'address-line1'], /street|address[-_\s]?1|address[-_\s]?line/);
      const scopedFullNameInput = findInput(scopedInputs, ['name'], /full[-_\s]?name/);
      const scopedGivenNameInput = findInput(scopedInputs, ['given-name'], /first[-_\s]?name|given[-_\s]?name/);
      const scopedFamilyNameInput = findInput(scopedInputs, ['family-name'], /last[-_\s]?name|family[-_\s]?name|surname/);
      const scopedPostalInput = findInput(scopedInputs, ['postal-code'], /zip|postal/);
      if (!scopedStreetInput && !scopedPostalInput &&
          !(scopedGivenNameInput && scopedFamilyNameInput)) return;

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
          phone: findInput(scopedInputs, ['tel'], /phone|mobile|tel/) || null,
          streetAddress: scopedStreetInput || null,
          extendedAddress: findInput(scopedInputs, ['address-line2'], /address[-_\s]?2|apt|suite|unit/) || null,
          locality: findInput(scopedInputs, ['address-level2'], /city|town|locality/) || null,
          region: findInput(scopedInputs, ['address-level1'], /state|province|region/) || null,
          postalCode: scopedPostalInput || null,
          country: findInput(scopedInputs, ['country', 'country-name'], /country/) || null,
          company: findInput(scopedInputs, ['organization'], /company|org/) || null
        },
        form: anchorIdentity.form || scope
      };
      this.detectedForms.set(anchorIdentity, fields);
      this._attachAutofillOverlay(fields, [anchorIdentity]);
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

    const allInputs = scope ? this._querySelectorAllDeep('input', scope) : [];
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

  /**
   * Attach an autofill overlay near the form's input fields, including the Vault Locked red dot indicator
   */
  _attachAutofillOverlay(fields, customTargets = null) {
    const targets = customTargets || [];
    if (!customTargets) {
      if (fields.passwordInputs?.[0]) targets.push(fields.passwordInputs[0]);
      if (fields.usernameInputs?.[0]) targets.push(fields.usernameInputs[0]);
      if (fields.otpInputs?.[0]) targets.push(fields.otpInputs[0]);
    }

    const isLocked = this.vaultStatus !== 'unlocked';

    for (const input of targets) {
      if (!input || input._nexxpassOverlay) continue;
      if (!this._isInputVisible(input)) continue;

      const overlay = document.createElement('div');
      overlay.className = 'nexxpass-autofill-overlay';
      overlay.style.cssText = 'all: initial; position: absolute; z-index: 2147483647; pointer-events: auto;';

      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'nexxpass-autofill-button';
      const label = isLocked
        ? 'NexxPass (Vault Locked — Click to Unlock)'
        : 'Autofill with NexxPass';
      button.title = label;
      button.setAttribute('aria-label', label);
      button.style.cssText = [
        'all: initial',
        'position: relative',
        'display: flex',
        'align-items: center',
        'justify-content: center',
        'width: 24px',
        'height: 24px',
        'padding: 0',
        'border: 1px solid rgba(255, 255, 255, 0.22)',
        'border-radius: 50%',
        'background: #111114',
        'box-shadow: 0 1px 4px rgba(0, 0, 0, 0.35)',
        'cursor: pointer',
        'transition: transform 120ms ease, box-shadow 120ms ease'
      ].join('; ') + ';';

      const logo = document.createElement('img');
      logo.src = chrome.runtime.getURL('assets/icons/icon-48.png');
      logo.alt = 'NexxPass';
      logo.draggable = false;
      logo.style.cssText = [
        'all: initial',
        'display: block',
        'width: 22px',
        'height: 22px',
        'border-radius: 50%',
        'object-fit: contain',
        'pointer-events: none',
        `opacity: ${isLocked ? '0.76' : '1'}`,
        'transition: opacity 150ms ease'
      ].join('; ') + ';';
      button.appendChild(logo);

      // Red locked dot indicator on top-right corner (matches macOS Menu Bar & toolbar icon)
      const lockDot = document.createElement('span');
      lockDot.className = 'nexxpass-lock-dot';
      lockDot.style.cssText = [
        'all: initial',
        'position: absolute',
        'top: -1px',
        'right: -1px',
        'width: 7px',
        'height: 7px',
        'border-radius: 50%',
        'background: #F44336',
        'border: 1.5px solid #111114',
        'box-shadow: 0 1px 2px rgba(0, 0, 0, 0.5)',
        'pointer-events: none',
        `display: ${isLocked ? 'block' : 'none'}`
      ].join('; ') + ';';
      button.appendChild(lockDot);

      overlay.appendChild(button);

      button.addEventListener('mouseenter', () => {
        button.style.transform = 'scale(1.08)';
        button.style.boxShadow = '0 2px 8px rgba(0, 0, 0, 0.45)';
      });
      button.addEventListener('mouseleave', () => {
        button.style.transform = 'scale(1)';
        button.style.boxShadow = '0 1px 4px rgba(0, 0, 0, 0.35)';
      });

      button.addEventListener('click', (e) => {
        e.preventDefault();
        e.stopPropagation();
        this._showAutofillMenu(fields, input);
      });

      document.body.appendChild(overlay);
      input._nexxpassOverlay = overlay;
      this.overlays.set(input, { overlay, button, logo, lockDot, fields });
      this._positionOverlay(input, overlay);
    }
  }

  _isInputVisible(input) {
    if (!input || !input.isConnected || input.disabled || input.readOnly ||
        (input.getAttribute('type') || '').toLowerCase() === 'hidden') return false;
    const style = window.getComputedStyle(input);
    if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) {
      return false;
    }
    const rect = input.getBoundingClientRect();
    return rect.width >= 32 && rect.height >= 16;
  }

  _removeOverlay(input, meta) {
    meta.overlay.remove();
    this.overlays.delete(input);
    if (input._nexxpassOverlay === meta.overlay) {
      delete input._nexxpassOverlay;
    }
  }

  _cleanupStaleOverlays() {
    for (const [input, meta] of this.overlays.entries()) {
      const fields = meta.fields;
      const form = input.form || this._closestDeep(input, 'form');
      const isAccountCreationForm = this._isAccountCreationForm(form);
      let eligible = input.isConnected && this._isInputVisible(input);

      if (eligible && fields.formKind === 'login') {
        eligible = fields.passwordInputs?.includes(input)
          ? this._isLoginPasswordCandidate(input, isAccountCreationForm)
          : fields.usernameInputs?.includes(input) &&
            this._isUsernameCandidate(input, {
              hasPasswordField: Boolean(fields.passwordInputs?.length),
              loginContext: this._hasLoginFormContext(form),
              isAccountCreationForm
            });
      } else if (eligible && fields.formKind === 'totp') {
        eligible = this._isOtpInput(input);
      } else if (eligible && fields.formKind === 'card') {
        eligible = this._isCardInput(input);
      } else if (eligible && fields.formKind === 'identity') {
        const ac = (input.getAttribute('autocomplete') || '').toLowerCase();
        const hint = `${input.name || ''} ${input.id || ''} ${input.placeholder || ''} ${input.getAttribute('aria-label') || ''}`.toLowerCase();
        eligible = ['street-address', 'address-line1', 'given-name', 'name'].includes(ac) ||
          /street|address[-_\s]?1|address[-_\s]?line|first[-_\s]?name|given[-_\s]?name|full[-_\s]?name/.test(hint);
      }

      if (!eligible) {
        this._removeOverlay(input, meta);
        if (this.detectedForms.get(input) === fields) {
          this.detectedForms.delete(input);
        }
      }
    }
    for (const [key] of this.detectedForms.entries()) {
      if (!key?.isConnected) this.detectedForms.delete(key);
    }
  }

  _positionOverlay(input, overlay) {
    if (!this._isInputVisible(input)) {
      overlay.style.display = 'none';
      return;
    }
    const rect = input.getBoundingClientRect();
    const size = 24;
    overlay.style.display = 'block';
    overlay.style.left = Math.round(rect.right + window.scrollX - size - 6) + 'px';
    overlay.style.top = Math.round(rect.top + window.scrollY + (rect.height - size) / 2) + 'px';
  }

  _scheduleReposition() {
    if (this._repositionRaf) return;
    this._repositionRaf = window.requestAnimationFrame(() => {
      this._repositionRaf = null;
      for (const [input, meta] of this.overlays.entries()) {
        if (!input.isConnected) {
          this._removeOverlay(input, meta);
          continue;
        }
        this._positionOverlay(input, meta.overlay);
      }
    });
  }

  _closePopover() {
    if (this.activePopover) {
      this.activePopover.remove();
      this.activePopover = null;
      this.activePopoverContext = null;
    }
  }

  /**
   * Show autofill menu (in-page popover list of matching credentials, passkeys, OTPs, cards, or identities)
   */
  async _showAutofillMenu(fields, anchorInput) {
    this._closePopover();

    const anchor =
      anchorInput ||
      fields.passwordInputs?.[0] ||
      fields.usernameInputs?.[0] ||
      fields.otpInputs?.[0];
    if (!anchor) return;

    const formKind = fields.formKind || 'login';
    const response = await this._safeSendMessage({
      type: 'showAutofillMenu',
      domain: window.location.hostname,
      rpId: this.conditionalWebAuthn?.rpId || window.location.hostname,
      formKind,
      includePasskeys: formKind === 'login'
    });

    if (response?.vaultStatus) {
      this._setVaultStatus(response.vaultStatus);
    } else if (response?.locked || response?.error?.code === 'VAULT_LOCKED') {
      this._setVaultStatus('locked');
    } else if (response?.success) {
      this._setVaultStatus('unlocked');
    }

    if (response?.success && response.credentialId) {
      await this._fillFormWithCredential(fields, response.credentialId);
      return;
    }

    this._renderAutofillPopover(anchor, fields, response);
  }

  _getThemeTokens() {
    const isDark = window.matchMedia?.('(prefers-color-scheme: dark)').matches;
    if (isDark) {
      return {
        surface: 'rgba(17, 19, 28, 0.92)',
        header: 'rgba(255, 255, 255, 0.04)',
        text: '#FFFFFF',
        muted: 'rgba(255, 255, 255, 0.7)',
        border: 'rgba(255, 255, 255, 0.14)',
        hover: 'rgba(255, 255, 255, 0.09)',
        primaryBg: '#FFFFFF',
        primaryText: '#111114',
        secondaryBg: 'rgba(255, 255, 255, 0.08)',
        secondaryText: '#FFFFFF',
        shadow: '0 16px 40px rgba(0, 0, 0, 0.52), inset 0 1px 0 rgba(255, 255, 255, 0.08)'
      };
    }
    return {
      surface: 'rgba(255, 255, 255, 0.94)',
      header: 'rgba(17, 17, 20, 0.035)',
      text: '#111114',
      muted: 'rgba(17, 17, 20, 0.65)',
      border: 'rgba(17, 17, 20, 0.11)',
      hover: 'rgba(17, 17, 20, 0.055)',
      primaryBg: '#111114',
      primaryText: '#FFFFFF',
      secondaryBg: 'rgba(17, 17, 20, 0.06)',
      secondaryText: '#111114',
      shadow: '0 16px 40px rgba(17, 24, 39, 0.16), inset 0 1px 0 rgba(255, 255, 255, 0.9)'
    };
  }

  _renderAutofillPopover(anchor, fields, response) {
    this._closePopover();
    this.activePopoverContext = { anchor, fields };
    const rect = anchor.getBoundingClientRect();
    const theme = this._getThemeTokens();
    const isLocked =
      response?.locked ||
      response?.error?.code === 'VAULT_LOCKED' ||
      this.vaultStatus !== 'unlocked';

    const popover = document.createElement('div');
    popover.className = 'nexxpass-autofill-popover';
    popover.style.cssText = [
      'all: initial',
      'position: absolute',
      `left: ${Math.max(8, Math.round(rect.left + window.scrollX))}px`,
      `top: ${Math.round(rect.bottom + window.scrollY + 6)}px`,
      'min-width: 260px',
      'max-width: 340px',
      `background: ${theme.surface}`,
      `color: ${theme.text}`,
      `border: 1px solid ${theme.border}`,
      'border-radius: 18px',
      'backdrop-filter: blur(18px)',
      '-webkit-backdrop-filter: blur(18px)',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'overflow: hidden',
      'z-index: 2147483647'
    ].join('; ') + ';';

    // Header with lock state indicator
    const header = document.createElement('div');
    header.style.cssText = `display: flex; align-items: center; justify-content: space-between; gap: 8px; padding: 10px 12px; background: ${theme.header}; border-bottom: 1px solid ${theme.border}; font-weight: 600; color: ${theme.text};`;

    const brandWrap = document.createElement('div');
    brandWrap.style.cssText = 'display: flex; align-items: center; gap: 8px;';
    const iconWrap = document.createElement('div');
    iconWrap.style.cssText = 'position: relative; width: 20px; height: 20px;';
    const icon = document.createElement('img');
    icon.src = chrome.runtime.getURL('assets/icons/icon-48.png');
    icon.alt = '';
    icon.style.cssText = `width: 20px; height: 20px; border-radius: 50%; border: 1px solid ${theme.border}; display: block;`;
    iconWrap.appendChild(icon);

    if (isLocked) {
      const headerDot = document.createElement('span');
      headerDot.style.cssText = 'position: absolute; top: -1px; right: -1px; width: 6px; height: 6px; border-radius: 50%; background: #F44336; border: 1.5px solid #111114;';
      iconWrap.appendChild(headerDot);
    }

    const title = document.createElement('span');
    const kindLabels = {
      totp: 'NexxPass • 2FA Code',
      card: 'NexxPass • Cards',
      identity: 'NexxPass • Identity'
    };
    title.textContent = kindLabels[fields.formKind] || 'NexxPass';
    brandWrap.appendChild(iconWrap);
    brandWrap.appendChild(title);
    header.appendChild(brandWrap);

    const statusPill = document.createElement('span');
    statusPill.style.cssText = `font-size: 10.5px; font-weight: 600; padding: 2px 7px; border-radius: 999px; background: ${isLocked ? 'rgba(244, 67, 54, 0.15)' : 'rgba(76, 175, 80, 0.15)'}; color: ${isLocked ? '#F44336' : '#4CAF50'};`;
    statusPill.textContent = isLocked ? '● Locked' : '● Unlocked';
    header.appendChild(statusPill);

    popover.appendChild(header);

    const body = document.createElement('div');
    body.style.cssText = 'padding: 8px; max-height: 260px; overflow-y: auto; display: flex; flex-direction: column; gap: 4px;';

    // 1. Locked State UI: require explicit unlock before showing suggestions
    if (isLocked) {
      const lockInfo = document.createElement('div');
      lockInfo.style.cssText = `padding: 6px 6px 8px; font-size: 12px; color: ${theme.muted}; line-height: 1.4;`;
      lockInfo.textContent = 'Your NexxPass vault is locked. Unlock with Touch ID or your master password to view autofill suggestions.';
      body.appendChild(lockInfo);

      const unlockBtn = document.createElement('button');
      unlockBtn.type = 'button';
      unlockBtn.textContent = 'Unlock NexxPass';
      unlockBtn.style.cssText = `all: initial; cursor: pointer; padding: 8px 14px; border-radius: 999px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-family: inherit; font-size: 12.5px; font-weight: 600; text-align: center;`;
      unlockBtn.addEventListener('click', async () => {
        unlockBtn.textContent = 'Unlocking…';
        unlockBtn.style.opacity = '0.7';
        const unlockResp = await this._safeSendMessage({
          type: 'unlockVault',
          reason: 'inline_autofill_popover'
        });

        if (unlockResp?.success) {
          this._setVaultStatus('unlocked');
          await this._showAutofillMenu(fields, anchor);
          return;
        }

        if (unlockResp?.error?.code === 'VAULT_LOCKED') {
          lockInfo.textContent = 'Enter your master password in the NexxPass menu bar…';
          const unlocked = await this._waitForVaultUnlock(25000);
          if (unlocked) {
            await this._safeSendMessage({ type: 'unlockVault', reason: 'inline_autofill_popover' });
            this._setVaultStatus('unlocked');
            await this._showAutofillMenu(fields, anchor);
            return;
          }
        }

        unlockBtn.textContent = 'Unlock NexxPass';
        unlockBtn.style.opacity = '1';
        lockInfo.textContent = unlockResp?.error?.message || 'Vault remains locked.';
      });
      body.appendChild(unlockBtn);

      popover.appendChild(body);
      document.body.appendChild(popover);
      this.activePopover = popover;
      return;
    }

    const passkeys = Array.isArray(response?.passkeys) ? response.passkeys : [];
    const credentials = Array.isArray(response?.credentials) ? response.credentials : [];
    let renderedCount = 0;

    // 2. Render Passkeys section if available on Login forms
    if (passkeys.length > 0 && (fields.formKind === 'login' || !fields.formKind)) {
      for (const pk of passkeys) {
        renderedCount++;
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; align-items: center; justify-content: space-between; gap: 8px; width: 100%; box-sizing: border-box; padding: 8px 10px; border-radius: 8px; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
        item.addEventListener('mouseenter', () => { item.style.background = theme.hover; });
        item.addEventListener('mouseleave', () => { item.style.background = 'transparent'; });

        const left = document.createElement('div');
        left.style.cssText = 'display: flex; flex-direction: column; overflow: hidden;';
        const primary = document.createElement('span');
        primary.textContent = pk.userDisplayName || pk.userName || pk.rpName || window.location.hostname;
        primary.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        const secondary = document.createElement('span');
        secondary.textContent = `Passkey • ${pk.userName || pk.rpId}`;
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 2px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        left.appendChild(primary);
        left.appendChild(secondary);

        const badge = document.createElement('span');
        badge.textContent = 'Passkey';
        badge.style.cssText = `font-size: 10.5px; font-weight: 600; padding: 3px 8px; border-radius: 999px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.text}; flex: none;`;

        item.appendChild(left);
        item.appendChild(badge);
        item.addEventListener('click', () => {
          this._closePopover();
          this._signInWithPasskeyFromPopover(pk, fields);
        });
        body.appendChild(item);
      }
    }

    // 3. Render Matching Credentials (Logins, 2FA TOTP, Cards, Identities)
    if (response?.success && credentials.length > 0) {
      for (const cred of credentials) {
        renderedCount++;
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; align-items: center; justify-content: space-between; gap: 8px; width: 100%; box-sizing: border-box; padding: 8px 10px; border-radius: 8px; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
        item.addEventListener('mouseenter', () => { item.style.background = theme.hover; });
        item.addEventListener('mouseleave', () => { item.style.background = 'transparent'; });

        const left = document.createElement('div');
        left.style.cssText = 'display: flex; flex-direction: column; overflow: hidden;';

        const primary = document.createElement('span');
        primary.textContent = cred.title || cred.domain || window.location.hostname;
        primary.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;

        const secondary = document.createElement('span');
        const subParts = [];
        if (cred.username) subParts.push(cred.username);
        else if (cred.cardBrand) subParts.push(cred.cardBrand);
        else if (cred.recordType === 'card') subParts.push('Payment Card');
        else if (cred.recordType === 'identity') subParts.push('Identity');
        secondary.textContent = subParts.join(' • ');
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 2px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;

        left.appendChild(primary);
        if (secondary.textContent) left.appendChild(secondary);
        item.appendChild(left);

        // Live 2FA Authenticator OTP badge if available
        if (cred.totpCode) {
          const formattedCode = cred.totpCode.length === 6
            ? `${cred.totpCode.slice(0, 3)} ${cred.totpCode.slice(3)}`
            : cred.totpCode;
          const otpBadge = document.createElement('span');
          otpBadge.title = fields.formKind === 'totp'
            ? 'Click to fill 2FA code'
            : 'Click to copy/fill 2FA code';
          otpBadge.textContent = cred.totpRemaining
            ? `${formattedCode} (${cred.totpRemaining}s)`
            : formattedCode;
          otpBadge.style.cssText = `font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; font-weight: 600; padding: 3px 8px; border-radius: 6px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.text}; flex: none;`;
          otpBadge.addEventListener('click', (e) => {
            if (fields.formKind !== 'totp') {
              e.stopPropagation();
              navigator.clipboard.writeText(cred.totpCode).catch(() => {});
              otpBadge.textContent = '✓ Copied';
              setTimeout(() => {
                otpBadge.textContent = formattedCode;
              }, 1200);
            }
          });
          item.appendChild(otpBadge);
        }

        item.addEventListener('click', () => {
          this._closePopover();
          if (fields.formKind === 'totp' && cred.totpCode) {
            this._fillOtpInputs(fields.otpInputs, cred.totpCode);
          } else {
            this._fillFormWithCredential(fields, cred.id);
          }
        });
        body.appendChild(item);
      }
    }

    // Also offer recently autofilled TOTP if on a 2FA screen and no direct domain match returned
    if (fields.formKind === 'totp' && renderedCount === 0) {
      const recentTotp = this._getRecentTotpForDomain(window.location.hostname);
      if (recentTotp?.code) {
        renderedCount++;
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; align-items: center; justify-content: space-between; width: 100%; box-sizing: border-box; padding: 8px 10px; border-radius: 8px; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
        const label = document.createElement('span');
        label.textContent = `Fill 2FA for ${recentTotp.username || window.location.hostname}`;
        label.style.cssText = 'font-size: 12.5px; font-weight: 600;';
        const codeSpan = document.createElement('span');
        codeSpan.textContent = recentTotp.code;
        codeSpan.style.cssText = `font-family: ui-monospace, SFMono-Regular, monospace; font-size: 12px; font-weight: 700; padding: 2px 6px; border-radius: 6px; background: ${theme.secondaryBg};`;
        item.appendChild(label);
        item.appendChild(codeSpan);
        item.addEventListener('click', () => {
          this._closePopover();
          this._fillOtpInputs(fields.otpInputs, recentTotp.code);
        });
        body.appendChild(item);
      }
    }

    if (renderedCount === 0) {
      const msg = document.createElement('div');
      msg.style.cssText = `padding: 10px; font-size: 12px; color: ${theme.muted}; line-height: 1.4;`;
      const emptyLabel = fields.formKind === 'totp'
        ? `No 2FA authenticator codes found for ${window.location.hostname}.`
        : fields.formKind === 'card'
          ? 'No saved payment cards found in NexxPass.'
          : fields.formKind === 'identity'
            ? 'No saved identities found in NexxPass.'
            : `No saved credentials found for ${window.location.hostname}.`;
      msg.textContent = response?.success
        ? emptyLabel
        : (response?.error?.message || 'Unlock NexxPass desktop app to autofill.');
      body.appendChild(msg);
    }

    popover.appendChild(body);
    document.body.appendChild(popover);
    this.activePopover = popover;
  }

  async _waitForVaultUnlock(timeoutMs = 25000) {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      await new Promise(r => setTimeout(r, 750));
      const resp = await this._safeSendMessage({ type: 'getVaultStatus' });
      if (resp?.success && resp.data?.status === 'unlocked') {
        this._setVaultStatus('unlocked');
        return true;
      }
    }
    return false;
  }

  async _signInWithPasskeyFromPopover(pk, fields) {
    if (this.conditionalWebAuthn) {
      const authResp = await this._safeSendMessage({
        type: 'authenticatePasskey',
        origin: window.location.origin,
        requestJson: this.conditionalWebAuthn.requestJson,
        credentialId: pk.credentialId
      });
      if (authResp?.success && authResp.data?.assertionResponseJson) {
        window.postMessage({
          source: 'nexxpass-webauthn-conditional-resolve',
          id: this.conditionalWebAuthn.id,
          credentialJson: authResp.data.assertionResponseJson
        }, '*');
        return;
      }
    }
    // If no active conditional WebAuthn request, fill the username so the site can trigger its passkey prompt
    if (fields.usernameInputs?.[0] && pk.userName) {
      this._setInputValue(fields.usernameInputs[0], pk.userName);
    }
  }

  _fillOtpInputs(otpInputs, code) {
    if (!code) return;
    const clean = String(code).replace(/\s+/g, '');
    if (!Array.isArray(otpInputs) || otpInputs.length === 0) {
      const fallbackOtp = this._querySelectorAllDeep('input').find(
        el => this._isInputVisible(el) && this._isOtpInput(el)
      );
      if (fallbackOtp) {
        this._setInputValue(fallbackOtp, clean);
      }
      return;
    }

    if (otpInputs.length === 1) {
      this._setInputValue(otpInputs[0], clean);
    } else {
      const chars = clean.split('');
      for (let i = 0; i < otpInputs.length && i < chars.length; i++) {
        this._setInputValue(otpInputs[i], chars[i]);
      }
    }
    navigator.clipboard.writeText(clean).catch(() => {});
  }

  /**
   * Fill form fields with credential data (Login, Authenticator OTP, Card, Identity, and Custom Fields)
   */
  async _fillFormWithCredential(fields, credentialId) {
    try {
      const response = await this._safeSendMessage({
        type: 'getCredentialForFill',
        credentialId: credentialId,
        domain: window.location.hostname
      });

      if (!response.success) {
        if (response.error?.code === 'VAULT_LOCKED') {
          this._setVaultStatus('locked');
        }
        return;
      }

      const data = response.data || {};
      const recordType = data.recordType || 'login';

      if (recordType === 'card') {
        this._fillCardFields(fields, data);
        return;
      }

      if (recordType === 'identity') {
        this._fillIdentityFields(fields, data);
        return;
      }

      const { username, password, totp, customFields } = data;

      this._lastFilled = {
        domain: window.location.hostname,
        username: (username || '').trim(),
        password: password || ''
      };

      if (fields.formKind === 'totp' && totp) {
        const totpCode = totp.split('?')[0];
        this._fillOtpInputs(fields.otpInputs, totpCode);
        return;
      }

      if (fields.usernameInputs?.length > 0 && username) {
        this._setInputValue(fields.usernameInputs[0], username);
      }

      if (fields.passwordInputs?.length > 0 && password) {
        this._setInputValue(fields.passwordInputs[0], password);
      }

      // Fill any OTP input present on the same form, and cache/copy TOTP for post-login 2FA screens
      if (totp) {
        const totpCode = totp.split('?')[0];
        this._saveRecentTotpForDomain(window.location.hostname, username, totpCode, credentialId);
        if (fields.otpInputs?.length > 0) {
          this._fillOtpInputs(fields.otpInputs, totpCode);
        } else {
          const inlineOtp = this._querySelectorAllDeep('input', fields.form || document).find(
            el => this._isInputVisible(el) && this._isOtpInput(el)
          );
          if (inlineOtp) {
            this._setInputValue(inlineOtp, totpCode);
          }
        }
        navigator.clipboard.writeText(totpCode).catch(() => {});
      }

      // Fill custom fields into matching inputs in the form
      if (Array.isArray(customFields) && customFields.length > 0) {
        this._fillCustomFields(fields.form || document, customFields, [
          ...(fields.usernameInputs || []),
          ...(fields.passwordInputs || [])
        ]);
      }
    } catch (err) {
      console.error('[NexxPass] Failed to fill form:', err);
    }
  }

  _fillCardFields(fields, data) {
    const ci = fields.cardInputs || {};
    if (ci.cardholderName && data.cardholderName) {
      this._setInputValue(ci.cardholderName, data.cardholderName);
    }
    if (ci.cardNumber && data.cardNumber) {
      this._setInputValue(ci.cardNumber, data.cardNumber);
    }
    if (ci.expMonth && data.expMonth) {
      this._setInputValue(ci.expMonth, String(data.expMonth).padStart(2, '0'));
    }
    if (ci.expYear && data.expYear) {
      const maxLen = parseInt(ci.expYear.getAttribute('maxlength') || '4', 10);
      const yrStr = String(data.expYear);
      this._setInputValue(ci.expYear, maxLen === 2 ? yrStr.slice(-2) : yrStr);
    }
    if (ci.exp && data.expMonth && data.expYear) {
      const mm = String(data.expMonth).padStart(2, '0');
      const yy = String(data.expYear).slice(-2);
      this._setInputValue(ci.exp, `${mm}/${yy}`);
    }
    if (ci.cardCode && data.cardCode) {
      this._setInputValue(ci.cardCode, data.cardCode);
    }
  }

  _fillIdentityFields(fields, data) {
    const ii = fields.identityInputs || {};
    if (ii.fullName && data.fullName) this._setInputValue(ii.fullName, data.fullName);
    if (ii.givenName && data.givenName) this._setInputValue(ii.givenName, data.givenName);
    if (ii.familyName && data.familyName) this._setInputValue(ii.familyName, data.familyName);
    if (ii.email && data.email) this._setInputValue(ii.email, data.email);
    if (ii.phone && data.phone) this._setInputValue(ii.phone, data.phone);
    if (ii.streetAddress && data.streetAddress) this._setInputValue(ii.streetAddress, data.streetAddress);
    if (ii.extendedAddress && data.extendedAddress) this._setInputValue(ii.extendedAddress, data.extendedAddress);
    if (ii.locality && data.locality) this._setInputValue(ii.locality, data.locality);
    if (ii.region && data.region) this._setInputValue(ii.region, data.region);
    if (ii.postalCode && data.postalCode) this._setInputValue(ii.postalCode, data.postalCode);
    if (ii.country && data.country) this._setInputValue(ii.country, data.country);
    if (ii.company && data.company) this._setInputValue(ii.company, data.company);
  }

  _fillCustomFields(scope, customFields, excludeInputs = []) {
    const inputs = this._querySelectorAllDeep('input, select, textarea', scope).filter(
      el => !el.disabled && !el.readOnly && el.type !== 'hidden' && !excludeInputs.includes(el)
    );
    for (const cf of customFields) {
      const key = (cf.name || '').trim().toLowerCase();
      if (!key || !cf.value) continue;
      const match = inputs.find(el => {
        const candidates = [
          el.name || '',
          el.id || '',
          el.placeholder || '',
          el.getAttribute('aria-label') || ''
        ].map(s => s.trim().toLowerCase());
        return candidates.some(c => c === key || (c.length >= 3 && c.includes(key)));
      });
      if (match) {
        this._setInputValue(match, cf.value);
      }
    }
  }

  _setInputValue(input, value) {
    const proto = input.tagName === 'SELECT'
      ? HTMLSelectElement.prototype
      : input.tagName === 'TEXTAREA'
        ? HTMLTextAreaElement.prototype
        : HTMLInputElement.prototype;
    const descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
    if (descriptor?.set) {
      descriptor.set.call(input, value);
    } else {
      input.value = value;
    }
    input.dispatchEvent(new Event('input', { bubbles: true }));
    input.dispatchEvent(new Event('change', { bubbles: true }));
  }

  /**
   * Multi-step login username memory (Step 1 email -> Step 2 password)
   */
  _cacheStepUsername(username) {
    const trimmed = (username || '').trim();
    if (!trimmed) return;
    try {
      sessionStorage.setItem(SPLIT_LOGIN_STORAGE_KEY, JSON.stringify({
        domain: window.location.hostname,
        username: trimmed,
        timestamp: Date.now()
      }));
    } catch (_) {}
  }

  _getCachedStepUsername() {
    try {
      const raw = sessionStorage.getItem(SPLIT_LOGIN_STORAGE_KEY);
      if (!raw) return '';
      const parsed = JSON.parse(raw);
      if (
        parsed?.domain === window.location.hostname &&
        parsed?.username &&
        Date.now() - (parsed.timestamp || 0) < 5 * 60 * 1000
      ) {
        return parsed.username;
      }
    } catch (_) {}
    return '';
  }

  _saveRecentTotpForDomain(domain, username, code, credentialId) {
    try {
      sessionStorage.setItem(RECENT_TOTP_STORAGE_KEY, JSON.stringify({
        domain,
        username: username || '',
        code,
        credentialId,
        timestamp: Date.now()
      }));
    } catch (_) {}
  }

  _getRecentTotpForDomain(domain) {
    try {
      const raw = sessionStorage.getItem(RECENT_TOTP_STORAGE_KEY);
      if (!raw) return null;
      const parsed = JSON.parse(raw);
      if (parsed?.domain === domain && Date.now() - (parsed.timestamp || 0) < 120000) {
        return parsed;
      }
    } catch (_) {}
    return null;
  }

  _onPotentialSubmitClick(event) {
    const target = this._eventTargetDeep(event);
    const btn = this._closestDeep(target, 'button, input[type="submit"], [role="button"]');
    if (!btn) return;
    if (this._closestDeep(btn, '.nexxpass-save-banner, .nexxpass-autofill-popover, .nexxpass-autofill-overlay')) {
      return;
    }
    if (btn.form) return; // Handled by submit event
    const container = this._closestDeep(btn, 'form, div, section, main') || btn.getRootNode?.() || document.body;
    if (container) {
      this._onFormSubmit(container);
    }
  }

  async _onFormSubmit(root) {
    if (!root) return;
    const capture = this._extractCaptureData(root);
    if (!capture) return;

    // Skip prompt if submitted login matches what was just autofilled from NexxPass
    if (
      capture.recordType === 'login' &&
      !capture.totpSecret &&
      (!capture.customFields || capture.customFields.length === 0) &&
      this._lastFilled &&
      this._lastFilled.domain === capture.domain &&
      this._lastFilled.password === capture.password &&
      (!this._lastFilled.username || this._lastFilled.username === (capture.username || '').trim())
    ) {
      return;
    }

    const resp = await this._safeSendMessage({
      type: 'capturePendingSave',
      capture
    });
    if (resp?.error?.code === 'CONTEXT_INVALIDATED' || resp?.alreadySaved) return;
    this._renderSaveBanner(capture, resp?.matchedCredential || null);
  }

  _extractCaptureData(root) {
    const inputs = this._querySelectorAllDeep('input, select', root).filter(
      el => !el.disabled && el.type !== 'hidden'
    );
    if (inputs.length === 0) return null;

    const domain = window.location.hostname;
    const url = window.location.href;
    const title = document.title || domain;

    // 1. Login form (password present)
    const passwordInput = inputs.find(
      el => el.type === 'password' && !this._isOtpInput(el) && el.value.trim().length > 0
    );
    if (passwordInput) {
      const idx = inputs.indexOf(passwordInput);
      const userCandidates = inputs.slice(0, idx).filter(
        el => this._isUsernameCandidate(el) && el.value.trim().length > 0
      );
      let username = userCandidates.length > 0
        ? userCandidates[userCandidates.length - 1].value.trim()
        : '';

      // Fall back to multi-step cached username if step 1 was on a previous screen
      if (!username) {
        username = this._getCachedStepUsername();
      } else {
        this._cacheStepUsername(username);
      }

      // Extract additional custom fields on the form (excluding username, password, OTP, and CSRF tokens)
      const primaryUserEl = userCandidates.length > 0 ? userCandidates[userCandidates.length - 1] : null;
      const customFields = [];
      for (const el of inputs) {
        if (el === passwordInput || el === primaryUserEl) continue;
        if (['submit', 'button', 'reset', 'checkbox', 'radio', 'file', 'image'].includes(el.type)) continue;
        if (this._isOtpInput(el) || this._isCardInput(el)) continue;
        const val = (el.value || '').trim();
        if (!val || val.length > 256) continue;
        const rawName = (
          el.getAttribute('aria-label') ||
          el.placeholder ||
          el.name ||
          el.id ||
          ''
        ).trim();
        if (!rawName || /csrf|token|captcha|honeypot|remember|search|query/i.test(rawName)) continue;
        customFields.push({
          name: rawName.slice(0, 64),
          value: val,
          fieldType: el.type === 'password' ? 'secret' : 'text'
        });
      }

      return {
        recordType: 'login',
        domain,
        url,
        title: domain,
        username,
        password: passwordInput.value,
        customFields
      };
    }

    // Check if this is Step 1 of a multi-step login (username/email submitted without a password field)
    const stepUserInput = inputs.find(
      el => this._isUsernameCandidate(el) && el.value.trim().length > 0
    );
    if (stepUserInput && inputs.filter(el => el.tagName === 'INPUT').length <= 3) {
      this._cacheStepUsername(stepUserInput.value.trim());
    }

    // 2. Payment card form
    const findBy = (acList, regex) => inputs.find(el => {
      const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
      const hint = `${el.name || ''} ${el.id || ''} ${el.placeholder || ''}`.toLowerCase();
      return (acList.includes(ac) || regex.test(hint)) && (el.value || '').trim().length > 0;
    });

    const cardNumberInput = findBy(['cc-number'], /card[-_\s]?num|cc[-_\s]?num|cardnumber/);
    const cardDigits = cardNumberInput ? cardNumberInput.value.replace(/\D/g, '') : '';
    if (cardDigits.length >= 12 && cardDigits.length <= 19) {
      const holderInput = findBy(['cc-name'], /card[-_\s]?holder|name[-_\s]?on[-_\s]?card|cc[-_\s]?name/);
      const expInput = findBy(['cc-exp'], /exp(ir|iry)?|mm\s*\/\s*yy/);
      const expMonthInput = findBy(['cc-exp-month'], /exp[-_\s]?month/);
      const expYearInput = findBy(['cc-exp-year'], /exp[-_\s]?year/);
      const cvcInput = findBy(['cc-csc'], /cvc|cvv|csc|security[-_\s]?code/);

      let expMonth = expMonthInput ? parseInt(expMonthInput.value, 10) : null;
      let expYear = expYearInput ? parseInt(expYearInput.value, 10) : null;
      if ((!expMonth || !expYear) && expInput) {
        const m = expInput.value.match(/(\d{1,2})\s*[\/\-]\s*(\d{2,4})/);
        if (m) {
          expMonth = parseInt(m[1], 10);
          expYear = parseInt(m[2], 10);
          if (expYear < 100) expYear += 2000;
        }
      }

      return {
        recordType: 'card',
        domain,
        url,
        title: `Card •••• ${cardDigits.slice(-4)}`,
        cardNumber: cardDigits,
        cardholderName: holderInput?.value.trim() || '',
        expMonth: Number.isFinite(expMonth) ? expMonth : null,
        expYear: Number.isFinite(expYear) ? expYear : null,
        cardCode: cvcInput?.value.trim() || ''
      };
    }

    // 3. Identity form
    const fullNameInput = findBy(['name'], /full[-_\s]?name/);
    const givenNameInput = findBy(['given-name'], /first[-_\s]?name|given[-_\s]?name/);
    const familyNameInput = findBy(['family-name'], /last[-_\s]?name|family[-_\s]?name|surname/);
    const emailInput = findBy(['email'], /e-?mail/);
    const phoneInput = findBy(['tel'], /phone|mobile|tel/);
    const streetInput = findBy(['street-address', 'address-line1'], /street|address[-_\s]?1|addr/);
    const cityInput = findBy(['address-level2'], /city|town|locality/);
    const regionInput = findBy(['address-level1'], /state|province|region/);
    const postalInput = findBy(['postal-code'], /zip|postal/);
    const countryInput = findBy(['country', 'country-name'], /country/);

    const filledCount = [
      fullNameInput, givenNameInput, familyNameInput,
      emailInput, phoneInput, streetInput, cityInput, postalInput
    ].filter(Boolean).length;

    if (filledCount >= 2 && (fullNameInput || givenNameInput || streetInput)) {
      const fullName = fullNameInput?.value.trim() ||
        [givenNameInput?.value.trim(), familyNameInput?.value.trim()].filter(Boolean).join(' ');
      return {
        recordType: 'identity',
        domain,
        url,
        title: fullName || emailInput?.value.trim() || title,
        fullName,
        givenName: givenNameInput?.value.trim() || '',
        familyName: familyNameInput?.value.trim() || '',
        email: emailInput?.value.trim() || '',
        phone: phoneInput?.value.trim() || '',
        streetAddress: streetInput?.value.trim() || '',
        locality: cityInput?.value.trim() || '',
        region: regionInput?.value.trim() || '',
        postalCode: postalInput?.value.trim() || '',
        country: countryInput?.value.trim() || ''
      };
    }

    return null;
  }

  /**
   * Scan page for 2FA Authenticator setup keys (otpauth:// links, QR codes via BarcodeDetector, or Base32 keys)
   */
  _scheduleTotpSetupScan() {
    clearTimeout(this._totpScanTimer);
    this._totpScanTimer = setTimeout(() => this._scanForTotpSetupSecrets(), 700);
  }

  async _scanForTotpSetupSecrets() {
    if (document.querySelector('.nexxpass-save-banner')) return;

    // 1. Direct otpauth:// links or elements on page (including Shadow DOM)
    const otpLink = this._querySelectorDeep('a[href^="otpauth://totp/"], a[href^="otpauth://"]');
    if (otpLink?.href && !this.dismissedTotpSecrets.has(otpLink.href)) {
      this._promptSaveTotpSecret(otpLink.href);
      return;
    }

    // 2. Scan visible QR images / canvases using BarcodeDetector if supported by the browser
    if (typeof window.BarcodeDetector === 'function') {
      try {
        const detector = new window.BarcodeDetector({ formats: ['qr_code'] });
        const candidates = this._querySelectorAllDeep('img, canvas').filter(el => {
          const r = el.getBoundingClientRect();
          return r.width >= 90 && r.width <= 420 && r.height >= 90 && r.height <= 420;
        });
        for (const el of candidates.slice(0, 6)) {
          try {
            const barcodes = await detector.detect(el);
            for (const bc of barcodes) {
              if (bc.rawValue && bc.rawValue.startsWith('otpauth://') && !this.dismissedTotpSecrets.has(bc.rawValue)) {
                this._promptSaveTotpSecret(bc.rawValue);
                return;
              }
            }
          } catch (_) {}
        }
      } catch (_) {}
    }

    // 3. Look for visible Base32 setup keys on 2FA setup pages
    const bodyText = (document.body?.innerText || '').toLowerCase();
    if (!/two-factor|2fa|authenticator app|scan.*qr|setup key|secret key|manual entry/.test(bodyText)) {
      return;
    }

    const secretElements = this._querySelectorAllDeep('code, kbd, pre, input[readonly], [data-secret], [data-clipboard-text]');
    for (const el of secretElements) {
      const raw = (
        el.getAttribute('data-secret') ||
        el.getAttribute('data-clipboard-text') ||
        el.value ||
        el.textContent ||
        ''
      ).trim();
      const cleaned = raw.replace(/[\s\-]+/g, '').toUpperCase();
      if (/^[A-Z2-7]{16,64}$/.test(cleaned) && !this.dismissedTotpSecrets.has(cleaned)) {
        this._promptSaveTotpSecret(cleaned);
        return;
      }
    }
  }

  async _promptSaveTotpSecret(totpSecret) {
    this.dismissedTotpSecrets.add(totpSecret);
    let account = this._getCachedStepUsername() || '';
    let issuer = window.location.hostname;

    if (totpSecret.startsWith('otpauth://')) {
      try {
        const u = new URL(totpSecret);
        const label = decodeURIComponent(u.pathname.replace(/^\/\/(totp|hotp)\//, '').replace(/^\//, ''));
        if (label.includes(':')) {
          const parts = label.split(':');
          issuer = parts[0].trim() || issuer;
          account = parts.slice(1).join(':').trim() || account;
        } else if (label) {
          account = label.trim();
        }
        if (u.searchParams.get('issuer')) {
          issuer = u.searchParams.get('issuer').trim();
        }
      } catch (_) {}
    }

    const capture = {
      recordType: 'authenticator',
      domain: window.location.hostname,
      url: window.location.href,
      title: issuer || window.location.hostname,
      username: account,
      totpSecret
    };

    const resp = await this._safeSendMessage({
      type: 'capturePendingSave',
      capture
    });
    if (resp?.error?.code === 'CONTEXT_INVALIDATED') return;
    this._renderSaveBanner(capture, resp?.matchedCredential || null);
  }

  _closeSaveBanner() {
    document.querySelectorAll('.nexxpass-save-banner').forEach(el => el.remove());
  }

  _renderSaveBanner(capture, matchedCredential) {
    this._closeSaveBanner();
    const theme = this._getThemeTokens();

    const banner = document.createElement('div');
    banner.className = 'nexxpass-save-banner';
    banner.style.cssText = [
      'all: initial',
      'position: fixed',
      'top: 16px',
      'right: 16px',
      'width: 320px',
      `background: ${theme.surface}`,
      `color: ${theme.text}`,
      `border: 1px solid ${theme.border}`,
      'border-radius: 20px',
      'backdrop-filter: blur(18px)',
      '-webkit-backdrop-filter: blur(18px)',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'padding: 16px',
      'z-index: 2147483647'
    ].join('; ') + ';';

    const header = document.createElement('div');
    header.style.cssText = 'display: flex; align-items: center; justify-content: space-between; gap: 8px; margin-bottom: 8px;';

    const titleWrap = document.createElement('div');
    titleWrap.style.cssText = `display: flex; align-items: center; gap: 8px; font-weight: 600; color: ${theme.text};`;
    const icon = document.createElement('img');
    icon.src = chrome.runtime.getURL('assets/icons/icon-48.png');
    icon.alt = '';
    icon.style.cssText = `width: 20px; height: 20px; border-radius: 50%; border: 1px solid ${theme.border};`;

    const isTotpCapture = capture.recordType === 'authenticator' || Boolean(capture.totpSecret && !capture.password);
    const typeLabel = isTotpCapture
      ? '2FA authenticator'
      : capture.recordType === 'card'
        ? 'card'
        : capture.recordType === 'identity'
          ? 'identity'
          : 'login';

    const heading = document.createElement('span');
    heading.textContent = matchedCredential
      ? (isTotpCapture
          ? `Attach 2FA to ${capture.domain}?`
          : `Update ${typeLabel} for ${capture.domain}?`)
      : `Save ${typeLabel} for ${capture.domain}?`;

    titleWrap.appendChild(icon);
    titleWrap.appendChild(heading);

    const closeBtn = document.createElement('button');
    closeBtn.type = 'button';
    closeBtn.textContent = '×';
    closeBtn.style.cssText = `all: initial; cursor: pointer; color: ${theme.muted}; font-size: 18px; line-height: 1; padding: 2px 6px;`;
    closeBtn.addEventListener('click', () => {
      this._closeSaveBanner();
      if (chrome.runtime?.id) {
        chrome.runtime.sendMessage({ type: 'clearPendingSave' }).catch(() => {});
      }
    });

    header.appendChild(titleWrap);
    header.appendChild(closeBtn);
    banner.appendChild(header);

    const subtitle = document.createElement('div');
    subtitle.style.cssText = `font-size: 12px; color: ${theme.muted}; margin-bottom: 12px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;`;
    subtitle.textContent = matchedCredential
      ? `Account: ${matchedCredential.username || matchedCredential.title}`
      : (capture.username || capture.fullName || capture.cardholderName || capture.title || capture.domain);
    banner.appendChild(subtitle);

    const actions = document.createElement('div');
    actions.style.cssText = 'display: flex; gap: 8px; justify-content: flex-end;';

    const sendSave = async (existingId = null) => {
      if (!chrome.runtime?.id) return;
      const payload = { ...capture };
      if (existingId) payload.existingId = existingId;
      try {
        const resp = await chrome.runtime.sendMessage({
          type: 'saveCredential',
          credentialData: payload
        });
        if (resp?.success) {
          this._setVaultStatus('unlocked');
          await chrome.runtime.sendMessage({ type: 'clearPendingSave' }).catch(() => {});
          this._closeSaveBanner();
        } else {
          subtitle.textContent = resp?.error?.message || 'Could not save to NexxPass.';
          subtitle.style.color = '#FF9800';
        }
      } catch (err) {
        subtitle.textContent = err.message || 'Could not save to NexxPass.';
        subtitle.style.color = '#FF9800';
      }
    };

    if (matchedCredential) {
      const saveNewBtn = document.createElement('button');
      saveNewBtn.type = 'button';
      saveNewBtn.textContent = 'Save as New';
      saveNewBtn.style.cssText = `all: initial; cursor: pointer; padding: 7px 12px; border-radius: 999px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.secondaryText}; font-size: 12px; font-weight: 500;`;
      saveNewBtn.addEventListener('click', () => sendSave(null));
      actions.appendChild(saveNewBtn);

      const updateBtn = document.createElement('button');
      updateBtn.type = 'button';
      updateBtn.textContent = isTotpCapture ? 'Attach 2FA' : 'Update';
      updateBtn.style.cssText = `all: initial; cursor: pointer; padding: 7px 14px; border-radius: 999px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-size: 12px; font-weight: 600;`;
      updateBtn.addEventListener('click', () => sendSave(matchedCredential.id));
      actions.appendChild(updateBtn);
    } else {
      const saveBtn = document.createElement('button');
      saveBtn.type = 'button';
      saveBtn.textContent = 'Save';
      saveBtn.style.cssText = `all: initial; cursor: pointer; padding: 7px 14px; border-radius: 999px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-size: 12px; font-weight: 600;`;
      saveBtn.addEventListener('click', () => sendSave(null));
      actions.appendChild(saveBtn);
    }

    banner.appendChild(actions);
    document.body.appendChild(banner);
  }

  async _onWebAuthnMessage(event) {
    if (event.source !== window) return;
    const msg = event.data;
    if (!msg) return;

    const currentOrigin = window.location.origin;
    const currentHost = (window.location.hostname || '').toLowerCase();
    const isSecureOrigin =
      window.location.protocol === 'https:' ||
      currentHost === 'localhost' ||
      currentHost === '127.0.0.1';

    if (msg.source === 'nexxpass-webauthn-conditional-init') {
      if (!isSecureOrigin) return;
      this.conditionalWebAuthn = {
        ...msg,
        origin: currentOrigin
      };
      return;
    }

    if (msg.source !== 'nexxpass-webauthn-req') return;

    const reply = (payload) => {
      window.postMessage({
        source: 'nexxpass-webauthn-resp',
        id: msg.id,
        ...payload
      }, '*');
    };

    if (!chrome.runtime?.id || !isSecureOrigin || !currentHost) {
      reply({ fallbackToNative: true });
      return;
    }

    const effectiveRpId = String(msg.rpId || currentHost).trim().toLowerCase();
    const rpIdMatchesHost =
      currentHost === effectiveRpId || currentHost.endsWith('.' + effectiveRpId);
    if (!effectiveRpId || !rpIdMatchesHost) {
      reply({ fallbackToNative: true });
      return;
    }

    const safeMsg = {
      ...msg,
      origin: currentOrigin,
      rpId: effectiveRpId
    };

    if (safeMsg.kind === 'create') {
      this._renderPasskeyCreatePrompt(safeMsg, reply);
      return;
    }

    if (safeMsg.kind === 'get') {
      const resp = await this._safeSendMessage({
        type: 'discoverPasskeys',
        rpId: safeMsg.rpId,
        promptUnlock: false
      });

      if (!resp?.success) {
        if (resp?.error?.code === 'VAULT_LOCKED') {
          this._setVaultStatus('locked');
          this._renderPasskeyGetPrompt(safeMsg, [], true, reply);
        } else {
          reply({ fallbackToNative: true });
        }
        return;
      }

      this._setVaultStatus('unlocked');
      const passkeys = resp.data?.passkeys || [];
      if (passkeys.length === 0) {
        reply({ fallbackToNative: true });
        return;
      }

      this._renderPasskeyGetPrompt(safeMsg, passkeys, false, reply);
    }
  }

  _renderPasskeyCreatePrompt(msg, reply) {
    this._closeSaveBanner();
    const theme = this._getThemeTokens();
    const userLabel = msg.options?.user?.displayName || msg.options?.user?.name || msg.rpId;

    const banner = document.createElement('div');
    banner.className = 'nexxpass-save-banner';
    banner.style.cssText = [
      'all: initial',
      'position: fixed',
      'top: 16px',
      'right: 16px',
      'width: 320px',
      `background: ${theme.surface}`,
      `color: ${theme.text}`,
      `border: 1px solid ${theme.border}`,
      'border-radius: 20px',
      'backdrop-filter: blur(18px)',
      '-webkit-backdrop-filter: blur(18px)',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'padding: 16px',
      'z-index: 2147483647'
    ].join('; ') + ';';

    const title = document.createElement('div');
    title.style.cssText = `display: flex; align-items: center; gap: 8px; font-weight: 600; margin-bottom: 6px; color: ${theme.text};`;
    const icon = document.createElement('img');
    icon.src = chrome.runtime.getURL('assets/icons/icon-48.png');
    icon.alt = '';
    icon.style.cssText = `width: 20px; height: 20px; border-radius: 50%; border: 1px solid ${theme.border};`;
    const heading = document.createElement('span');
    heading.textContent = `Save passkey for ${msg.rpId}?`;
    title.appendChild(icon);
    title.appendChild(heading);

    const sub = document.createElement('div');
    sub.style.cssText = `font-size: 12px; color: ${theme.muted}; margin-bottom: 12px;`;
    sub.textContent = `Account: ${userLabel}`;

    const actions = document.createElement('div');
    actions.style.cssText = 'display: flex; gap: 8px; justify-content: flex-end;';

    const nativeBtn = document.createElement('button');
    nativeBtn.type = 'button';
    nativeBtn.textContent = 'Use Browser';
    nativeBtn.style.cssText = `all: initial; cursor: pointer; padding: 7px 12px; border-radius: 999px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.secondaryText}; font-size: 12px; font-weight: 500;`;
    nativeBtn.addEventListener('click', () => {
      this._closeSaveBanner();
      reply({ fallbackToNative: true });
    });

    const saveBtn = document.createElement('button');
    saveBtn.type = 'button';
    saveBtn.textContent = 'Save in NexxPass';
    saveBtn.style.cssText = `all: initial; cursor: pointer; padding: 7px 14px; border-radius: 999px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-size: 12px; font-weight: 600;`;
    saveBtn.addEventListener('click', async () => {
      saveBtn.textContent = 'Saving...';
      const resp = await this._safeSendMessage({
        type: 'registerPasskey',
        origin: msg.origin,
        requestJson: msg.requestJson
      });
      if (resp?.success && resp.data?.registrationResponseJson) {
        this._setVaultStatus('unlocked');
        this._closeSaveBanner();
        reply({ handled: true, credentialJson: resp.data.registrationResponseJson });
      } else {
        sub.textContent = resp?.error?.message || 'Could not save passkey.';
        sub.style.color = '#FF9800';
        saveBtn.textContent = 'Save in NexxPass';
      }
    });

    actions.appendChild(nativeBtn);
    actions.appendChild(saveBtn);
    banner.appendChild(title);
    banner.appendChild(sub);
    banner.appendChild(actions);
    document.body.appendChild(banner);
  }

  _renderPasskeyGetPrompt(msg, passkeys, needsUnlock, reply) {
    this._closeSaveBanner();
    const theme = this._getThemeTokens();

    const banner = document.createElement('div');
    banner.className = 'nexxpass-save-banner';
    banner.style.cssText = [
      'all: initial',
      'position: fixed',
      'top: 16px',
      'right: 16px',
      'width: 320px',
      `background: ${theme.surface}`,
      `color: ${theme.text}`,
      `border: 1px solid ${theme.border}`,
      'border-radius: 20px',
      'backdrop-filter: blur(18px)',
      '-webkit-backdrop-filter: blur(18px)',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'padding: 16px',
      'z-index: 2147483647'
    ].join('; ') + ';';

    const title = document.createElement('div');
    title.style.cssText = `display: flex; align-items: center; gap: 8px; font-weight: 600; margin-bottom: 8px; color: ${theme.text};`;
    const icon = document.createElement('img');
    icon.src = chrome.runtime.getURL('assets/icons/icon-48.png');
    icon.alt = '';
    icon.style.cssText = `width: 20px; height: 20px; border-radius: 50%; border: 1px solid ${theme.border};`;
    const heading = document.createElement('span');
    heading.textContent = `Sign in with passkey (${msg.rpId})`;
    title.appendChild(icon);
    title.appendChild(heading);
    banner.appendChild(title);

    const list = document.createElement('div');
    list.style.cssText = 'display: flex; flex-direction: column; gap: 6px; margin-bottom: 10px; max-height: 180px; overflow-y: auto;';

    if (needsUnlock) {
      const unlockBtn = document.createElement('button');
      unlockBtn.type = 'button';
      unlockBtn.textContent = 'Unlock NexxPass to view passkeys';
      unlockBtn.style.cssText = `all: initial; cursor: pointer; padding: 8px 14px; border-radius: 999px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-size: 12px; font-weight: 600; text-align: center;`;
      unlockBtn.addEventListener('click', async () => {
        unlockBtn.textContent = 'Unlocking…';
        const resp = await this._safeSendMessage({
          type: 'discoverPasskeys',
          rpId: msg.rpId,
          promptUnlock: true
        });
        if (resp?.success) {
          this._setVaultStatus('unlocked');
          const found = resp.data?.passkeys || [];
          if (found.length > 0) {
            this._renderPasskeyGetPrompt(msg, found, false, reply);
          } else {
            this._closeSaveBanner();
            reply({ fallbackToNative: true });
          }
        } else {
          unlockBtn.textContent = 'Unlock NexxPass to view passkeys';
        }
      });
      list.appendChild(unlockBtn);
    } else {
      for (const pk of passkeys) {
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; flex-direction: column; padding: 8px 10px; border-radius: 8px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text};`;
        const primary = document.createElement('span');
        primary.textContent = pk.userDisplayName || pk.userName || 'Passkey';
        primary.style.cssText = 'font-size: 13px; font-weight: 600;';
        const secondary = document.createElement('span');
        secondary.textContent = pk.userName || pk.rpId;
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted};`;
        item.appendChild(primary);
        item.appendChild(secondary);
        item.addEventListener('click', async () => {
          const authResp = await this._safeSendMessage({
            type: 'authenticatePasskey',
            origin: msg.origin,
            requestJson: msg.requestJson,
            credentialId: pk.credentialId
          });
          if (authResp?.success && authResp.data?.assertionResponseJson) {
            this._closeSaveBanner();
            reply({ handled: true, credentialJson: authResp.data.assertionResponseJson });
          }
        });
        list.appendChild(item);
      }
    }

    banner.appendChild(list);

    const actions = document.createElement('div');
    actions.style.cssText = 'display: flex; justify-content: flex-end;';
    const nativeBtn = document.createElement('button');
    nativeBtn.type = 'button';
    nativeBtn.textContent = 'Use Browser / Device';
    nativeBtn.style.cssText = `all: initial; cursor: pointer; padding: 6px 12px; border-radius: 999px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.secondaryText}; font-size: 12px;`;
    nativeBtn.addEventListener('click', () => {
      this._closeSaveBanner();
      reply({ fallbackToNative: true });
    });
    actions.appendChild(nativeBtn);
    banner.appendChild(actions);

    document.body.appendChild(banner);
  }

  /**
   * Handle messages from popup or background
   */
  async _handleMessage(request, sendResponse) {
    switch (request.type) {
      case 'vaultStatusUpdate':
        this._setVaultStatus(request.status);
        if (request.status !== 'unlocked' && this.activePopover && this.activePopoverContext) {
          this._renderAutofillPopover(
            this.activePopoverContext.anchor,
            this.activePopoverContext.fields,
            { success: false, locked: true, error: { code: 'VAULT_LOCKED' } }
          );
        }
        sendResponse({ received: true });
        break;

      case 'detectForms':
        this.scanForForms();
        sendResponse({ detected: this.detectedForms.size });
        break;

      case 'fillWithCredential': {
        const activeEl = this._getActiveElementDeep();
        const forms = Array.from(this.detectedForms.values());
        const form = forms.find(
          f => f.form && this._containsDeep(f.form, activeEl)
        ) || forms[0] || {
          formKind: 'login',
          usernameInputs: [],
          passwordInputs: [],
          otpInputs: []
        };
        await this._fillFormWithCredential(form, request.credentialId);
        sendResponse({ success: true });
        break;
      }

      case 'fillTotpCode': {
        const otpForm = Array.from(this.detectedForms.values()).find(f => f.formKind === 'totp');
        this._fillOtpInputs(otpForm?.otpInputs || [], request.code);
        sendResponse({ success: true });
        break;
      }

      case 'insertPassword': {
        const active = this._getActiveElementDeep();
        const targetInput = (active?.tagName === 'INPUT' && active.type === 'password')
          ? active
          : Array.from(this.detectedForms.values()).find(f => f.passwordInputs?.length > 0)?.passwordInputs[0];
        if (targetInput && request.password) {
          this._setInputValue(targetInput, request.password);
          sendResponse({ success: true });
        } else {
          sendResponse({ success: false, error: 'No password field detected' });
        }
        break;
      }

      case 'getPageInfo':
        sendResponse({
          url: window.location.href,
          domain: window.location.hostname,
          title: document.title,
          formCount: this.detectedForms.size
        });
        break;

      default:
        sendResponse({ error: 'Unknown message type' });
    }
  }

  /**
   * Monitor DOM for dynamically added forms, inputs, and 2FA setup elements
   */
  _setupMutationObserver() {
    this.mutationObserver = new MutationObserver((mutations) => {
      let shouldRescan = false;

      for (const mutation of mutations) {
        if (mutation.type === 'attributes') {
          const target = mutation.target;
          const affectsTrackedInput = Array.from(this.overlays.keys()).some(
            input => this._containsDeep(target, input)
          );
          if (target.matches?.('input, form') ||
              target.querySelector?.('input, form') ||
              affectsTrackedInput) {
            this._cleanupStaleOverlays();
            shouldRescan = true;
          }
          continue;
        }

        if (mutation.type === 'childList') {
          if (mutation.removedNodes.length > 0) {
            this._cleanupStaleOverlays();
            for (const node of mutation.removedNodes) {
              if (node.nodeType === 1 &&
                  (node.matches?.('form, input') ||
                   node.querySelector?.('form, input'))) {
                shouldRescan = true;
              }
            }
          }
          for (const node of mutation.addedNodes) {
            if (node.nodeType === 1) {
              if (node.shadowRoot) {
                this._observeShadowRoot(node.shadowRoot);
                shouldRescan = true;
              }
              if (node.matches?.('form, input, a[href^="otpauth://"], img, canvas, code')) {
                shouldRescan = true;
              } else if (node.querySelector?.('form, input, a[href^="otpauth://"], canvas, code')) {
                shouldRescan = true;
              } else if (node.tagName?.includes('-')) {
                // Custom element added; check if it or its shadow subtree hosts inputs
                shouldRescan = true;
              }
            }
          }
        }
      }

      if (shouldRescan) {
        this.scanForForms();
        this._scheduleTotpSetupScan();
      }
    });

    this.mutationObserver.observe(document.documentElement, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: OBSERVED_FORM_ATTRIBUTES
    });
  }

  /**
   * Clean up resources
   */
  destroy() {
    if (this.mutationObserver) {
      this.mutationObserver.disconnect();
    }
    if (this.intersectionObserver) {
      this.intersectionObserver.disconnect();
    }
    clearTimeout(this._totpScanTimer);
    window.removeEventListener('scroll', this._boundReposition, { capture: true });
    window.removeEventListener('resize', this._boundReposition);
    window.removeEventListener('focus', this._boundWindowFocus);
    document.removeEventListener('click', this._boundOutsideClick, true);
    this._closePopover();
    document.querySelectorAll('.nexxpass-autofill-overlay').forEach(el => el.remove());
    this.overlays.clear();
  }
}

// Initialize on page load
if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', () => {
    const detector = new FormDetector();
    window.formDetector = detector;
    detector.start();
  });
} else {
  const detector = new FormDetector();
  window.formDetector = detector;
  detector.start();
}

// Cleanup on page unload
window.addEventListener('beforeunload', () => {
  if (window.formDetector) {
    window.formDetector.destroy();
  }
});
