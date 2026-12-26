/**
 * NexxPass content script: Filling: puts a picked entry into the page the way typing would, and
 * remembers multi-step usernames and recent 2FA codes for the next screen.
 */

const SPLIT_LOGIN_STORAGE_KEY = '__nexxpass_split_login_v1';
const RECENT_TOTP_STORAGE_KEY = '__nexxpass_recent_totp_v1';

nexxpassMixin(class FormDetectorFill {
  /**
   * Copies a secret (password, 2FA code, generated password) to the clipboard
   * and schedules automatic clearing after the user's configured timeout
   * (default 30s; 0 disables auto-clear).
   */
  async _copySecretToClipboard(secret) {
    if (!secret) return false;
    const text = String(secret);
    try {
      await navigator.clipboard?.writeText?.(text);
    } catch (_) {
      return false;
    }
    const sec = typeof this._clipboardClearSec === 'number' && Number.isFinite(this._clipboardClearSec)
      ? this._clipboardClearSec
      : 30;
    if (this._clipboardClearTimer) {
      clearTimeout(this._clipboardClearTimer);
      this._clipboardClearTimer = null;
    }
    this._lastCopiedSecret = text;
    if (sec > 0) {
      this._clipboardClearTimer = setTimeout(() => {
        this._clearCopiedSecretIfMatch(text);
      }, sec * 1000);
      this._safeSendMessage({ type: 'scheduleClipboardClear', delaySec: sec }).catch(() => {});
    }
    return true;
  }

  /**
   * Clears the clipboard when it still holds a secret copied by NexxPass.
   * Silently skips if the page isn't focused or if the user copied something else.
   */
  async _clearCopiedSecretIfMatch(expectedSecret = null) {
    if (this._clipboardClearTimer) {
      clearTimeout(this._clipboardClearTimer);
      this._clipboardClearTimer = null;
    }
    const target = expectedSecret != null ? expectedSecret : this._lastCopiedSecret;
    if (expectedSecret != null && this._lastCopiedSecret !== expectedSecret) return;
    if (typeof document !== 'undefined' && document.hasFocus && !document.hasFocus()) return;
    try {
      if (target && typeof navigator.clipboard?.readText === 'function') {
        try {
          const current = await navigator.clipboard.readText();
          if (current !== target) {
            this._lastCopiedSecret = null;
            return;
          }
        } catch (_) {
          // readText requires clipboard-read permission; proceed with clear when still our last secret
        }
      }
      await navigator.clipboard?.writeText?.('');
    } catch (_) {}
    this._lastCopiedSecret = null;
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
    this._copySecretToClipboard(clean).catch(() => {});
  }

  /**
   * Resolve both the username and password inputs together so selecting a credential
   * from either field fills the entire login form in one action (including SPAs without <form>).
   */
  _resolveLoginFillTargets(fields) {
    let usernameEl = (fields?.usernameInputs || []).find(
      (el) => el?.isConnected && this._isInputVisible(el)
    ) || null;
    let passwordEl = (fields?.passwordInputs || []).find(
      (el) => el?.isConnected && this._isInputVisible(el)
    ) || null;

    const anchor = usernameEl || passwordEl || this._getActiveElementDeep();
    const formEl =
      fields?.form ||
      anchor?.form ||
      (anchor ? this._closestDeep(anchor, 'form') : null) ||
      null;
    const scopeEl =
      formEl ||
      (anchor ? this._closestDeep(anchor, 'fieldset, [role="form"], section, main') : null) ||
      document;

    if (!passwordEl) {
      const findPasswordIn = (root) => {
        const candidates = this._querySelectorAllDeep('input[type="password"]', root).filter(
          (el) => this._isInputVisible(el) && !this._isOtpInput(el)
        );
        if (candidates.length === 0) return null;
        if (usernameEl) {
          const allInRoot = this._querySelectorAllDeep('input', root);
          const uIdx = allInRoot.indexOf(usernameEl);
          if (uIdx >= 0) {
            const afterUser = candidates.find((pw) => allInRoot.indexOf(pw) > uIdx);
            if (afterUser) return afterUser;
          }
        }
        return candidates[0];
      };
      passwordEl = findPasswordIn(scopeEl) || (scopeEl !== document ? findPasswordIn(document) : null);
    }

    if (!usernameEl && passwordEl) {
      const findUsernameIn = (root) => {
        const allInputs = this._querySelectorAllDeep('input', root);
        const pIdx = allInputs.indexOf(passwordEl);
        const limit = pIdx >= 0 ? pIdx : allInputs.length;
        for (let i = limit - 1; i >= 0; i--) {
          const el = allInputs[i];
          if (
            this._isInputVisible(el) &&
            this._isUsernameCandidate(el, {
              hasPasswordField: true,
              loginContext: this._hasLoginFormContext(formEl),
              isAccountCreationForm: this._isAccountCreationForm(formEl)
            })
          ) {
            return el;
          }
        }
        return null;
      };
      usernameEl = findUsernameIn(scopeEl) || (scopeEl !== document ? findUsernameIn(document) : null);
    }

    return { usernameEl, passwordEl, scopeEl };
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
        const filled = this._fillCardFields(fields, data);
        if (filled.targets.length) {
          this._flashFilledFields(filled.targets);
          this._showFillFeedback(filled);
        }
        // Coordinate sibling payment iframes (Stripe / Braintree / Adyen / Shopify)
        this._safeSendMessage({
          type: 'fillCardAcrossFrames',
          credentialId
        }).catch(() => {});
        return;
      }

      if (recordType === 'identity') {
        const filled = this._fillIdentityFields(fields, data);
        if (filled.targets.length) {
          this._flashFilledFields(filled.targets);
          this._showFillFeedback(filled);
        }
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
        const otpTargets = fields.otpInputs?.length ? fields.otpInputs : [];
        const previous = otpTargets.map((el) => ({ el, value: el.value }));
        this._fillOtpInputs(fields.otpInputs, totpCode);
        if (otpTargets.length) {
          this._flashFilledFields(otpTargets);
          this._showFillFeedback({ previous, targets: otpTargets });
        }
        return;
      }

      const { usernameEl, passwordEl, scopeEl } = this._resolveLoginFillTargets(fields);
      const previous = [];
      const filledTargets = [];
      const recordAndFill = (el, val) => {
        if (!el || !val) return;
        const prev = el.value;
        if (this._setInputValue(el, val)) {
          previous.push({ el, value: prev });
          filledTargets.push(el);
        }
      };

      if (usernameEl && username) {
        recordAndFill(usernameEl, username);
      }

      if (passwordEl && password) {
        recordAndFill(passwordEl, password);
      }

      // Fill any OTP input present on the same form, and cache/auto-copy TOTP for post-login 2FA screens
      let totpCopied = false;
      if (totp) {
        const totpCode = totp.split('?')[0];
        this._saveRecentTotpForDomain(window.location.hostname, username, totpCode, credentialId);
        if (fields.otpInputs?.length > 0) {
          fields.otpInputs.forEach((el) => previous.push({ el, value: el.value }));
          this._fillOtpInputs(fields.otpInputs, totpCode);
          filledTargets.push(...fields.otpInputs);
        } else {
          const inlineOtp = this._querySelectorAllDeep('input', scopeEl || document).find(
            el => this._isInputVisible(el) && this._isOtpInput(el)
          );
          if (inlineOtp) {
            recordAndFill(inlineOtp, totpCode);
          } else if (totpCode) {
            // 1Password-style: copy the 2FA code automatically for the upcoming 2FA step.
            this._copySecretToClipboard(totpCode).catch(() => {});
            totpCopied = true;
          }
        }
      }

      // Fill custom fields into matching inputs in the form
      if (Array.isArray(customFields) && customFields.length > 0) {
        const customFilled = this._fillCustomFields(scopeEl || document, customFields, [
          ...(usernameEl ? [usernameEl] : []),
          ...(passwordEl ? [passwordEl] : []),
          ...(fields.usernameInputs || []),
          ...(fields.passwordInputs || [])
        ]);
        if (Array.isArray(customFilled)) {
          for (const entry of customFilled) {
            previous.push({ el: entry.el, value: entry.prev });
            filledTargets.push(entry.el);
          }
        }
      }

      if (filledTargets.length > 0) {
        this._flashFilledFields(filledTargets);
        this._showFillFeedback({ previous, targets: filledTargets, totpCopied });
      }
    } catch (err) {
      console.error('[NexxPass] Failed to fill form:', err);
    }
  }

  /**
   * Profile data (cards, addresses, contact details) only goes into fields
   * the person can see, in the form they picked it for: a field hidden,
   * parked off the page or covered by something else is skipped, so a page
   * can't collect a phone number or address behind a visible name field.
   */
  _putProfileValue(el, value) {
    if (!el || value == null || value === '') return false;
    if (!this._isInputVisible(el) || !this._isFillTargetExposed(el)) return false;
    const list = Array.isArray(value) ? value : [value];
    if (el.tagName === 'SELECT') return this._setSelectValue(el, list);
    if (this._isCustomDropdown(el)) return this._setCustomDropdownValue(el, list);
    return this._setInputValue(el, String(list[0]));
  }

  _isCustomDropdown(el) {
    if (!el || el.tagName === 'SELECT') return false;
    const role = (el.getAttribute('role') || '').toLowerCase();
    const popup = (el.getAttribute('aria-haspopup') || '').toLowerCase();
    return role === 'combobox' || popup === 'listbox';
  }

  /** Picks the option whose value or label matches `candidates` (case, accents and common aliases ignored). */
  _setSelectValue(select, candidates) {
    const fold = (v) => NexxPassSuggestFilter.fold(String(v ?? '')).trim();
    const wanted = NexxPassFill.dropdownCandidates(candidates).map(fold).filter(Boolean);
    const opts = [...select.options];
    const option =
      opts.find(o => wanted.includes(fold(o.value)) || wanted.includes(fold(o.textContent))) ||
      opts.find(o => {
        const text = fold(o.textContent);
        return wanted.some(w => w.length >= 2 && (text.startsWith(w + ' ') || text.startsWith(w + ' -') || text.endsWith(' ' + w)));
      });
    if (!option) return false;
    return this._setInputValue(select, option.value);
  }

  /**
   * Fills custom SPA dropdowns (React Select, Radix UI, MUI Select/Autocomplete,
   * Headless UI) that expose ARIA `role="combobox"` / `aria-haspopup="listbox"`
   * and render `[role="option"]` items inside a listbox portal.
   */
  _setCustomDropdownValue(el, candidates) {
    const fold = (v) => NexxPassSuggestFilter.fold(String(v ?? '')).trim();
    const wanted = NexxPassFill.dropdownCandidates(candidates).map(fold).filter(Boolean);
    if (!wanted.length) return false;

    const findMatchingOption = () => {
      const roots = [];
      const ctrlIds = `${el.getAttribute('aria-controls') || ''} ${el.getAttribute('aria-owns') || ''}`
        .split(/\s+/).filter(Boolean);
      const docRoot = el.getRootNode?.() || document;
      for (const id of ctrlIds) {
        const node = docRoot.getElementById?.(id) || document.getElementById(id);
        if (node) roots.push(node);
      }
      if (!roots.length) {
        const listboxes = this._querySelectorAllDeep('[role="listbox"]', document)
          .filter(lb => this._isInputVisible(lb));
        roots.push(...listboxes);
      }
      const options = [];
      for (const r of roots) {
        for (const opt of this._querySelectorAllDeep('[role="option"]', r)) {
          if (opt.getAttribute('aria-disabled') === 'true') continue;
          options.push(opt);
        }
      }
      if (!options.length) return null;
      const optValues = (opt) => [
        opt.getAttribute('data-value'),
        opt.getAttribute('value'),
        opt.textContent
      ].map(fold).filter(Boolean);

      return (
        options.find(opt => optValues(opt).some(v => wanted.includes(v))) ||
        options.find(opt => optValues(opt).some(v =>
          wanted.some(w => w.length >= 2 && (v.startsWith(w + ' ') || v.startsWith(w + ' -') || v.endsWith(' ' + w)))
        )) ||
        null
      );
    };

    const pickOption = (opt) => {
      for (const evName of ['pointerdown', 'mousedown', 'mouseup']) {
        opt.dispatchEvent(new MouseEvent(evName, { bubbles: true, cancelable: true }));
      }
      opt.click();
      el._nexxpassFilledValue = opt.textContent?.trim() || String(candidates[0]);
      return true;
    };

    // Open the custom listbox
    try { el.focus({ preventScroll: true }); } catch (_) {}
    el.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
    el.click();

    const syncMatch = findMatchingOption();
    if (syncMatch) return pickOption(syncMatch);

    // Portal-based UI libraries (Radix, MUI, React Select) mount options on the next frame.
    const tryAsync = (attempt) => {
      const match = findMatchingOption();
      if (match) {
        pickOption(match);
        this._flashFilledFields?.([el]);
        return;
      }
      if (attempt < 2) {
        setTimeout(() => tryAsync(attempt + 1), attempt === 0 ? 30 : 70);
      } else {
        el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
      }
    };
    setTimeout(() => tryAsync(0), 20);
    return true;
  }

  /**
   * Receives coordinated payment-card data from background.js when the user
   * picked a card in a sibling payment frame (e.g. Stripe cc-number iframe ->
   * fills cc-exp and cc-csc iframes + top-level cc-name).
   */
  _fillCardFrame(cardData) {
    if (!cardData || cardData.recordType !== 'card') return 0;
    let cardForms = Array.from(this.detectedForms.values()).filter((f) => f.formKind === 'card');
    if (cardForms.length === 0) {
      this._scanForCardAndIdentityFields();
      cardForms = Array.from(this.detectedForms.values()).filter((f) => f.formKind === 'card');
    }
    let filledCount = 0;
    for (const f of cardForms) {
      const res = this._fillCardFields(f, cardData);
      if (res.targets.length) {
        filledCount += res.targets.length;
        this._flashFilledFields(res.targets);
      }
    }
    return filledCount;
  }

  _fillCardFields(fields, data) {
    const ci = fields.cardInputs || {};
    const mm = data.expMonth ? String(data.expMonth).padStart(2, '0') : '';
    const yyyy = data.expYear ? String(data.expYear) : '';
    const previous = [];
    const targets = [];
    const put = (el, val) => {
      if (!el) return;
      const prev = el.value;
      if (this._putProfileValue(el, val)) {
        previous.push({ el, value: prev });
        targets.push(el);
      }
    };
    put(ci.cardholderName, data.cardholderName);
    put(ci.cardNumber, data.cardNumber);
    if (mm) put(ci.expMonth, [mm, String(Number(mm))]);
    if (yyyy && ci.expYear) {
      const maxLen = parseInt(ci.expYear.getAttribute('maxlength') || '4', 10);
      const short = yyyy.slice(-2);
      put(ci.expYear, ci.expYear.tagName === 'SELECT' ? [yyyy, short] : (maxLen === 2 ? short : yyyy));
    }
    if (mm && yyyy) put(ci.exp, `${mm}/${yyyy.slice(-2)}`);
    put(ci.cardCode, data.cardCode);
    return { previous, targets };
  }

  _fillIdentityFields(fields, data) {
    const ii = fields.identityInputs || {};
    const values = { ...data, ...NexxPassFill.identityNames(data) };
    const previous = [];
    const targets = [];
    for (const key of ['fullName', 'givenName', 'familyName', 'email', 'phone', 'streetAddress',
      'extendedAddress', 'locality', 'region', 'postalCode', 'country', 'company']) {
      const el = ii[key];
      if (!el) continue;
      const prev = el.value;
      if (this._putProfileValue(el, values[key])) {
        previous.push({ el, value: prev });
        targets.push(el);
      }
    }
    return { previous, targets };
  }

  _fillCustomFields(scope, customFields, excludeInputs = []) {
    const inputs = this._querySelectorAllDeep('input, select, textarea', scope).filter(
      el => !el.disabled && !el.readOnly && el.type !== 'hidden' && !excludeInputs.includes(el)
    );
    const filled = [];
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
        // Exact name, or the whole saved name as a word of the field's name:
        // a short name like "id" must not match "valid_until" or "paid".
        if (candidates.some(c => c === key)) return true;
        if (key.length < 3) return false;
        const word = new RegExp(`(^|[^a-z0-9])${key.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}($|[^a-z0-9])`);
        return candidates.some(c => word.test(c));
      });
      if (match) {
        inputs.splice(inputs.indexOf(match), 1); // one saved field per input
        const prev = match.value;
        if (this._setInputValue(match, cf.value)) {
          filled.push({ el: match, prev });
        }
      }
    }
    return filled;
  }

  /**
   * Brief visual confirmation outline over filled fields inside the closed
   * shadow root (never touches page styles; skipped on prefers-reduced-motion).
   */
  _flashFilledFields(targets) {
    if (!Array.isArray(targets) || !targets.length) return;
    if (window.matchMedia?.('(prefers-reduced-motion: reduce)')?.matches) return;
    const theme = this._getThemeTokens();
    const root = this._uiRoot();
    const flashes = [];
    for (const el of targets) {
      if (!el?.isConnected || !this._isInputVisible(el)) continue;
      const rect = el.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) continue;
      const box = document.createElement('div');
      box.className = 'nexxpass-fill-flash';
      box.setAttribute('aria-hidden', 'true');
      box.style.cssText = [
        'all: initial',
        'position: absolute',
        `left: ${Math.round(rect.left + window.scrollX)}px`,
        `top: ${Math.round(rect.top + window.scrollY)}px`,
        `width: ${Math.round(rect.width)}px`,
        `height: ${Math.round(rect.height)}px`,
        'box-sizing: border-box',
        'border-radius: 6px',
        `border: 1.5px solid ${theme.green}`,
        'background: rgba(22, 163, 74, 0.08)',
        'pointer-events: none',
        'transition: opacity 420ms ease',
        'z-index: 2147483646'
      ].join('; ') + ';';
      root.appendChild(box);
      flashes.push(box);
    }
    if (!flashes.length) return;
    setTimeout(() => {
      flashes.forEach((b) => { b.style.opacity = '0'; });
      setTimeout(() => flashes.forEach((b) => b.remove()), 450);
    }, 220);
  }

  _closeFillFeedback() {
    if (this._fillFeedbackTimer) {
      clearTimeout(this._fillFeedbackTimer);
      this._fillFeedbackTimer = null;
    }
    this._uiShadow?.querySelectorAll('.nexxpass-fill-toast').forEach((el) => {
      el._nexxpassObserver?.disconnect();
      el.remove();
    });
  }

  /**
   * 1Password-style unobtrusive post-fill pill ("Filled" / "Filled · 2FA code copied")
   * with a one-click Undo button that restores every modified field's prior value.
   */
  _showFillFeedback({ previous = [], targets = [], totpCopied = false } = {}) {
    if (!previous.length && !totpCopied) return;
    this._closeFillFeedback();
    const theme = this._getThemeTokens();
    const toast = document.createElement('div');
    toast.className = 'nexxpass-fill-toast';
    toast.setAttribute('role', 'status');
    toast.style.cssText = [
      'all: initial',
      'position: fixed',
      'bottom: 16px',
      'right: 16px',
      'display: inline-flex',
      'align-items: center',
      'gap: 10px',
      'padding: 8px 12px',
      `background: ${theme.surface}`,
      `color: ${theme.text}`,
      `border: 1px solid ${theme.border}`,
      'border-radius: 10px',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", sans-serif',
      'font-size: 12.5px',
      'z-index: 2147483647'
    ].join('; ') + ';';

    const dot = document.createElement('span');
    dot.setAttribute('aria-hidden', 'true');
    dot.style.cssText = `all: initial; display: inline-block; width: 7px; height: 7px; border-radius: 50%; background: ${theme.green}; flex: none;`;

    const msg = document.createElement('span');
    const text = totpCopied ? nexxpassT('filledWith2faNotice') : nexxpassT('filledNotice');
    msg.textContent = text;
    msg.style.cssText = `all: initial; font-family: inherit; font-size: 12.5px; font-weight: 550; color: ${theme.text};`;
    toast.append(dot, msg);

    if (previous.length > 0) {
      const undo = document.createElement('button');
      undo.type = 'button';
      undo.dataset.nexxpassUndo = '1';
      undo.textContent = nexxpassT('undoFill');
      undo.style.cssText = `all: initial; cursor: pointer; padding: 3px 8px; border-radius: 6px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.text}; font-family: inherit; font-size: 11.5px; font-weight: 600;`;
      undo.addEventListener('mouseenter', () => { undo.style.background = theme.cardHover; });
      undo.addEventListener('mouseleave', () => { undo.style.background = theme.secondaryBg; });
      this._onTrustedClick(undo, () => {
        for (const { el, value } of previous) {
          if (el?.isConnected) {
            this._setInputValue(el, value ?? '');
            delete el._nexxpassFilledValue;
          }
        }
        this._lastFilled = null;
        this._closeFillFeedback();
      });
      toast.appendChild(undo);
    }

    toast.dataset.nexxpassGuard = '1';
    toast._nexxpassShownAt = performance.now();
    this._uiRoot().appendChild(toast);
    this._announce?.(text);
    this._fillFeedbackTimer = setTimeout(() => this._closeFillFeedback(), 4500);
  }

  /**
   * A password only goes into a field the user can see: when the field is on
   * screen, the element at its centre must be the field (or its label or
   * wrapper), not something laid over it. Off-screen fields can't be checked
   * and are allowed.
   */
  _isFillTargetExposed(input) {
    const rect = input.getBoundingClientRect();
    const cx = rect.left + rect.width / 2;
    const cy = rect.top + rect.height / 2;
    if (cx < 0 || cy < 0 || cx >= window.innerWidth || cy >= window.innerHeight) return true;
    const root = input.getRootNode?.();
    const hit = (root && typeof root.elementFromPoint === 'function' ? root : document).elementFromPoint(cx, cy);
    if (!hit) return true;
    if (hit === this._uiHost) return true;
    return hit === input || input.contains(hit) || hit.contains(input) ||
      (hit.tagName === 'LABEL' && hit.control === input);
  }

  _setInputValue(input, value) {
    if (input?.tagName === 'INPUT' && (input.getAttribute('type') || '').toLowerCase() === 'password' &&
        !this._isFillTargetExposed(input)) {
      console.warn('[NexxPass] Skipped a password field covered by another element.');
      return false;
    }
    const proto = input.tagName === 'SELECT'
      ? HTMLSelectElement.prototype
      : input.tagName === 'TEXTAREA'
        ? HTMLTextAreaElement.prototype
        : HTMLInputElement.prototype;
    const descriptor = Object.getOwnPropertyDescriptor(proto, 'value');
    const assign = () => {
      if (descriptor?.set) {
        descriptor.set.call(input, value);
      } else {
        input.value = value;
      }
    };
    if (input.tagName === 'SELECT') {
      assign();
      input.dispatchEvent(new Event('input', { bubbles: true }));
      input.dispatchEvent(new Event('change', { bubbles: true }));
      return true;
    }
    // The events a person typing produces (Bitwarden's sequence, plus the
    // InputEvent data Bramble sends), so framework-controlled inputs, masks and
    // split code boxes take the value instead of reverting it.
    try { input.focus({ preventScroll: true }); } catch (_) {}
    const eventInit = { bubbles: true, composed: true };
    input.dispatchEvent(new KeyboardEvent('keydown', eventInit));
    input.dispatchEvent(new InputEvent('beforeinput', {
      ...eventInit, cancelable: true, inputType: 'insertReplacementText', data: value
    }));
    assign();
    input.dispatchEvent(new InputEvent('input', { ...eventInit, inputType: 'insertReplacementText', data: value }));
    input.dispatchEvent(new KeyboardEvent('keyup', eventInit));
    input.dispatchEvent(new Event('change', { bubbles: true }));
    input._nexxpassFilledValue = value;
    return true;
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
});

