/**
 * NexxPass content script: Capture: what a submitted form holds (username, the new password on change
 * forms, cards, identities) and when to offer saving it (after the login
 * went through, not during a 2FA step).
 */

// How long a submitted login may keep its password field before it counts as failed.
const SAVE_ARM_TIMEOUT_MS = 10000;

nexxpassMixin(class FormDetectorCapture {
  /**
   * Picks the account name the user signed in or up with: an explicit
   * username/email field first, then a field that looks like one. Looks
   * before the password field first, then anywhere in the form.
   */
  _captureUsername(inputs, passwordInput) {
    const chosen = inputs.find(el => this._isChosenField(el, 'username') && (el.value || '').trim());
    if (chosen) return chosen;
    const idx = inputs.indexOf(passwordInput);
    const filled = (el) =>
      el.tagName === 'INPUT' &&
      ['text', 'email', 'tel', ''].includes((el.getAttribute('type') || 'text').toLowerCase()) &&
      (el.value || '').trim().length > 0 &&
      !this._isOtpInput(el) &&
      !this._isCardInput(el);
    const hint = (el) => `${el.name || ''} ${el.id || ''} ${el.placeholder || ''} ${el.getAttribute('aria-label') || ''}`
      .replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase();
    const notAName = (el) => !/\b(first|last|full|given|family|sur|display|nick)[\s_-]?name\b|\bsearch\b|\baddress\b|\bcity\b|\bzip\b|\bpostal\b|\bcompany\b/.test(hint(el));
    const tiers = [
      (el) => /\b(username|email)\b/.test((el.getAttribute('autocomplete') || '').toLowerCase()),
      (el) => (el.getAttribute('type') || '').toLowerCase() === 'email',
      (el) => {
        const h = hint(el).replace(/[_-]+/g, ' ');
        return (/\b(user|email|e mail|login|account|identifier|phone|mobile)\b/.test(h) ||
          NexxPassFieldEligibility.INTL_USERNAME_HINT.test(h) || NexxPassFieldEligibility.INTL_EMAIL_HINT.test(h)) && notAName(el);
      }
    ];
    const before = inputs.slice(0, Math.max(0, idx)).filter(filled);
    const all = inputs.filter(filled);
    for (const pool of [before, all]) {
      for (const tier of tiers) {
        const hits = pool.filter(tier);
        if (hits.length) return hits[hits.length - 1];
      }
    }
    const plain = before.filter(notAName);
    return plain.length === 1 ? plain[0] : null;
  }

  /**
   * Which filled password field holds the password to save. On a change or
   * sign-up form that is the new one (KeePassXC's getNewPassword idea):
   * fields marked current are skipped and the new + confirm fields must
   * agree. Returns { input, isChange } or null when it cannot tell.
   */
  _capturePassword(passwordInputs) {
    if (passwordInputs.length === 0) return null;
    if (passwordInputs.length === 1) return { input: passwordInputs[0], isChange: false };
    const detect = typeof NexxPassSignupDetect !== 'undefined' ? NexxPassSignupDetect : null;
    const current = detect ? passwordInputs.filter(el => detect.isCurrentPasswordField(el)) : [];
    let fresh = passwordInputs.filter(el => !current.includes(el));
    if (current.length === 0 && fresh.length >= 3) {
      // old / new / confirm without markup: the value typed twice is the new one.
      const counts = new Map();
      fresh.forEach(el => counts.set(el.value, (counts.get(el.value) || 0) + 1));
      const repeated = [...counts.entries()].find(([, n]) => n >= 2);
      if (!repeated) return null;
      const newOnes = fresh.filter(el => el.value === repeated[0]);
      return { input: newOnes[0], isChange: newOnes.length < fresh.length };
    }
    if (fresh.length === 0) return null;
    const values = new Set(fresh.map(el => el.value));
    if (values.size > 1) {
      // Two different values, nothing marked current: only trust a field that says it is new.
      if (current.length === 0 && fresh.length === 2 && detect &&
          detect.scoreNewPasswordField(fresh[1], {}).score >= detect.THRESHOLD &&
          detect.scoreNewPasswordField(fresh[0], {}).score < detect.THRESHOLD) {
        return { input: fresh[1], isChange: true };
      }
      return null; // new and confirm disagree: the user will retry, don't save a typo
    }
    return { input: fresh[0], isChange: current.length > 0 };
  }

  _isPasswordResetOrChangeForm(root, filledPasswords) {
    const url = window.location.href || '';
    if (/\/(reset[-_]?password|password[-_]?reset|forgot[-_]?password|change[-_]?password|update[-_]?password|set[-_]?password|new[-_]?password|recover|recovery)(\/|$|\?|#|\.)/i.test(url)) {
      return true;
    }
    const form = root && root !== document ? root : null;
    if (form) {
      const formHint = [
        form.getAttribute?.('action') || '',
        form.id || '',
        form.getAttribute?.('name') || '',
        typeof form.className === 'string' ? form.className : ''
      ].join(' ').toLowerCase();
      if (/\b(reset|change|update|set|recover|forgot)[\s_-]?password\b|\bpassword[\s_-]?(reset|change|update|recovery)\b/.test(formHint)) {
        return true;
      }
      const submitText = this._querySelectorAllDeep('button, input[type="submit"]', form)
        .map((b) => `${b.textContent || ''} ${b.value || ''}`).join(' ').toLowerCase();
      if (/\b(reset|change|update|save new|set new)[\s_-]?password\b/.test(submitText)) {
        return true;
      }
    }
    if (filledPasswords.length >= 2) {
      const inputs = root ? this._querySelectorAllDeep('input', root) : [];
      const hasEmailOrSignup = inputs.some((el) => (el.getAttribute('type') || '').toLowerCase() === 'email');
      const signupText = form ? `${form.getAttribute?.('action') || ''} ${form.id || ''}`.toLowerCase() : '';
      if (!hasEmailOrSignup && !/\b(register|sign[\s_-]?up|create[\s_-]?account)\b/.test(signupText)) {
        return true;
      }
    }
    return false;
  }

  _onEnterKeySubmit(event) {
    const el = this._eventTargetDeep(event);
    if (!el || el.tagName !== 'INPUT' || this._isOwnUi(el)) return;
    if (el.type !== 'password' && !this._isChosenField(el, 'password')) return;
    if (!el.value || !el.value.trim()) return;
    if (el.form) return; // Native <form> Enter fires submit event
    const container = this._closestDeep(el, '[role="form"], fieldset, section, main, div') || document.body;
    if (container) this._onFormSubmit(container);
  }

  _onPotentialSubmitClick(event) {
    const target = this._eventTargetDeep(event);
    const btn = this._closestDeep(target, 'button, input[type="submit"], [role="button"]');
    if (!btn) return;
    if (this._isOwnUi(btn)) {
      return;
    }
    // Only native submit controls inside a <form> fire the submit event;
    // <button type="button"> inside a <form> (common in SPA password resets) does not.
    const btnType = (btn.getAttribute('type') || (btn.tagName === 'BUTTON' ? 'submit' : '')).toLowerCase();
    if (btn.form && btnType === 'submit') return; // Handled by submit event
    const label = `${btn.textContent || ''} ${btn.value || ''} ${btn.getAttribute('aria-label') || ''}`.trim().toLowerCase();
    if (/\b(show|hide|reveal|toggle|copy|paste|clear|print|share|download|forgot|cancel|close|back|more)\b/.test(label)) return;
    if (/\breset\b/.test(label) && !/\b(password|passphrase|pin)\b/.test(label)) return;
    const container = this._closestDeep(btn, 'form, [role="form"], fieldset, section, main, div') || btn.getRootNode?.() || document.body;
    if (!container) return;
    const inputs = this._querySelectorAllDeep('input', container).filter(el => !el.disabled && el.type !== 'hidden');
    const hasSecretField = inputs.some(el =>
      el.type === 'password' || this._isCardInput(el) || this._isOtpInput(el)
    );
    const identitySignals = inputs.filter(el =>
      /street|address|zip|postal|first[-_\s]?name|last[-_\s]?name|given[-_\s]?name|family[-_\s]?name/.test(
        `${el.name || ''} ${el.id || ''} ${el.getAttribute('autocomplete') || ''}`.toLowerCase()
      )
    ).length;
    if (!hasSecretField && identitySignals < 2) return;
    this._onFormSubmit(container);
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

    const signature = [
      capture.recordType,
      capture.domain,
      capture.username || '',
      capture.totpSecret || '',
      (capture.password || '').length
    ].join('|');
    const now = Date.now();
    if (signature === this._lastPromptSignature && now - this._lastPromptAt < 2000) return;
    this._lastPromptSignature = signature;
    this._lastPromptAt = now;

    const seq = ++this._captureSeq;
    const startHost = window.location.hostname;
    const resp = await this._safeSendMessage({
      type: 'capturePendingSave',
      capture
    });
    if (resp?.error?.code === 'CONTEXT_INVALIDATED' || resp?.alreadySaved) return;
    if (seq !== this._captureSeq) return;
    if (window.location.hostname !== startHost) return;
    if (capture.recordType === 'login' && capture.password && !capture.totpSecret) {
      const passwordEl = this._querySelectorAllDeep('input[type="password"]', root)
        .find(el => el.value === capture.password) || null;
      this._armSaveBanner(
        capture,
        resp?.matchedCredential || null,
        passwordEl,
        seq,
        resp?.siteCredentials || [],
        resp?.folders || []
      );
      return;
    }
    this._renderSaveBanner(
      capture,
      resp?.matchedCredential || null,
      resp?.siteCredentials || [],
      resp?.folders || []
    );
  }

  _hasVisibleOtpStep() {
    return this._querySelectorAllDeep('input').some(el => this._isOtpInput(el) && this._isInputVisible(el));
  }

  /**
   * Shows the save prompt once the login has gone through, not on submit:
   * the password field goes away (or the URL changes; a full page load hands
   * over to the next page through the background's pending save). If the
   * field is still there after a while the login failed and nothing is
   * offered. While a 2FA code is being asked for, the prompt waits.
   */
  _armSaveBanner(capture, matchedCredential, passwordEl, seq, siteCredentials = [], folders = []) {
    const startedAt = Date.now();
    const startUrl = window.location.href;
    const setsPassword = capture.isPasswordChange || capture.generated || capture.isNewPassword;
    const tick = () => {
      if (seq !== this._captureSeq) return; // a newer submit took over
      const elapsed = Date.now() - startedAt;
      const done =
        !passwordEl ||
        !passwordEl.isConnected ||
        !this._isInputVisible(passwordEl) ||
        window.location.href !== startUrl ||
        // A change, reset or sign-up form that clears or disables itself has done its job.
        (setsPassword && (passwordEl.value !== capture.password || passwordEl.disabled || passwordEl.readOnly));
      if (done) {
        if (!this._hasVisibleOtpStep()) {
          this._renderSaveBanner(capture, matchedCredential, siteCredentials, folders);
          return;
        }
        if (elapsed < 120000) setTimeout(tick, 1000);
        return;
      }
      if (elapsed >= SAVE_ARM_TIMEOUT_MS) {
        // Still on the form with the same password: the login didn't work.
        this._safeSendMessage({ type: 'clearPendingSave' });
        return;
      }
      setTimeout(tick, 400);
    };
    setTimeout(tick, 400);
  }

  /**
   * A pending save handed over from the previous page. Not shown when this
   * page asks for the password again (the login failed and reloaded), and
   * held back while a 2FA code is being asked for.
   */
  _showHandedOverSave(pending) {
    const capture = pending?.capture;
    if (!capture) return;
    const loginAgain = capture.recordType === 'login' &&
      !capture.generated &&
      !capture.isPasswordChange &&
      !capture.isNewPassword &&
      this._querySelectorAllDeep('input[type="password"]').some(el =>
        this._isInputVisible(el) && this._isLoginPasswordCandidate(el, false)
      );
    if (loginAgain) {
      this._safeSendMessage({ type: 'clearPendingSave' });
      return;
    }
    const startedAt = Date.now();
    const show = () => {
      if (this._hasVisibleOtpStep() && Date.now() - startedAt < 120000) {
        setTimeout(show, 1000);
        return;
      }
      this._renderSaveBanner(
        capture,
        pending.matchedCredential || null,
        pending.siteCredentials || [],
        pending.folders || []
      );
    };
    show();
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
    const filledPasswords = inputs.filter(
      el => (el.type === 'password' || this._isChosenField(el, 'password')) &&
        !this._isOtpInput(el) && el.value.trim().length > 0 &&
        (el._nexxpassUserTyped || el._nexxpassFilledValue === el.value)
    );
    const passwordPick = this._capturePassword(filledPasswords);
    if (filledPasswords.length > 0 && !passwordPick) return null;
    const passwordInput = passwordPick?.input || null;
    if (passwordInput) {
      const primaryUserEl = this._captureUsername(inputs, filledPasswords[0]);
      let username = primaryUserEl ? primaryUserEl.value.trim() : '';

      // Fall back to multi-step cached username if step 1 was on a previous screen
      if (!username) {
        username = this._getCachedStepUsername();
      } else {
        this._cacheStepUsername(username);
      }

      // Extra fields of a plain login form (e.g. an account number). Sign-up and
      // change forms are skipped: their other fields are names, addresses and
      // the old or repeated password, not part of the login.
      const isSetPasswordForm = filledPasswords.length > 1 ||
        this._isAccountCreationForm(root && root !== document ? root : null);
      const customFields = [];
      for (const el of isSetPasswordForm ? [] : inputs) {
        if (el === passwordInput || el === primaryUserEl) continue;
        if (el.type === 'password') continue;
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

      const isPasswordResetOrChange = Boolean(passwordPick?.isChange) ||
        this._isPasswordResetOrChangeForm(root, filledPasswords);
      const isNewPassword = isPasswordResetOrChange ||
        filledPasswords.some((el) => (el.getAttribute('autocomplete') || '').toLowerCase().includes('new-password'));

      return {
        recordType: 'login',
        domain,
        url,
        title: domain,
        username,
        password: passwordInput.value,
        isPasswordChange: isPasswordResetOrChange,
        isNewPassword,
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
});
