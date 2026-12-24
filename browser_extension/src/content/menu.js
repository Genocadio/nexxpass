/**
 * NexxPass content script: The autofill menu opened from a field's icon: saved logins, passkeys, 2FA
 * codes, cards, identities, the generated-password suggestion and keyboard
 * navigation.
 */

nexxpassMixin(class FormDetectorMenu {
  /**
   * Keyboard use of the open menu. Arrow keys move focus into the menu and
   * between its entries (so a screen reader reads each one); Enter on a
   * focused entry is the button's own click. Escape closes it and returns to
   * the page field.
   */
  _onMenuKey(e) {
    if (!e.isTrusted || !this.activePopover) return false;
    if (!['ArrowDown', 'ArrowUp', 'Enter', 'Home', 'End'].includes(e.key)) return false;
    const items = [...this.activePopover.querySelectorAll('button')]
      .filter(b => b._nexxpassActivate && b.style.display !== 'none');
    if (!items.length) return false;
    const focused = this._uiShadow?.activeElement;
    const current = items.indexOf(focused);
    if (e.key === 'Enter') return false; // a focused entry clicks itself; otherwise the form submits
    if ((e.key === 'Home' || e.key === 'End') && current < 0) return false; // the page field's own keys
    e.preventDefault();
    e.stopPropagation();
    let next;
    if (e.key === 'Home') next = 0;
    else if (e.key === 'End') next = items.length - 1;
    else if (e.key === 'ArrowDown') next = (current + 1) % items.length;
    else next = current <= 0 ? items.length - 1 : current - 1;
    this._highlightMenuItem(items, next);
    return true;
  }

  _highlightMenuItem(items, index) {
    items.forEach((item, i) => {
      const on = i === index;
      item.setAttribute('aria-selected', on ? 'true' : 'false');
      item.style.outline = on ? `2px solid ${this._getThemeTokens().accent}` : '';
      item.style.outlineOffset = on ? '-2px' : '';
    });
    this._menuHighlight = items[index];
    this._menuHighlight.focus({ preventScroll: true });
    this._menuHighlight.scrollIntoView?.({ block: 'nearest' });
  }

  _closePopover() {
    this._menuHighlight = null;
    if (this.activePopover) {
      this.activePopover._nexxpassObserver?.disconnect();
      this.activePopover.remove();
      this.activePopover = null;
      this.activePopoverContext = null;
    }
  }

  /**
   * Show autofill menu (in-page popover list of matching credentials, passkeys, OTPs, cards, or identities)
   */
  /**
   * options.auto: opened by a click in the field itself (inline-menu.js).
   * Then it stays quiet: no menu when the vault is locked, access is
   * blocked, or there is nothing to suggest, and none if the person has
   * moved on by the time the answer comes back.
   */
  async _showAutofillMenu(fields, anchorInput, options = {}) {
    if (!options.auto) this._closePopover();

    const anchor =
      anchorInput ||
      fields.passwordInputs?.[0] ||
      fields.usernameInputs?.[0] ||
      fields.otpInputs?.[0];
    if (!anchor) return;

    // A sign-up field still lists the site's logins (a change form's current
    // password); the background only knows login/card/identity/totp kinds.
    const formKind = fields.formKind === 'signup' ? 'login' : (fields.formKind || 'login');
    const response = await this._safeSendMessage({
      type: 'showAutofillMenu',
      domain: window.location.hostname,
      rpId: this.conditionalWebAuthn?.rpId || window.location.hostname,
      formKind,
      includePasskeys: fields.formKind === 'login' || !fields.formKind
    });

    if (response?.success && this._wantsEmailSuggestions(anchor, fields)) {
      response.emailSuggestions = await this._savedEmailSuggestions();
    }
    if (response) this._lastMenuAnswer = { anchor, response, at: Date.now() };

    if (response?.vaultStatus) {
      this._setVaultStatus(response.vaultStatus);
    } else if (response?.locked || response?.error?.code === 'VAULT_LOCKED') {
      this._setVaultStatus('locked');
    } else if (response?.success) {
      this._setVaultStatus('unlocked');
    }

    if (options.auto) {
      if (!this._autoMenuStillWanted(anchor)) return;
      if (!response?.success || !this._menuHasSuggestions(anchor, fields, response)) return;
    } else if (response?.success && response.credentialId) {
      await this._fillFormWithCredential(fields, response.credentialId);
      return;
    }

    this._renderAutofillPopover(anchor, fields, response);
    if (this.activePopoverContext) this.activePopoverContext.auto = Boolean(options.auto);
    // Opened by typing or a click in a field with text: only what matches it.
    if (options.auto && this.activePopover && this._isTypeaheadField(anchor, fields) && (anchor.value || '').trim()) {
      this._applyMenuFilter(anchor.value);
    }
  }

  /**
   * The email field of a sign-up form: offer the email saved in the
   * person's identities (1Password does this), next to the generated
   * password on the password field.
   */
  _wantsEmailSuggestions(anchor, fields) {
    if (!this._suggestionsOnFor('identity') || anchor?.tagName !== 'INPUT') return false;
    if (!fields.usernameInputs?.includes(anchor)) return false;
    const type = (anchor.getAttribute('type') || 'text').toLowerCase();
    if (type === 'password') return false;
    return this._isAccountCreationForm(fields.form || anchor.form || this._closestDeep(anchor, 'form'));
  }

  /**
   * An identity's name and email from a search result. Newer apps send both;
   * older ones only `username` (the email, or the name when there is none).
   */
  _identityLabels(cred) {
    const looksLikeEmail = (v) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(String(v || '').trim());
    const username = String(cred?.username || '').trim();
    const email = String(cred?.email || '').trim() || (looksLikeEmail(username) ? username : '');
    let name = String(cred?.fullName || '').trim() || (!looksLikeEmail(username) ? username : '');
    // A title is a label the person typed ("Personal", "Work"): a fallback
    // for the name, unless it is itself an email (it would read as a second
    // address next to the one suggested).
    const title = String(cred?.title || '').trim();
    const titleLabel = title && !looksLikeEmail(title) ? title : '';
    if (!name) name = titleLabel;
    return { email, name, title: titleLabel };
  }

  /** Distinct emails from saved identities (shown in the menu, nothing else is read). */
  async _savedEmailSuggestions() {
    const res = await this._safeSendMessage({
      type: 'showAutofillMenu',
      domain: window.location.hostname,
      rpId: window.location.hostname,
      formKind: 'identity',
      includePasskeys: false
    });
    const seen = new Set();
    const out = [];
    for (const cred of Array.isArray(res?.credentials) ? res.credentials : []) {
      const { email, name } = this._identityLabels(cred);
      if (!email || seen.has(email.toLowerCase())) continue;
      seen.add(email.toLowerCase());
      out.push({ email, name });
    }
    return out;
  }

  /** "Fills name, email and address": the fields of this form a pick fills. */
  _fillsSummary(fields) {
    const visible = (el) => el && this._isInputVisible(el);
    const groups = [];
    const ii = fields.identityInputs;
    const ci = fields.cardInputs;
    if (ii) {
      if ([ii.fullName, ii.givenName, ii.familyName].some(visible)) groups.push('fillName');
      if (visible(ii.email)) groups.push('fillEmail');
      if (visible(ii.phone)) groups.push('fillPhone');
      if ([ii.streetAddress, ii.extendedAddress, ii.locality, ii.region, ii.postalCode, ii.country].some(visible)) {
        groups.push('fillAddress');
      }
      if (visible(ii.company)) groups.push('fillCompany');
    } else if (ci) {
      if (visible(ci.cardNumber)) groups.push('fillCardNumber');
      if ([ci.exp, ci.expMonth, ci.expYear].some(visible)) groups.push('fillExpiry');
      if (visible(ci.cardholderName)) groups.push('fillCardName');
      if (visible(ci.cardCode)) groups.push('fillSecurityCode');
    }
    if (!groups.length) return '';
    const labels = groups.map(k => nexxpassT(k));
    let list;
    try {
      list = new Intl.ListFormat(chrome.i18n?.getUILanguage?.() || undefined, { type: 'conjunction' }).format(labels);
    } catch (_) {
      list = labels.join(', ');
    }
    return nexxpassT('fillsFields', list);
  }

  /** Whether the menu on `anchor` would offer a generated password. */
  _offersGeneratedPassword(anchor, fields) {
    if (typeof NexxPassSignupDetect === 'undefined' || anchor?.tagName !== 'INPUT') return false;
    const isPasswordAnchor = (anchor.getAttribute('type') || '').toLowerCase() === 'password';
    if (!isPasswordAnchor) return false; // the email field of a sign-up form gets saved emails instead
    const isNewPasswordField = isPasswordAnchor && (
      (anchor.getAttribute('autocomplete') || '').toLowerCase().includes('new-password') ||
      this._isAccountCreationForm(fields.form || anchor.form || this._closestDeep(anchor, 'form'))
    );
    return fields.formKind === 'signup' || (isNewPasswordField && fields.formKind === 'login');
  }

  _generateSuggestion(anchor) {
    return NexxPassSignupDetect.generatePassword(
      NexxPassSignupDetect.constraintsOf(anchor), undefined, this._generatorPrefs || {}
    );
  }

  _saveGeneratorPrefs(patch) {
    this._generatorPrefs = { ...(this._generatorPrefs || {}), ...patch };
    try {
      chrome.storage.local.set({ nexxpassGeneratorPrefs: this._generatorPrefs }).catch(() => {});
    } catch (_) {
      // kept for this page
    }
  }

  /** A small stroked icon (24×24 grid), built without innerHTML. */
  _svgIcon(paths) {
    const NS = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(NS, 'svg');
    const attrs = {
      width: '15', height: '15', viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor',
      'stroke-width': '2', 'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': 'true'
    };
    for (const [k, v] of Object.entries(attrs)) svg.setAttribute(k, v);
    for (const d of paths) {
      const path = document.createElementNS(NS, 'path');
      path.setAttribute('d', d);
      svg.appendChild(path);
    }
    svg.style.cssText = 'display: block; pointer-events: none;';
    return svg;
  }

  /**
   * One compact row: NexxPass logo + the generated password (click to use
   * it), then icon buttons for a new suggestion and the password options,
   * which open in a single line underneath (length, A–Z, 0–9, symbols).
   */
  _buildGeneratorRow(theme, anchor, fields, initial) {
    const S = NexxPassSignupDetect;
    const prefs = () => this._generatorPrefs || {};
    let current = initial;
    const font = '-apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif';

    const wrap = document.createElement('div');
    wrap.style.cssText = 'all: initial; display: flex; flex-direction: column; gap: 6px;';

    const row = document.createElement('div');
    row.style.cssText = `all: initial; display: flex; align-items: center; gap: 2px; width: 100%; box-sizing: border-box; padding: 3px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border};`;

    // Use it: logo + password
    const use = document.createElement('button');
    use.type = 'button';
    use.setAttribute('aria-label', nexxpassT('useStrongPassword'));
    use.title = nexxpassT('useStrongPassword');
    use.style.cssText = `all: initial; flex: 1; min-width: 0; display: flex; align-items: center; gap: 9px; padding: 5px 6px; border-radius: 8px; cursor: pointer; color: ${theme.text};`;
    use.addEventListener('mouseenter', () => { use.style.background = theme.cardHover; });
    use.addEventListener('mouseleave', () => { use.style.background = 'transparent'; });
    const logo = document.createElement('img');
    logo.src = chrome.runtime.getURL('assets/icons/suggestion-icon.png');
    logo.alt = '';
    logo.draggable = false;
    logo.style.cssText = 'all: initial; display: block; width: 26px; height: 26px; border-radius: 6px; flex: none; pointer-events: none;';
    const text = document.createElement('span');
    text.dataset.nexxpassSuggestion = '1';
    text.textContent = current;
    text.style.cssText = `all: initial; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-family: ui-monospace, "SF Mono", Menlo, monospace; font-size: 12.5px; font-weight: 600; color: ${theme.text};`;
    use.appendChild(logo);
    use.appendChild(text);
    this._onTrustedClick(use, () => {
      this._closePopover();
      const pwInputs = fields.newPasswordInputs?.length
        ? fields.newPasswordInputs
        : S.newPasswordTargets(this._newPasswordContext(anchor).passwordFields);
      (pwInputs.length ? pwInputs : [anchor]).forEach((el) => this._setInputValue(el, current));
      this._rememberGeneratedPassword(anchor, current);
    });

    const iconButton = (label, paths) => {
      const b = document.createElement('button');
      b.type = 'button';
      b.setAttribute('aria-label', label);
      b.title = label;
      b.style.cssText = `all: initial; flex: none; display: flex; align-items: center; justify-content: center; width: 30px; height: 30px; border-radius: 8px; color: ${theme.muted}; cursor: pointer;`;
      b.addEventListener('mouseenter', () => { b.style.background = theme.cardHover; b.style.color = theme.text; });
      b.addEventListener('mouseleave', () => { b.style.background = 'transparent'; b.style.color = theme.muted; });
      b.appendChild(this._svgIcon(paths));
      return b;
    };
    const refresh = iconButton(nexxpassT('genNewSuggestion'), ['M21 12a9 9 0 1 1-2.64-6.36', 'M21 3v6h-6']);
    const tune = iconButton(nexxpassT('genOptions'), [
      'M21 4h-7', 'M10 4H3', 'M21 12h-9', 'M8 12H3', 'M21 20h-5', 'M12 20H3', 'M14 2v4', 'M8 10v4', 'M16 18v4'
    ]);
    tune.setAttribute('aria-expanded', 'false');
    row.appendChild(use);
    row.appendChild(refresh);
    row.appendChild(tune);

    // Options: one line under the row
    const panel = document.createElement('div');
    panel.style.cssText = `all: initial; display: none; align-items: center; gap: 6px; padding: 6px 8px; border: 1px solid ${theme.border}; border-radius: 10px; font-family: ${font}; font-size: 12px; color: ${theme.text};`;
    const regenerate = () => {
      const next = this._generateSuggestion(anchor);
      if (next) {
        current = next;
        text.textContent = next;
      }
    };

    const range = document.createElement('input');
    range.type = 'range';
    range.min = String(S.MIN_LENGTH);
    range.max = String(S.MAX_LENGTH);
    range.value = String(prefs().length || S.DEFAULT_LENGTH);
    range.setAttribute('aria-label', nexxpassT('genLength'));
    range.title = nexxpassT('genLength');
    range.style.cssText = `flex: 1; min-width: 60px; margin: 0; accent-color: ${theme.accent}; cursor: pointer;`;
    const lengthValue = document.createElement('span');
    lengthValue.textContent = range.value;
    lengthValue.setAttribute('aria-hidden', 'true');
    lengthValue.style.cssText = `all: initial; flex: none; width: 2ch; text-align: right; font-family: ${font}; font-size: 12px; font-variant-numeric: tabular-nums; color: ${theme.text};`;
    range.addEventListener('input', (e) => {
      if (!e.isTrusted) return;
      lengthValue.textContent = range.value;
      this._saveGeneratorPrefs({ length: Number(range.value) });
      regenerate();
    });
    panel.appendChild(range);
    panel.appendChild(lengthValue);

    for (const [key, label, name] of [
      ['upper', 'A–Z', 'genUppercase'],
      ['digits', '0–9', 'genDigits'],
      ['symbols', '!@#', 'genSymbols']
    ]) {
      const chip = document.createElement('button');
      chip.type = 'button';
      chip.textContent = label;
      chip.setAttribute('aria-label', nexxpassT(name));
      chip.title = nexxpassT(name);
      const paint = () => {
        const on = prefs()[key] !== false;
        chip.setAttribute('aria-pressed', on ? 'true' : 'false');
        chip.style.cssText = `all: initial; flex: none; padding: 4px 6px; border-radius: 8px; cursor: pointer; font-family: ui-monospace, "SF Mono", Menlo, monospace; font-size: 11px; font-weight: 650; border: 1px solid ${on ? theme.accent : theme.border}; color: ${on ? theme.accent : theme.muted};`;
      };
      paint();
      this._onTrustedClick(chip, () => {
        this._saveGeneratorPrefs({ [key]: prefs()[key] === false });
        paint();
        regenerate();
      });
      panel.appendChild(chip);
    }

    this._onTrustedClick(refresh, regenerate);
    this._onTrustedClick(tune, () => {
      const open = panel.style.display === 'none';
      panel.style.display = open ? 'flex' : 'none';
      tune.setAttribute('aria-expanded', open ? 'true' : 'false');
      tune.style.color = open ? theme.accent : theme.muted;
    });

    wrap.appendChild(row);
    wrap.appendChild(panel);
    return wrap;
  }

  /**
   * The one NexxPass palette (popup.css and options.css use the same values;
   * test/theme.test.js keeps them in step). 60-30-10:
   *  - 60% neutral surface,
   *  - 30% ink, cards and borders,
   *  - 10% the brand: black in light mode, white in dark (like the icon),
   *    for primary buttons, selection and focus.
   * Red, green and amber only mark state (locked, error, strength, warning).
   */
  _getThemeTokens() {
    const isDark = window.matchMedia?.('(prefers-color-scheme: dark)').matches;
    if (isDark) {
      return {
        isDark: true,
        surface: '#1C1C1F',
        card: 'rgba(255, 255, 255, 0.06)',
        cardHover: 'rgba(255, 255, 255, 0.1)',
        header: 'rgba(255, 255, 255, 0.04)',
        text: '#F5F5F7',
        muted: 'rgba(245, 245, 247, 0.6)',
        border: 'rgba(255, 255, 255, 0.1)',
        hover: 'rgba(255, 255, 255, 0.08)',
        accent: '#F5F5F7',
        accentSoft: 'rgba(255, 255, 255, 0.1)',
        accentText: '#F5F5F7',
        primaryBg: '#F5F5F7',
        primaryText: '#111114',
        secondaryBg: 'rgba(255, 255, 255, 0.08)',
        secondaryText: '#F5F5F7',
        green: '#22C55E',
        amber: '#F59E0B',
        red: '#F87171',
        shadow: '0 18px 44px rgba(0, 0, 0, 0.5)'
      };
    }
    return {
      isDark: false,
      surface: '#FFFFFF',
      card: 'rgba(17, 17, 20, 0.035)',
      cardHover: 'rgba(17, 17, 20, 0.07)',
      header: 'rgba(17, 17, 20, 0.03)',
      text: '#111114',
      muted: 'rgba(17, 17, 20, 0.58)',
      border: 'rgba(17, 17, 20, 0.1)',
      hover: 'rgba(17, 17, 20, 0.05)',
      accent: '#111114',
      accentSoft: 'rgba(17, 17, 20, 0.08)',
      accentText: '#111114',
      primaryBg: '#111114',
      primaryText: '#FFFFFF',
      secondaryBg: 'rgba(17, 17, 20, 0.05)',
      secondaryText: '#111114',
      green: '#16A34A',
      amber: '#D97706',
      red: '#DC2626',
      shadow: '0 16px 40px rgba(17, 17, 20, 0.14)'
    };
  }

  // Avatars are neutral (the 30%): the brand colour stays for what you act on.
  _pickAvatarColor() {
    return null;
  }

  _buildCircleAvatar(color, kind = 'login') {
    const badge = document.createElement('span');
    const theme = this._getThemeTokens();
    badge.style.cssText = `display: inline-flex; align-items: center; justify-content: center; width: 32px; height: 32px; border-radius: 8px; background: ${color || theme.secondaryBg}; color: ${color ? theme.primaryText : theme.text}; border: 1px solid ${theme.border}; box-sizing: border-box; flex: none;`;
    if (kind === 'sparkle') {
      badge.innerHTML = '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9L12 3z"/></svg>';
    } else if (kind === 'card') {
      badge.innerHTML = '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="5" width="20" height="14" rx="2.5"/><line x1="2" y1="10" x2="22" y2="10"/></svg>';
    } else if (kind === 'identity') {
      badge.innerHTML = '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="8" r="4"/><path d="M5 20a7 7 0 0 1 14 0"/></svg>';
    } else {
      badge.innerHTML = '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><circle cx="8.5" cy="12" r="3.5"/><path d="M12 12h9M18 12v3M21 12v2"/></svg>';
    }
    return badge;
  }

  _buildTotpRingChip(code, remaining, theme, interactive, onCopy) {
    const formatted = String(code || '').length === 6
      ? `${code.slice(0, 3)} ${code.slice(3)}`
      : String(code || '');
    const secs = Number.isFinite(remaining) ? remaining : (30 - (Math.floor(Date.now() / 1000) % 30));
    const r = 7;
    const circ = 2 * Math.PI * r;
    const offset = circ * (1 - Math.max(0, Math.min(30, secs)) / 30);

    const wrap = document.createElement('span');
    wrap.style.cssText = `display: inline-flex; align-items: center; gap: 6px; padding: 3px 6px; border-radius: 8px; font-family: ui-monospace, "SF Mono", Menlo, monospace; font-size: 12px; font-weight: 650; font-variant-numeric: tabular-nums; color: ${theme.text}; flex: none;`;
    wrap.innerHTML = `
      <svg width="17" height="17" viewBox="0 0 18 18" style="transform: rotate(-90deg); flex: none;">
        <circle cx="9" cy="9" r="${r}" fill="none" stroke="${theme.border}" stroke-width="2.2"/>
        <circle cx="9" cy="9" r="${r}" fill="none" stroke="${theme.accent}" stroke-width="2.2" stroke-linecap="round"
          stroke-dasharray="${circ.toFixed(2)}" stroke-dashoffset="${offset.toFixed(2)}"/>
      </svg>
    `;
    // The code goes in as text: nothing from the vault is parsed as HTML.
    const codeText = document.createElement('span');
    codeText.textContent = formatted;
    wrap.appendChild(codeText);

    if (interactive && onCopy) {
      wrap.title = nexxpassT('copy2faTitle');
      this._onTrustedClick(wrap, (e) => {
        e.stopPropagation();
        onCopy();
        const textNode = wrap.querySelector('span');
        if (textNode) {
          textNode.textContent = nexxpassT('copied');
          textNode.style.color = theme.green;
          setTimeout(() => {
            textNode.textContent = formatted;
            textNode.style.color = theme.text;
          }, 1300);
        }
      });
    }
    return wrap;
  }

  /**
   * Keeps a generated password as a pending save in the background right
   * away, so it survives a redirect or a dismissed form: the save prompt can
   * come back on the next page. Submitting the form replaces it with the full
   * capture (username included).
   */
  _rememberGeneratedPassword(anchor, password) {
    const form = anchor.form || this._closestDeep(anchor, 'form') || this._closestDeep(anchor, 'fieldset, [role="form"], section, main');
    const inputs = form ? this._querySelectorAllDeep('input', form) : [];
    const userEl = inputs.length ? this._captureUsername(inputs, anchor) : null;
    const domain = window.location.hostname;
    this._safeSendMessage({
      type: 'capturePendingSave',
      capture: {
        recordType: 'login',
        domain,
        url: window.location.href,
        title: domain,
        username: (userEl?.value || '').trim(),
        password,
        generated: true,
        customFields: []
      }
    });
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

    const popoverWidth = Math.max(280, Math.min(340, Math.round(rect.width)));
    const rawLeft = Math.round(rect.left + window.scrollX);
    const maxLeft = Math.max(8, Math.round(window.scrollX + window.innerWidth - popoverWidth - 12));
    const clampedLeft = Math.max(8, Math.min(rawLeft, maxLeft));

    const popover = document.createElement('div');
    popover.className = 'nexxpass-autofill-popover';
    popover.style.cssText = [
      'all: initial',
      'position: absolute',
      `left: ${clampedLeft}px`,
      `top: ${Math.round(rect.bottom + window.scrollY + 6)}px`,
      `width: ${popoverWidth}px`,
      `background: ${theme.surface}`,
      `color: ${theme.text}`,
      `border: 1px solid ${theme.border}`,
      'border-radius: 12px',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", sans-serif',
      'font-size: 13px',
      'overflow: hidden',
      'z-index: 2147483647'
    ].join('; ') + ';';

    const body = document.createElement('div');
    body.style.cssText = 'padding: 8px; max-height: 280px; overflow-y: auto; scrollbar-width: none; display: flex; flex-direction: column; gap: 6px;';

    // 0. Access Blocked State (Revoked / Approval Required / Disabled)
    const accessCode = response?.error?.code || '';
    if (
      response?.accessBlocked ||
      accessCode === 'EXTENSION_REVOKED' ||
      accessCode === 'BROWSER_NOT_ALLOWED' ||
      accessCode === 'APPROVAL_REQUIRED' ||
      accessCode === 'EXTENSION_DISABLED'
    ) {
      const wrap = document.createElement('div');
      wrap.style.cssText = 'display: flex; flex-direction: column; align-items: center; text-align: center; padding: 10px 8px 8px; gap: 8px;';

      const isDisabled = accessCode === 'EXTENSION_DISABLED';
      const isApproval = accessCode === 'APPROVAL_REQUIRED';
      const sealColor = isDisabled ? theme.amber : isApproval ? theme.accent : theme.red;

      const seal = document.createElement('span');
      seal.style.cssText = `display: inline-flex; align-items: center; justify-content: center; width: 38px; height: 38px; border-radius: 8px; background: ${sealColor}; color: ${isApproval ? theme.primaryText : '#FFFFFF'};`;
      seal.innerHTML = '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"><path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/><line x1="9" y1="9" x2="15" y2="15"/><line x1="15" y1="9" x2="9" y2="15"/></svg>';
      wrap.appendChild(seal);

      const heading = document.createElement('div');
      heading.style.cssText = `font-size: 13.5px; font-weight: 650; color: ${theme.text};`;
      heading.dataset.nexxpassHeading = '1';
      heading.textContent = isDisabled
        ? nexxpassT('accessOffTitle')
        : isApproval
          ? nexxpassT('accessApprovalTitle')
          : nexxpassT('accessRevokedTitle');
      wrap.appendChild(heading);

      const desc = document.createElement('div');
      desc.style.cssText = `font-size: 11.5px; color: ${theme.muted}; line-height: 1.4;`;
      desc.textContent = isDisabled
        ? nexxpassT('accessOffBody')
        : isApproval
          ? nexxpassT('accessApprovalBody')
          : nexxpassT('accessRevokedBody');
      wrap.appendChild(desc);

      if (!isDisabled) {
        const reqBtn = document.createElement('button');
        reqBtn.type = 'button';
        reqBtn.textContent = nexxpassT('requestAccess');
        reqBtn.style.cssText = `all: initial; cursor: pointer; width: 100%; box-sizing: border-box; padding: 8px 14px; border-radius: 8px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-family: inherit; font-size: 12.5px; font-weight: 600; text-align: center;`;
        this._onTrustedClick(reqBtn, async () => {
          reqBtn.textContent = nexxpassT('waitingApproval');
          reqBtn.style.opacity = '0.72';
          const reqResp = await this._safeSendMessage({ type: 'requestAccess' });
          if (reqResp?.success) {
            await this._showAutofillMenu(fields, anchor);
            return;
          }
          reqBtn.textContent = nexxpassT('requestAccess');
          reqBtn.style.opacity = '1';
          desc.textContent = reqResp?.error?.message || nexxpassT('accessNotApproved');
        });
        wrap.appendChild(reqBtn);
      }

      body.appendChild(wrap);
      popover.appendChild(body);
      this._mountGuarded(popover);
      this.activePopover = popover;
      return;
    }

    // 1. Locked State UI (compact Liquid Glass lock card)
    if (isLocked) {
      const lockWrap = document.createElement('div');
      lockWrap.style.cssText = 'display: flex; flex-direction: column; align-items: center; text-align: center; padding: 10px 8px 8px; gap: 8px;';

      const seal = document.createElement('span');
      seal.style.cssText = `display: inline-flex; align-items: center; justify-content: center; width: 38px; height: 38px; border-radius: 8px; background: ${theme.accent}; color: ${theme.primaryText};`;
      seal.innerHTML = '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><rect x="5" y="11" width="14" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/></svg>';
      lockWrap.appendChild(seal);

      const lockTitle = document.createElement('div');
      lockTitle.style.cssText = `font-size: 13.5px; font-weight: 650; color: ${theme.text};`;
      lockTitle.dataset.nexxpassHeading = '1';
      lockTitle.textContent = nexxpassT('lockedTitle');
      lockWrap.appendChild(lockTitle);

      const lockInfo = document.createElement('div');
      lockInfo.style.cssText = `font-size: 11.5px; color: ${theme.muted}; line-height: 1.4;`;
      lockInfo.textContent = nexxpassT('lockedBody');
      lockWrap.appendChild(lockInfo);

      const unlockBtn = document.createElement('button');
      unlockBtn.type = 'button';
      unlockBtn.textContent = nexxpassT('unlockNexxPass');
      unlockBtn.style.cssText = `all: initial; cursor: pointer; width: 100%; box-sizing: border-box; padding: 8px 14px; border-radius: 8px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-family: inherit; font-size: 12.5px; font-weight: 600; text-align: center;`;
      this._onTrustedClick(unlockBtn, async () => {
        unlockBtn.textContent = nexxpassT('unlocking');
        unlockBtn.style.opacity = '0.72';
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
          lockInfo.textContent = nexxpassT('finishUnlocking');
          const unlocked = await this._waitForVaultUnlock(25000);
          if (unlocked) {
            await this._safeSendMessage({ type: 'unlockVault', reason: 'inline_autofill_popover' });
            this._setVaultStatus('unlocked');
            await this._showAutofillMenu(fields, anchor);
            return;
          }
        }

        unlockBtn.textContent = nexxpassT('unlockNexxPass');
        unlockBtn.style.opacity = '1';
        lockInfo.textContent = unlockResp?.error?.message || nexxpassT('stillLocked');
      });
      lockWrap.appendChild(unlockBtn);
      body.appendChild(lockWrap);

      popover.appendChild(body);
      this._mountGuarded(popover);
      this.activePopover = popover;
      return;
    }

    const passkeys = Array.isArray(response?.passkeys) ? response.passkeys : [];
    const credentials = Array.isArray(response?.credentials) ? response.credentials : [];
    let renderedCount = 0;

    // 2. View 6 · Sign-up / New Password Suggestion
    let suggestedPw = this._offersGeneratedPassword(anchor, fields) ? this._generateSuggestion(anchor) : null;
    const offersGenerated = Boolean(suggestedPw);
    if (suggestedPw) {
      renderedCount++;
      body.appendChild(this._buildGeneratorRow(theme, anchor, fields, suggestedPw));
    }

    // 3. Render Passkeys section if available on Login forms
    if (passkeys.length > 0 && (fields.formKind === 'login' || !fields.formKind)) {
      passkeys.forEach((pk, idx) => {
        renderedCount++;
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; align-items: center; gap: 10px; width: 100%; box-sizing: border-box; padding: 9px 10px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
        item.addEventListener('mouseenter', () => { item.style.background = theme.cardHover; });
        item.addEventListener('mouseleave', () => { item.style.background = theme.card; });

        item.appendChild(this._buildCircleAvatar(this._pickAvatarColor(pk.userName || pk.rpId, idx, 'login'), 'login'));

        const left = document.createElement('div');
        left.style.cssText = 'display: flex; flex-direction: column; overflow: hidden; flex: 1;';
        const primary = document.createElement('span');
        primary.textContent = pk.userDisplayName || pk.userName || pk.rpName || window.location.hostname;
        primary.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        const secondary = document.createElement('span');
        secondary.textContent = nexxpassT('passkeyFor', pk.userName || pk.rpId);
        item._nexxpassFilter = { values: [pk.userName, pk.userDisplayName, pk.rpName], primaryEl: primary, primaryText: primary.textContent };
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 2px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        left.appendChild(primary);
        left.appendChild(secondary);
        item.appendChild(left);

        const badge = document.createElement('span');
        badge.textContent = nexxpassT('passkey');
        badge.style.cssText = `font-size: 10.5px; font-weight: 600; padding: 3px 8px; border-radius: 6px; background: ${theme.accentSoft}; color: ${theme.accentText}; flex: none;`;
        item.appendChild(badge);

        this._onTrustedClick(item, () => {
          this._closePopover();
          this._signInWithPasskeyFromPopover(pk, fields);
        });
        body.appendChild(item);
      });
    }

    // 4. Render Matching Credentials (Logins, View 7 Cards, View 8 2FA, Identities)
    // A pure sign-up form has nothing a saved login could fill.
    const listCredentials = fields.formKind !== 'signup' || (fields.passwordInputs?.length || 0) > 0;
    if (response?.success && credentials.length > 0 && listCredentials) {
      credentials.forEach((cred, idx) => {
        renderedCount++;
        const kind = fields.formKind === 'totp'
          ? 'totp'
          : cred.recordType === 'card'
            ? 'card'
            : cred.recordType === 'identity'
              ? 'identity'
              : 'login';

        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; align-items: center; gap: 10px; width: 100%; box-sizing: border-box; padding: 9px 10px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
        item.addEventListener('mouseenter', () => { item.style.background = theme.cardHover; });
        item.addEventListener('mouseleave', () => { item.style.background = theme.card; });

        item.appendChild(this._buildCircleAvatar(this._pickAvatarColor(cred.title || cred.domain, idx, kind), kind));

        const left = document.createElement('div');
        left.style.cssText = 'display: flex; flex-direction: column; overflow: hidden; flex: 1;';

        const primary = document.createElement('span');
        const secondary = document.createElement('span');

        if (kind === 'totp') {
          primary.textContent = cred.title || cred.domain || window.location.hostname;
          secondary.textContent = nexxpassT('clickToFill');
        } else if (kind === 'card') {
          primary.textContent = cred.title || cred.cardBrand || nexxpassT('paymentCard');
          const fills = this._fillsSummary(fields);
          const brand = cred.cardBrand && cred.cardBrand !== primary.textContent ? cred.cardBrand : '';
          secondary.textContent = [brand, fills].filter(Boolean).join(' · ') || nexxpassT('paymentCard');
        } else if (kind === 'identity') {
          // Who it is, then their email: the name in bold, the email under it.
          const { email, name } = this._identityLabels(cred);
          primary.textContent = name || email || nexxpassT('identity');
          const fills = this._fillsSummary(fields);
          secondary.textContent = [email !== primary.textContent ? email : '', fills].filter(Boolean).join(' · ') ||
            nexxpassT('identity');
        } else {
          // Login row matches Browser extension · Chrome & Firefox.png (username bold, Site · Folder below)
          primary.textContent = cred.username || cred.title || cred.domain || window.location.hostname;
          const siteLabel = cred.title || cred.domain || window.location.hostname;
          secondary.textContent = cred.folderName ? `${siteLabel} · ${cred.folderName}` : siteLabel;
        }

        primary.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 2px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;

        left.appendChild(primary);
        if (secondary.textContent) left.appendChild(secondary);
        item.appendChild(left);
        if (kind !== 'totp') {
          item._nexxpassFilter = { values: this._filterValuesOf(cred), primaryEl: primary, primaryText: primary.textContent };
        }

        if (cred.totpCode && fields.formKind === 'totp') {
          const ringChip = this._buildTotpRingChip(
            cred.totpCode,
            cred.totpRemaining,
            theme,
            false,
            null
          );
          item.appendChild(ringChip);
        }

        // A login saved for https going into a plain-http page could be read
        // on the network: ask once, in the row itself, instead of a dialog.
        const insecurePage = window.location.protocol === 'http:' && cred.scheme === 'https' &&
          (cred.recordType || 'login') === 'login';
        let confirmedInsecure = false;
        this._onTrustedClick(item, () => {
          if (insecurePage && !confirmedInsecure && fields.formKind !== 'totp') {
            confirmedInsecure = true;
            secondary.textContent = nexxpassT('insecurePageWarning');
            secondary.style.color = theme.amber || theme.muted;
            if (!secondary.isConnected) left.appendChild(secondary);
            return;
          }
          this._closePopover();
          if (fields.formKind === 'totp' && cred.totpCode) {
            this._fillOtpInputs(fields.otpInputs, cred.totpCode);
          } else {
            this._fillFormWithCredential(fields, cred.id);
          }
        });
        body.appendChild(item);
      });
    }

    // Sign-up email field: the emails saved in the person's identities.
    const emailSuggestions = Array.isArray(response?.emailSuggestions) ? response.emailSuggestions : [];
    emailSuggestions.forEach((s) => {
      renderedCount++;
      const item = document.createElement('button');
      item.type = 'button';
      item.style.cssText = `all: initial; display: flex; align-items: center; gap: 10px; width: 100%; box-sizing: border-box; padding: 9px 10px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
      item.addEventListener('mouseenter', () => { item.style.background = theme.cardHover; });
      item.addEventListener('mouseleave', () => { item.style.background = theme.card; });
      item.appendChild(this._buildCircleAvatar(null, 'identity'));
      const left = document.createElement('div');
      left.style.cssText = 'display: flex; flex-direction: column; overflow: hidden; flex: 1;';
      const primary = document.createElement('span');
      primary.textContent = s.email;
      primary.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
      const secondary = document.createElement('span');
      // The suggested email in bold, whose it is under it.
      secondary.textContent = s.name || nexxpassT('useThisEmail');
      secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 2px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
      left.append(primary, secondary);
      item.appendChild(left);
      item._nexxpassFilter = { values: [s.email, s.name], primaryEl: primary, primaryText: s.email };
      this._onTrustedClick(item, () => {
        this._closePopover();
        this._setInputValue(anchor, s.email);
      });
      body.appendChild(item);
    });

    // Fallback recent TOTP on 2FA screens (View 8)
    if (fields.formKind === 'totp' && renderedCount === 0) {
      const recentTotp = this._getRecentTotpForDomain(window.location.hostname);
      if (recentTotp?.code) {
        renderedCount++;
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; align-items: center; gap: 10px; width: 100%; box-sizing: border-box; padding: 9px 10px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
        item.appendChild(this._buildCircleAvatar(null, 'totp'));

        const left = document.createElement('div');
        left.style.cssText = 'display: flex; flex-direction: column; overflow: hidden; flex: 1;';
        const primary = document.createElement('span');
        primary.textContent = recentTotp.username || window.location.hostname;
        primary.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text};`;
        const secondary = document.createElement('span');
        secondary.textContent = nexxpassT('clickToFill');
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 2px;`;
        left.appendChild(primary);
        left.appendChild(secondary);
        item.appendChild(left);
        item.appendChild(this._buildTotpRingChip(recentTotp.code, null, theme, false));

        this._onTrustedClick(item, () => {
          this._closePopover();
          this._fillOtpInputs(fields.otpInputs, recentTotp.code);
        });
        body.appendChild(item);
      }
    }

    if (renderedCount === 0) {
      const msg = document.createElement('div');
      msg.style.cssText = `padding: 10px; font-size: 12px; color: ${theme.muted}; line-height: 1.4; text-align: center;`;
      const emptyLabel = fields.formKind === 'totp'
        ? nexxpassT('no2faFor', window.location.hostname)
        : fields.formKind === 'card'
          ? nexxpassT('noCards')
          : fields.formKind === 'identity'
            ? nexxpassT('noIdentities')
            : nexxpassT('noLoginsFor', window.location.hostname);
      msg.textContent = response?.success
        ? emptyLabel
        : (response?.error?.message || nexxpassT('unlockDesktopToAutofill'));
      body.appendChild(msg);
    }

    // Anything else is one step away: the popup searches the whole vault.
    // Not under a password suggestion: there the controls above are what
    // the person needs, and there is nothing to look up.
    if (response?.success && !offersGenerated) {
      const search = document.createElement('button');
      search.type = 'button';
      search.textContent = nexxpassT('searchVault');
      search.style.cssText = `all: initial; display: block; width: 100%; box-sizing: border-box; padding: 8px 10px; margin-top: 2px; border-radius: 8px; font-family: inherit; font-size: 12px; font-weight: 600; color: ${theme.muted}; cursor: pointer; text-align: center;`;
      search.addEventListener('mouseenter', () => { search.style.background = theme.cardHover; });
      search.addEventListener('mouseleave', () => { search.style.background = 'transparent'; });
      this._onTrustedClick(search, async () => {
        const resp = await this._safeSendMessage({ type: 'openPopup' });
        if (resp?.success) {
          this._closePopover();
        } else {
          search.textContent = nexxpassT('searchVaultFallback');
        }
      });
      body.appendChild(search);
      popover._nexxpassAfterRows = search;
    }

    popover.appendChild(body);
    this._mountGuarded(popover);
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
});
