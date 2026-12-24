/**
 * NexxPass content script: Filling: puts a picked entry into the page the way typing would, and
 * remembers multi-step usernames and recent 2FA codes for the next screen.
 */

const SPLIT_LOGIN_STORAGE_KEY = '__nexxpass_split_login_v1';
const RECENT_TOTP_STORAGE_KEY = '__nexxpass_recent_totp_v1';

nexxpassMixin(class FormDetectorFill {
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

      const { usernameEl, passwordEl, scopeEl } = this._resolveLoginFillTargets(fields);

      if (usernameEl && username) {
        this._setInputValue(usernameEl, username);
      }

      if (passwordEl && password) {
        this._setInputValue(passwordEl, password);
      }

      // Fill any OTP input present on the same form, and cache/copy TOTP for post-login 2FA screens
      if (totp) {
        const totpCode = totp.split('?')[0];
        this._saveRecentTotpForDomain(window.location.hostname, username, totpCode, credentialId);
        if (fields.otpInputs?.length > 0) {
          this._fillOtpInputs(fields.otpInputs, totpCode);
        } else {
          const inlineOtp = this._querySelectorAllDeep('input', scopeEl || document).find(
            el => this._isInputVisible(el) && this._isOtpInput(el)
          );
          if (inlineOtp) {
            this._setInputValue(inlineOtp, totpCode);
          }
        }
      }

      // Fill custom fields into matching inputs in the form
      if (Array.isArray(customFields) && customFields.length > 0) {
        this._fillCustomFields(scopeEl || document, customFields, [
          ...(usernameEl ? [usernameEl] : []),
          ...(passwordEl ? [passwordEl] : []),
          ...(fields.usernameInputs || []),
          ...(fields.passwordInputs || [])
        ]);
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
    if (el.tagName === 'SELECT') return this._setSelectValue(el, Array.isArray(value) ? value : [value]);
    return this._setInputValue(el, Array.isArray(value) ? value[0] : String(value));
  }

  /** Picks the option whose value or label is one of `candidates` (case and accents ignored). */
  _setSelectValue(select, candidates) {
    const fold = (v) => NexxPassSuggestFilter.fold(String(v ?? '')).trim();
    const wanted = candidates.map(fold).filter(Boolean);
    const option = [...select.options].find(o => wanted.includes(fold(o.value)) || wanted.includes(fold(o.textContent)));
    if (!option) return false;
    return this._setInputValue(select, option.value);
  }

  _fillCardFields(fields, data) {
    const ci = fields.cardInputs || {};
    const mm = data.expMonth ? String(data.expMonth).padStart(2, '0') : '';
    const yyyy = data.expYear ? String(data.expYear) : '';
    this._putProfileValue(ci.cardholderName, data.cardholderName);
    this._putProfileValue(ci.cardNumber, data.cardNumber);
    if (mm) this._putProfileValue(ci.expMonth, [mm, String(Number(mm))]);
    if (yyyy && ci.expYear) {
      const maxLen = parseInt(ci.expYear.getAttribute('maxlength') || '4', 10);
      const short = yyyy.slice(-2);
      this._putProfileValue(ci.expYear, ci.expYear.tagName === 'SELECT' ? [yyyy, short] : (maxLen === 2 ? short : yyyy));
    }
    if (mm && yyyy) this._putProfileValue(ci.exp, `${mm}/${yyyy.slice(-2)}`);
    this._putProfileValue(ci.cardCode, data.cardCode);
  }

  _fillIdentityFields(fields, data) {
    const ii = fields.identityInputs || {};
    const values = { ...data, ...NexxPassFill.identityNames(data) };
    for (const key of ['fullName', 'givenName', 'familyName', 'email', 'phone', 'streetAddress',
      'extendedAddress', 'locality', 'region', 'postalCode', 'country', 'company']) {
      this._putProfileValue(ii[key], values[key]);
    }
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
        // Exact name, or the whole saved name as a word of the field's name:
        // a short name like "id" must not match "valid_until" or "paid".
        if (candidates.some(c => c === key)) return true;
        if (key.length < 3) return false;
        const word = new RegExp(`(^|[^a-z0-9])${key.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}($|[^a-z0-9])`);
        return candidates.some(c => word.test(c));
      });
      if (match) {
        inputs.splice(inputs.indexOf(match), 1); // one saved field per input
        this._setInputValue(match, cf.value);
      }
    }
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
  }
};
if (typeof module !== 'undefined') module.exports = { NexxPassFill };

