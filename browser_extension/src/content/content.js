/**
 * NexxPass Content Script
 *
 * Runs on every web page. Responsible for:
 * - Detecting login forms and password fields (BR-02)
 * - Displaying autofill UI overlays
 * - Handling credential fill requests
 * - Detecting save/update prompts
 */

// Import native messaging client
// (In production, this would be loaded via module bundler)

class FormDetector {
  constructor() {
    this.detectedForms = new Map(); // Map of form element -> detected fields
    this.overlays = new Map(); // Map of input element -> overlay element
    this.activePopover = null;
    this._lastFilled = null;
    this.observerActive = false;
    this.mutationObserver = null;
    this.intersectionObserver = null;
    this._repositionRaf = null;
    this._boundReposition = () => this._scheduleReposition();
    this._boundOutsideClick = (e) => {
      if (this.activePopover && !this.activePopover.contains(e.target) && !e.target.closest?.('.nexxpass-autofill-overlay')) {
        this._closePopover();
      }
    };
  }

  /**
   * Start monitoring the page for login forms
   */
  start() {
    console.log('[NexxPass] Content script started');
    
    // Initial scan on page load
    this.scanForForms();
    
    // Monitor for dynamically added forms (SPAs)
    this._setupMutationObserver();

    // Keep overlays aligned with inputs on scroll/resize
    window.addEventListener('scroll', this._boundReposition, { capture: true, passive: true });
    window.addEventListener('resize', this._boundReposition, { passive: true });
    document.addEventListener('click', this._boundOutsideClick, true);
    document.addEventListener('submit', (e) => this._onFormSubmit(e.target), true);
    document.addEventListener('click', (e) => this._onPotentialSubmitClick(e), true);
    window.addEventListener('message', (e) => this._onWebAuthnMessage(e));
    
    // Listen for messages from popup/background
    chrome.runtime.onMessage.addListener((request, sender, sendResponse) => {
      this._handleMessage(request, sendResponse);
      return true;
    });

    // Signal to background that content script is ready
    this._safeSendMessage({
      type: 'contentScriptReady',
      url: window.location.href,
      domain: window.location.hostname
    }).then((resp) => {
      if (resp?.pendingSave?.capture) {
        this._renderSaveBanner(resp.pendingSave.capture, resp.pendingSave.matchedCredential || null);
      }
    });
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
   * Scan page for login forms (BR-02)
   */
  scanForForms() {
    const forms = document.querySelectorAll('form');
    console.log(`[NexxPass] Found ${forms.length} forms on page`);

    forms.forEach(form => {
      this._analyzeForm(form);
    });

    // Also scan for standalone input groups (some SPAs don't use <form>)
    const passwordInputs = document.querySelectorAll('input[type="password"]');
    passwordInputs.forEach(input => {
      if (!this.detectedForms.has(input)) {
        this._analyzeStandalonePasswordField(input);
      }
    });

    // Also attach to standalone / email-first login inputs (e.g. multi-step sign-in)
    const emailOrUserInputs = document.querySelectorAll(
      'input[type="email"], input[autocomplete="username"], input[autocomplete="email"]'
    );
    emailOrUserInputs.forEach(input => {
      if (!input._nexxpassOverlay && this._isInputVisible(input)) {
        const existing = Array.from(this.detectedForms.values()).find(
          f => f.usernameInputs.includes(input)
        );
        if (existing) {
          this._attachAutofillOverlay(existing);
        } else {
          const fields = {
            usernameInputs: [input],
            passwordInputs: [],
            submitButton: input.form?.querySelector('button[type="submit"], input[type="submit"]') || null,
            form: input.form || null
          };
          this.detectedForms.set(input, fields);
          this._attachAutofillOverlay(fields);
        }
      }
    });
  }

  _isUsernameCandidate(input) {
    if (!input || input.disabled || input.readOnly) return false;
    const type = (input.getAttribute('type') || 'text').toLowerCase();
    return ['text', 'email', 'tel'].includes(type);
  }

  /**
   * Analyze a form to detect username/password fields
   */
  _analyzeForm(form) {
    const fields = {
      usernameInputs: [],
      passwordInputs: [],
      submitButton: null,
      form: form
    };

    // Find password field(s)
    const passwordInputs = form.querySelectorAll('input[type="password"]');
    if (passwordInputs.length === 0) {
      return; // Not a login form
    }

    fields.passwordInputs = Array.from(passwordInputs);

    // Find username-like field(s) before the first password input
    const allInputs = Array.from(form.querySelectorAll('input'));
    const passwordIndex = allInputs.indexOf(passwordInputs[0]);
    if (passwordIndex > 0) {
      const candidates = allInputs
        .slice(0, passwordIndex)
        .filter(el => this._isUsernameCandidate(el) && this._isInputVisible(el));
      if (candidates.length > 0) {
        // Put the closest preceding username/email input first
        fields.usernameInputs = [candidates[candidates.length - 1]];
      }
    }

    // Find submit button
    const submitButton = form.querySelector('button[type="submit"], input[type="submit"]');
    if (submitButton) {
      fields.submitButton = submitButton;
    }

    if (fields.usernameInputs.length > 0 || fields.passwordInputs.length > 0) {
      this.detectedForms.set(form, fields);
      console.log('[NexxPass] Detected login form', {
        usernameFields: fields.usernameInputs.length,
        passwordFields: fields.passwordInputs.length
      });

      // Attach overlay UI to form
      this._attachAutofillOverlay(fields);
    }
  }

  /**
   * Analyze a standalone password field (for SPAs without <form>)
   */
  _analyzeStandalonePasswordField(passwordInput) {
    const fields = {
      usernameInputs: [],
      passwordInputs: [passwordInput],
      submitButton: null,
      form: null
    };

    // Find the closest visible username/email input before passwordInput in DOM order
    const allInputs = Array.from(document.querySelectorAll('input'));
    const idx = allInputs.indexOf(passwordInput);
    for (let i = idx - 1; i >= 0; i--) {
      const el = allInputs[i];
      if (this._isUsernameCandidate(el) && this._isInputVisible(el)) {
        fields.usernameInputs.push(el);
        break;
      }
    }

    this.detectedForms.set(passwordInput, fields);
    this._attachAutofillOverlay(fields);
  }

  /**
   * Attach an autofill overlay near the form's username & password input fields
   */
  _attachAutofillOverlay(fields) {
    const targets = [];
    if (fields.passwordInputs[0]) targets.push(fields.passwordInputs[0]);
    if (fields.usernameInputs[0]) targets.push(fields.usernameInputs[0]);

    for (const input of targets) {
      if (!input || input._nexxpassOverlay) continue;
      if (!this._isInputVisible(input)) continue;

      const overlay = document.createElement('div');
      overlay.className = 'nexxpass-autofill-overlay';
      overlay.style.cssText = 'all: initial; position: absolute; z-index: 2147483647; pointer-events: auto;';

      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'nexxpass-autofill-button';
      button.title = 'Autofill with NexxPass';
      button.setAttribute('aria-label', 'Autofill with NexxPass');
      button.style.cssText = [
        'all: initial',
        'display: flex',
        'align-items: center',
        'justify-content: center',
        'width: 24px',
        'height: 24px',
        'padding: 0',
        'border: 1px solid rgba(255, 255, 255, 0.2)',
        'border-radius: 50%',
        'background: #000000',
        'box-shadow: 0 1px 4px rgba(0, 0, 0, 0.3)',
        'cursor: pointer',
        'transition: transform 120ms ease, box-shadow 120ms ease'
      ].join('; ') + ';';

      const logo = document.createElement('img');
      logo.src = chrome.runtime.getURL('assets/icons/icon-48.png');
      logo.alt = 'NexxPass';
      logo.draggable = false;
      logo.style.cssText = 'all: initial; display: block; width: 22px; height: 22px; border-radius: 50%; object-fit: contain; pointer-events: none;';
      button.appendChild(logo);
      overlay.appendChild(button);

      button.addEventListener('mouseenter', () => {
        button.style.transform = 'scale(1.08)';
        button.style.boxShadow = '0 2px 8px rgba(0, 0, 0, 0.45)';
      });
      button.addEventListener('mouseleave', () => {
        button.style.transform = 'scale(1)';
        button.style.boxShadow = '0 1px 4px rgba(0, 0, 0, 0.3)';
      });

      button.addEventListener('click', (e) => {
        e.preventDefault();
        e.stopPropagation();
        this._showAutofillMenu(fields, input);
      });

      document.body.appendChild(overlay);
      input._nexxpassOverlay = overlay;
      this.overlays.set(input, overlay);
      this._positionOverlay(input, overlay);
    }
  }

  _isInputVisible(input) {
    if (!input || !input.isConnected || input.disabled || input.readOnly) return false;
    const style = window.getComputedStyle(input);
    if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) {
      return false;
    }
    const rect = input.getBoundingClientRect();
    return rect.width >= 48 && rect.height >= 16;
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
      for (const [input, overlay] of this.overlays.entries()) {
        if (!input.isConnected) {
          overlay.remove();
          this.overlays.delete(input);
          continue;
        }
        this._positionOverlay(input, overlay);
      }
    });
  }

  _closePopover() {
    if (this.activePopover) {
      this.activePopover.remove();
      this.activePopover = null;
    this._lastFilled = null;
    }
  }

  /**
   * Show autofill menu (in-page popover list of matching credentials)
   */
  async _showAutofillMenu(fields, anchorInput) {
    console.log('[NexxPass] Opening autofill menu');
    this._closePopover();

    const anchor = anchorInput || fields.passwordInputs[0] || fields.usernameInputs[0];
    if (!anchor) return;

    const response = await this._safeSendMessage({
      type: 'showAutofillMenu',
      domain: window.location.hostname,
      targetForm: {
        usernameInputId: fields.usernameInputs[0]?.id,
        passwordInputId: fields.passwordInputs[0]?.id
      }
    });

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
        surface: '#1F2026',
        header: '#272830',
        text: '#FFFFFF',
        muted: 'rgba(255, 255, 255, 0.7)',
        border: 'rgba(255, 255, 255, 0.14)',
        hover: 'rgba(255, 255, 255, 0.08)',
        primaryBg: '#FFFFFF',
        primaryText: '#111114',
        secondaryBg: 'rgba(255, 255, 255, 0.08)',
        secondaryText: '#FFFFFF',
        shadow: '0 12px 32px rgba(0, 0, 0, 0.45)'
      };
    }
    return {
      surface: '#FFFFFF',
      header: '#F4F4F6',
      text: '#111114',
      muted: 'rgba(17, 17, 20, 0.65)',
      border: 'rgba(0, 0, 0, 0.12)',
      hover: 'rgba(0, 0, 0, 0.05)',
      primaryBg: '#111114',
      primaryText: '#FFFFFF',
      secondaryBg: 'rgba(0, 0, 0, 0.06)',
      secondaryText: '#111114',
      shadow: '0 12px 32px rgba(0, 0, 0, 0.16)'
    };
  }

  _renderAutofillPopover(anchor, fields, response) {
    this._closePopover();
    const rect = anchor.getBoundingClientRect();
    const theme = this._getThemeTokens();

    const popover = document.createElement('div');
    popover.className = 'nexxpass-autofill-popover';
    popover.style.cssText = [
      'all: initial',
      'position: absolute',
      `left: ${Math.max(8, Math.round(rect.left + window.scrollX))}px`,
      `top: ${Math.round(rect.bottom + window.scrollY + 6)}px`,
      'min-width: 240px',
      'max-width: 320px',
      `background: ${theme.surface}`,
      `color: ${theme.text}`,
      `border: 1px solid ${theme.border}`,
      'border-radius: 12px',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'overflow: hidden',
      'z-index: 2147483647'
    ].join('; ') + ';';

    const header = document.createElement('div');
    header.style.cssText = `display: flex; align-items: center; gap: 8px; padding: 10px 12px; background: ${theme.header}; border-bottom: 1px solid ${theme.border}; font-weight: 600; color: ${theme.text};`;
    const icon = document.createElement('img');
    icon.src = chrome.runtime.getURL('assets/icons/icon-48.png');
    icon.alt = '';
    icon.style.cssText = `width: 20px; height: 20px; border-radius: 50%; border: 1px solid ${theme.border};`;
    const title = document.createElement('span');
    title.textContent = 'NexxPass';
    header.appendChild(icon);
    header.appendChild(title);
    popover.appendChild(header);

    const body = document.createElement('div');
    body.style.cssText = 'padding: 6px; max-height: 220px; overflow-y: auto;';

    const credentials = response?.credentials || [];
    if (response?.success && credentials.length > 0) {
      for (const cred of credentials) {
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; flex-direction: column; width: 100%; box-sizing: border-box; padding: 8px 10px; border-radius: 8px; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
        item.addEventListener('mouseenter', () => { item.style.background = theme.hover; });
        item.addEventListener('mouseleave', () => { item.style.background = 'transparent'; });

        const primary = document.createElement('span');
        primary.textContent = cred.title || cred.domain || window.location.hostname;
        primary.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text};`;
        const secondary = document.createElement('span');
        secondary.textContent = cred.username || '';
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 2px;`;

        item.appendChild(primary);
        if (cred.username) item.appendChild(secondary);
        item.addEventListener('click', () => {
          this._closePopover();
          this._fillFormWithCredential(fields, cred.id);
        });
        body.appendChild(item);
      }
    } else {
      const msg = document.createElement('div');
      msg.style.cssText = `padding: 10px; font-size: 12px; color: ${theme.muted}; line-height: 1.4;`;
      msg.textContent = response?.success
        ? `No saved credentials found for ${window.location.hostname}.`
        : (response?.error?.message || 'Unlock NexxPass desktop app to autofill.');
      body.appendChild(msg);
    }

    popover.appendChild(body);
    document.body.appendChild(popover);
    this.activePopover = popover;
  }

  /**
   * Fill form fields with credential data
   */
  async _fillFormWithCredential(fields, credentialId) {
    console.log('[NexxPass] Filling form with credential:', credentialId);

    try {
      // Request credential from background script
      const response = await this._safeSendMessage({
        type: 'getCredentialForFill',
        credentialId: credentialId,
        domain: window.location.hostname
      });

      if (!response.success) {
        console.error('[NexxPass] Failed to get credential:', response.error);
        alert(`NexxPass: ${response.error.message}`);
        return;
      }

      const { username, password, totp } = response.data;

      this._lastFilled = {
        domain: window.location.hostname,
        username: (username || '').trim(),
        password: password || ''
      };

      // Fill username field(s)
      if (fields.usernameInputs.length > 0 && username) {
        this._setInputValue(fields.usernameInputs[0], username);
      }

      // Fill password field(s)
      if (fields.passwordInputs.length > 0 && password) {
        this._setInputValue(fields.passwordInputs[0], password);
      }

      // Copy TOTP to clipboard if available
      if (totp) {
        const totpCode = totp.split('?')[0]; // Extract code from otpauth URL
        navigator.clipboard.writeText(totpCode).catch(err => {
          console.warn('[NexxPass] Failed to copy TOTP to clipboard:', err);
        });
      }

      console.log('[NexxPass] Form filled successfully');
    } catch (err) {
      console.error('[NexxPass] Failed to fill form:', err);
    }
  }

  _setInputValue(input, value) {
    const descriptor = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
    if (descriptor?.set) {
      descriptor.set.call(input, value);
    } else {
      input.value = value;
    }
    input.dispatchEvent(new Event('input', { bubbles: true }));
    input.dispatchEvent(new Event('change', { bubbles: true }));
  }

  _onPotentialSubmitClick(event) {
    const btn = event.target?.closest?.('button, input[type="submit"]');
    if (!btn) return;
    if (btn.closest?.('.nexxpass-save-banner, .nexxpass-autofill-popover, .nexxpass-autofill-overlay')) {
      return;
    }
    if (btn.form) return; // Handled by submit event
    const container = btn.closest('div, section, main') || document.body;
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
    const inputs = Array.from(root.querySelectorAll('input')).filter(
      el => !el.disabled && el.type !== 'hidden'
    );
    if (inputs.length === 0) return null;

    const domain = window.location.hostname;
    const url = window.location.href;
    const title = document.title || domain;

    // 1. Login form (password present)
    const passwordInput = inputs.find(el => el.type === 'password' && el.value.trim().length > 0);
    if (passwordInput) {
      const idx = inputs.indexOf(passwordInput);
      const userCandidates = inputs.slice(0, idx).filter(
        el => this._isUsernameCandidate(el) && el.value.trim().length > 0
      );
      const username = userCandidates.length > 0
        ? userCandidates[userCandidates.length - 1].value.trim()
        : '';
      return {
        recordType: 'login',
        domain,
        url,
        title: domain,
        username,
        password: passwordInput.value
      };
    }

    // 2. Payment card form
    const findBy = (acList, regex) => inputs.find(el => {
      const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
      const hint = `${el.name || ''} ${el.id || ''} ${el.placeholder || ''}`.toLowerCase();
      return (acList.includes(ac) || regex.test(hint)) && el.value.trim().length > 0;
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
        postalCode: postalInput?.value.trim() || '',
        country: countryInput?.value.trim() || ''
      };
    }

    return null;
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
      'border-radius: 14px',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'padding: 14px',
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

    const typeLabel = capture.recordType === 'card'
      ? 'card'
      : (capture.recordType === 'identity' ? 'identity' : 'login');
    const heading = document.createElement('span');
    heading.textContent = matchedCredential
      ? `Update ${typeLabel} for ${capture.domain}?`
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
      ? `Existing match: ${matchedCredential.username || matchedCredential.title}`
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
      updateBtn.textContent = 'Update';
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
    if (!msg || msg.source !== 'nexxpass-webauthn-req') return;

    const reply = (payload) => {
      window.postMessage({
        source: 'nexxpass-webauthn-resp',
        id: msg.id,
        ...payload
      }, '*');
    };

    if (!chrome.runtime?.id) {
      reply({ fallbackToNative: true });
      return;
    }

    if (msg.kind === 'create') {
      this._renderPasskeyCreatePrompt(msg, reply);
      return;
    }

    if (msg.kind === 'get') {
      const resp = await this._safeSendMessage({
        type: 'discoverPasskeys',
        rpId: msg.rpId
      });

      if (!resp?.success) {
        if (resp?.error?.code === 'VAULT_LOCKED') {
          this._renderPasskeyGetPrompt(msg, [], true, reply);
        } else {
          reply({ fallbackToNative: true });
        }
        return;
      }

      const passkeys = resp.data?.passkeys || [];
      if (passkeys.length === 0) {
        reply({ fallbackToNative: true });
        return;
      }

      this._renderPasskeyGetPrompt(msg, passkeys, false, reply);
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
      'border-radius: 14px',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'padding: 14px',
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
      'border-radius: 14px',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'padding: 14px',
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
      unlockBtn.style.cssText = `all: initial; cursor: pointer; padding: 8px 12px; border-radius: 10px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-size: 12px; font-weight: 600; text-align: center;`;
      unlockBtn.addEventListener('click', async () => {
        const resp = await this._safeSendMessage({
          type: 'discoverPasskeys',
          rpId: msg.rpId
        });
        if (resp?.success) {
          const found = resp.data?.passkeys || [];
          if (found.length > 0) {
            this._renderPasskeyGetPrompt(msg, found, false, reply);
          } else {
            this._closeSaveBanner();
            reply({ fallbackToNative: true });
          }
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
      case 'detectForms':
        this.scanForForms();
        sendResponse({ detected: this.detectedForms.size });
        break;

      case 'fillWithCredential': {
        // Prefer the form containing activeElement, otherwise fall back to the first detected form
        const forms = Array.from(this.detectedForms.values());
        const form = forms.find(
          f => f.form && f.form.contains(document.activeElement)
        ) || forms[0];
        if (form) {
          await this._fillFormWithCredential(form, request.credentialId);
          sendResponse({ success: true });
        } else {
          sendResponse({ success: false, error: 'No form detected' });
        }
        break;
      }

      case 'insertPassword': {
        const active = document.activeElement;
        const targetInput = (active?.tagName === 'INPUT' && active.type === 'password')
          ? active
          : Array.from(this.detectedForms.values()).find(f => f.passwordInputs.length > 0)?.passwordInputs[0];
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
   * Monitor DOM for dynamically added forms (SPAs)
   */
  _setupMutationObserver() {
    this.mutationObserver = new MutationObserver((mutations) => {
      let shouldRescan = false;

      for (const mutation of mutations) {
        if (mutation.type === 'childList') {
          // Check if any added nodes contain forms or password inputs
          for (const node of mutation.addedNodes) {
            if (node.nodeType === 1) { // Element node
              if (node.matches?.('form, input[type="password"]')) {
                shouldRescan = true;
              } else if (node.querySelector?.('form, input[type="password"]')) {
                shouldRescan = true;
              }
            }
          }
        }
      }

      if (shouldRescan) {
        console.log('[NexxPass] DOM changed, rescanning for forms');
        this.scanForForms();
      }
    });

    this.mutationObserver.observe(document.documentElement, {
      childList: true,
      subtree: true,
      // Don't monitor text/attribute changes to reduce overhead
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
    window.removeEventListener('scroll', this._boundReposition, { capture: true });
    window.removeEventListener('resize', this._boundReposition);
    document.removeEventListener('click', this._boundOutsideClick, true);
    this._closePopover();
    // Remove overlay elements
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