/** Pure helpers, exported for tests. */
const NexxPassFill = {
  /**
   * The names an identity can fill, whichever way it was saved: a page asks
   * for first and last name while the identity holds only "Ana Silva", or the
   * reverse. A full name splits at its last space (the family name is the
   * last word; "Ana Maria Silva" → "Ana Maria" + "Silva").
   */
  identityNames(data) {
    const clean = (v) => String(v ?? '').replace(/\s+/g, ' ').trim();
    let fullName = clean(data?.fullName);
    let givenName = clean(data?.givenName);
    let familyName = clean(data?.familyName);
    const middle = clean(data?.middleName);
    if (!fullName && (givenName || familyName)) {
      fullName = [givenName, middle, familyName].filter(Boolean).join(' ');
    }
    if (fullName && !givenName && !familyName) {
      const cut = fullName.lastIndexOf(' ');
      if (cut > 0) {
        givenName = fullName.slice(0, cut);
        familyName = fullName.slice(cut + 1);
      } else {
        givenName = fullName;
      }
    }
    return { fullName, givenName, familyName };
  },

  /**
   * Expands short codes into equivalent full labels (and vice versa) so
   * country and expiry dropdowns match regardless of whether the UI lists
   * "US" or "United States", "03" or "March".
   */
  dropdownCandidates(candidates) {
    const COUNTRY_ALIASES = {
      us: ['united states', 'united states of america', 'usa'],
      gb: ['united kingdom', 'uk', 'great britain'],
      uk: ['united kingdom', 'gb', 'great britain'],
      ca: ['canada'],
      fr: ['france'],
      de: ['germany', 'deutschland'],
      es: ['spain', 'espana'],
      it: ['italy', 'italia'],
      nl: ['netherlands', 'holland'],
      au: ['australia'],
      nz: ['new zealand'],
      jp: ['japan'],
      ch: ['switzerland'],
      se: ['sweden'],
      ie: ['ireland'],
      in: ['india'],
      br: ['brazil', 'brasil'],
      mx: ['mexico'],
      sg: ['singapore'],
      rw: ['rwanda'],
      ke: ['kenya'],
      za: ['south africa']
    };
    const MONTHS = [
      ['01', '1', 'jan', 'january'],
      ['02', '2', 'feb', 'february'],
      ['03', '3', 'mar', 'march'],
      ['04', '4', 'apr', 'april'],
      ['05', '5', 'may'],
      ['06', '6', 'jun', 'june'],
      ['07', '7', 'jul', 'july'],
      ['08', '8', 'aug', 'august'],
      ['09', '9', 'sep', 'sept', 'september'],
      ['10', 'oct', 'october'],
      ['11', 'nov', 'november'],
      ['12', 'dec', 'december']
    ];
    const out = [];
    const seen = new Set();
    const push = (v) => {
      const s = String(v ?? '').trim();
      if (!s) return;
      const k = s.toLowerCase();
      if (seen.has(k)) return;
      seen.add(k);
      out.push(s);
    };
    for (const raw of candidates || []) {
      const s = String(raw ?? '').trim();
      if (!s) continue;
      push(s);
      const lower = s.toLowerCase();
      if (COUNTRY_ALIASES[lower]) {
        for (const a of COUNTRY_ALIASES[lower]) push(a);
      } else {
        for (const [code, names] of Object.entries(COUNTRY_ALIASES)) {
          if (names.includes(lower)) {
            push(code);
            for (const a of names) push(a);
          }
        }
      }
      const mGroup = MONTHS.find((g) => g.includes(lower));
      if (mGroup) {
        for (const a of mGroup) push(a);
      }
    }
    return out;
  }
};
if (typeof module !== 'undefined') module.exports = { NexxPassFill };

