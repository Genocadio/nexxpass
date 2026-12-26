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
      .filter(b => b._nexxpassActivate && !b._nexxpassAccessory && b.style.display !== 'none');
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
    this._showFillPreview(this._menuHighlight._nexxpassPreviewTargets || []);
  }

  _clearPopoverTimers() {
    if (Array.isArray(this._popoverTimers)) {
      for (const id of this._popoverTimers) clearInterval(id);
    }
    this._popoverTimers = [];
  }

  /**
   * 1Password-style non-destructive field highlight preview inside the closed
   * shadow root: shows which form fields will be filled on hover/arrow-key
   * without writing any secrets into the page DOM before a trusted click.
   */
  _clearFillPreview() {
    this._uiShadow?.querySelectorAll('.nexxpass-fill-preview').forEach(el => el.remove());
  }

  _showFillPreview(targets) {
    this._clearFillPreview();
    if (!Array.isArray(targets) || !targets.length) return;
    const theme = this._getThemeTokens();
    const root = this._uiRoot();
    for (const el of targets) {
      if (!el?.isConnected || !this._isInputVisible(el)) continue;
      const rect = el.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) continue;
      const box = document.createElement('div');
      box.className = 'nexxpass-fill-preview';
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
        `border: 1.5px solid ${theme.accent}`,
        `background: ${theme.accentSoft}`,
        'pointer-events: none',
        'z-index: 2147483646'
      ].join('; ') + ';';
      root.appendChild(box);
    }
  }

  /** Resolves the visible page inputs a menu option will fill, for visual preview. */
  _previewTargetsFor(kind, fields, anchor) {
    if (kind === 'signup') {
      const pwInputs = fields.newPasswordInputs?.length
        ? fields.newPasswordInputs
        : (typeof NexxPassSignupDetect !== 'undefined'
          ? NexxPassSignupDetect.newPasswordTargets(this._newPasswordContext(anchor).passwordFields)
          : [anchor]);
      return (pwInputs.length ? pwInputs : [anchor]).filter(el => el?.isConnected && this._isInputVisible(el));
    }
    if (kind === 'totp') {
      return (fields.otpInputs || [anchor]).filter(el => el?.isConnected && this._isInputVisible(el));
    }
    if (kind === 'card') {
      return Object.values(fields.cardInputs || {}).filter(el => el?.isConnected && this._isInputVisible(el));
    }
    if (kind === 'identity') {
      return Object.values(fields.identityInputs || {}).filter(el => el?.isConnected && this._isInputVisible(el));
    }
    if (kind === 'email') {
      return anchor?.isConnected && this._isInputVisible(anchor) ? [anchor] : [];
    }
    const { usernameEl, passwordEl } = this._resolveLoginFillTargets(fields);
    return [usernameEl, passwordEl].filter(el => el?.isConnected && this._isInputVisible(el));
  }

  /**
   * Positions the autofill popover relative to its anchor field, automatically
   * flipping above the field when near the bottom of the viewport and clamping
   * horizontal position and scrollable max-height.
   */
  _positionPopover(popover, anchor) {
    if (!popover || !anchor?.isConnected) return;
    const rect = anchor.getBoundingClientRect();
    const popoverWidth = Math.max(280, Math.min(340, Math.round(rect.width)));
    const rawLeft = Math.round(rect.left + window.scrollX);
    const maxLeft = Math.max(8, Math.round(window.scrollX + window.innerWidth - popoverWidth - 12));
    const clampedLeft = Math.max(8, Math.min(rawLeft, maxLeft));

    const gap = 6;
    const margin = 12;
    const spaceBelow = Math.max(0, window.innerHeight - rect.bottom - margin);
    const spaceAbove = Math.max(0, rect.top - margin);
    const body = popover.firstElementChild;
    const bestSpace = Math.max(spaceBelow, spaceAbove);
    if (body) {
      body.style.maxHeight = `${Math.max(120, Math.min(300, Math.round(bestSpace - gap)))}px`;
    }

    popover.style.width = `${popoverWidth}px`;
    popover.style.left = `${clampedLeft}px`;
    const popHeight = popover.offsetHeight || 0;
    const flipAbove = popHeight > 0 && popHeight + gap > spaceBelow && spaceAbove > spaceBelow;
    const top = flipAbove
      ? Math.max(window.scrollY + 8, Math.round(rect.top + window.scrollY - popHeight - gap))
      : Math.round(rect.bottom + window.scrollY + gap);
    popover.style.top = `${top}px`;
    popover.dataset.nexxpassPlacement = flipAbove ? 'top' : 'bottom';
  }

  _closePopover() {
    this._menuHighlight = null;
    this._clearPopoverTimers();
    this._clearFillPreview();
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
      const [emails, aliasCfg] = await Promise.all([
        this._savedEmailSuggestions(),
        this._safeSendMessage({ type: 'getEmailAliasConfig' })
      ]);
      response.emailSuggestions = emails;
      if (aliasCfg?.enabled) {
        response.emailAlias = { enabled: true, provider: aliasCfg.provider };
      }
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

    // Unlock → Auto-Fill Resume: if the user unlocked from the locked popover
    // and there is 1 safe exact match for this form, fill immediately with zero extra click.
    if (options.autoFillSingle && response?.success) {
      const credentials = Array.isArray(response.credentials) ? response.credentials : [];
      const passkeys = Array.isArray(response.passkeys) ? response.passkeys : [];
      const kind = fields.formKind || 'login';
      if (kind !== 'signup' && credentials.length === 1 && passkeys.length === 0) {
        const only = credentials[0];
        const insecurePage = window.location.protocol === 'http:' && only.scheme === 'https' &&
          (only.recordType || 'login') === 'login';
        if (!insecurePage) {
          if (kind === 'totp' && only.totpCode) {
            const targets = fields.otpInputs?.length ? fields.otpInputs : [anchor];
            const previous = targets.map((el) => ({ el, value: el.value }));
            this._fillOtpInputs(fields.otpInputs, only.totpCode);
            this._flashFilledFields?.(targets);
            this._showFillFeedback?.({ previous, targets });
            return;
          }
          if (only.id) {
            await this._fillFormWithCredential(fields, only.id);
            return;
          }
        }
      } else if (kind === 'login' && credentials.length === 0 && passkeys.length === 1 && this.conditionalWebAuthn) {
        await this._signInWithPasskeyFromPopover(passkeys[0], fields);
        return;
      }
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
    const previewTargets = this._previewTargetsFor('signup', fields, anchor);
    use._nexxpassPreviewTargets = previewTargets;
    use.addEventListener('mouseenter', () => {
      use.style.background = theme.cardHover;
      this._showFillPreview(previewTargets);
    });
    use.addEventListener('mouseleave', () => {
      use.style.background = 'transparent';
      this._clearFillPreview();
    });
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
      const targets = pwInputs.length ? pwInputs : [anchor];
      const previous = targets.map((el) => ({ el, value: el.value }));
      targets.forEach((el) => this._setInputValue(el, current));
      this._flashFilledFields?.(targets);
      this._showFillFeedback?.({ previous, targets });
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

    // Options panel (1Password-style Random / Memorable mode + strength bar + controls)
    const panel = document.createElement('div');
    panel.style.cssText = `all: initial; display: none; flex-direction: column; gap: 7px; padding: 8px; border: 1px solid ${theme.border}; border-radius: 8px; font-family: ${font}; font-size: 12px; color: ${theme.text};`;

    const topControls = document.createElement('div');
    topControls.style.cssText = 'all: initial; display: flex; align-items: center; justify-content: space-between; gap: 6px;';
    const modeToggle = document.createElement('div');
    modeToggle.style.cssText = `all: initial; display: inline-flex; padding: 2px; border-radius: 6px; background: ${theme.card}; border: 1px solid ${theme.border}; gap: 2px;`;

    const modeButtons = {};
    const paintMode = () => {
      const mode = prefs().mode === 'memorable' ? 'memorable' : 'random';
      for (const [m, btn] of Object.entries(modeButtons)) {
        const active = m === mode;
        btn.setAttribute('aria-pressed', active ? 'true' : 'false');
        btn.style.cssText = `all: initial; padding: 3px 8px; border-radius: 4px; cursor: pointer; font-family: ${font}; font-size: 11px; font-weight: 600; background: ${active ? theme.primaryBg : 'transparent'}; color: ${active ? theme.primaryText : theme.muted};`;
      }
    };

    const strengthWrap = document.createElement('div');
    strengthWrap.style.cssText = 'all: initial; display: flex; align-items: center; gap: 5px; flex: none;';
    const strengthBars = [];
    const barRow = document.createElement('div');
    barRow.style.cssText = 'all: initial; display: flex; gap: 2px; align-items: center;';
    for (let i = 0; i < 4; i++) {
      const seg = document.createElement('span');
      seg.style.cssText = `all: initial; display: block; width: 10px; height: 3px; border-radius: 999px; background: ${theme.border};`;
      barRow.appendChild(seg);
      strengthBars.push(seg);
    }
    const strengthLabel = document.createElement('span');
    strengthLabel.style.cssText = `all: initial; font-family: ${font}; font-size: 10.5px; font-weight: 600; color: ${theme.muted};`;
    const copyBtn = iconButton(nexxpassT('genCopy'), [
      'M8 8h10a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2V10a2 2 0 0 1 2-2z',
      'M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2'
    ]);
    copyBtn.style.width = '24px';
    copyBtn.style.height = '24px';
    this._onTrustedClick(copyBtn, () => {
      if (this._copySecretToClipboard) {
        this._copySecretToClipboard(current).catch(() => {});
      } else {
        navigator.clipboard?.writeText?.(current).catch(() => {});
      }
      const prevColor = copyBtn.style.color;
      copyBtn.style.color = theme.green;
      this._announce?.(nexxpassT('copied'));
      setTimeout(() => { copyBtn.style.color = prevColor; }, 1100);
    });
    strengthWrap.append(barRow, strengthLabel, copyBtn);

    const updateStrength = (pw) => {
      const info = typeof S.estimateStrength === 'function' ? S.estimateStrength(pw) : { score: 4 };
      const col = info.score >= 4 ? theme.green : info.score >= 3 ? theme.accent : info.score >= 2 ? theme.amber : theme.red;
      strengthBars.forEach((seg, idx) => {
        seg.style.background = idx < info.score ? col : theme.border;
      });
      strengthLabel.textContent = info.score >= 4
        ? nexxpassT('genStrengthStrong')
        : info.score >= 3
          ? nexxpassT('genStrengthGood')
          : nexxpassT('genStrengthFair');
      strengthLabel.style.color = col;
    };

    const bottomControls = document.createElement('div');
    bottomControls.style.cssText = 'all: initial; display: flex; align-items: center; gap: 6px;';

    const range = document.createElement('input');
    range.type = 'range';
    range.style.cssText = `flex: 1; min-width: 60px; margin: 0; accent-color: ${theme.accent}; cursor: pointer;`;
    const lengthValue = document.createElement('span');
    lengthValue.setAttribute('aria-hidden', 'true');
    lengthValue.style.cssText = `all: initial; flex: none; width: 2ch; text-align: right; font-family: ${font}; font-size: 12px; font-variant-numeric: tabular-nums; color: ${theme.text};`;

    const regenerate = () => {
      const next = this._generateSuggestion(anchor);
      if (next) {
        current = next;
        text.textContent = next;
        updateStrength(next);
      }
    };

    let symbolsChip = null;
    const syncSliderToMode = () => {
      const memorable = prefs().mode === 'memorable';
      if (memorable) {
        range.min = String(S.MIN_WORDS || 3);
        range.max = String(S.MAX_WORDS || 8);
        range.value = String(prefs().words || S.DEFAULT_WORDS || 4);
        range.setAttribute('aria-label', nexxpassT('genWords'));
        range.title = nexxpassT('genWords');
      } else {
        range.min = String(S.MIN_LENGTH);
        range.max = String(S.MAX_LENGTH);
        range.value = String(prefs().length || S.DEFAULT_LENGTH);
        range.setAttribute('aria-label', nexxpassT('genLength'));
        range.title = nexxpassT('genLength');
      }
      lengthValue.textContent = range.value;
      if (symbolsChip) symbolsChip.style.display = memorable ? 'none' : '';
    };

    for (const [m, key] of [['random', 'genRandom'], ['memorable', 'genMemorable']]) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.textContent = nexxpassT(key);
      btn.dataset.nexxpassGenMode = m;
      modeButtons[m] = btn;
      this._onTrustedClick(btn, () => {
        this._saveGeneratorPrefs({ mode: m });
        paintMode();
        syncSliderToMode();
        regenerate();
      });
      modeToggle.appendChild(btn);
    }
    paintMode();
    topControls.append(modeToggle, strengthWrap);

    range.addEventListener('input', (e) => {
      if (!e.isTrusted) return;
      lengthValue.textContent = range.value;
      if (prefs().mode === 'memorable') {
        this._saveGeneratorPrefs({ words: Number(range.value) });
      } else {
        this._saveGeneratorPrefs({ length: Number(range.value) });
      }
      regenerate();
    });
    bottomControls.appendChild(range);
    bottomControls.appendChild(lengthValue);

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
        chip.style.cssText = `all: initial; flex: none; padding: 4px 6px; border-radius: 6px; cursor: pointer; font-family: ui-monospace, "SF Mono", Menlo, monospace; font-size: 11px; font-weight: 650; border: 1px solid ${on ? theme.accent : theme.border}; color: ${on ? theme.accent : theme.muted};`;
      };
      paint();
      this._onTrustedClick(chip, () => {
        this._saveGeneratorPrefs({ [key]: prefs()[key] === false });
        paint();
        regenerate();
      });
      if (key === 'symbols') symbolsChip = chip;
      bottomControls.appendChild(chip);
    }

    syncSliderToMode();
    updateStrength(current);

    panel.append(topControls, bottomControls);

    this._onTrustedClick(refresh, regenerate);
    this._onTrustedClick(tune, () => {
      const open = panel.style.display === 'none';
      panel.style.display = open ? 'flex' : 'none';
      tune.setAttribute('aria-expanded', open ? 'true' : 'false');
      tune.style.color = open ? theme.accent : theme.muted;
      if (this.activePopover && this.activePopoverContext?.anchor) {
        this._positionPopover(this.activePopover, this.activePopoverContext.anchor);
      }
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

  /** Builds a stroked SVG element without innerHTML (AMO zero-warning clean). */
  _svgShapes(size, shapes, strokeWidth = '2', viewBox = '0 0 24 24') {
    const NS = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(NS, 'svg');
    const attrs = {
      width: String(size), height: String(size), viewBox, fill: 'none', stroke: 'currentColor',
      'stroke-width': String(strokeWidth), 'stroke-linecap': 'round', 'stroke-linejoin': 'round',
      'aria-hidden': 'true'
    };
    for (const [k, v] of Object.entries(attrs)) svg.setAttribute(k, v);
    for (const [tag, shapeAttrs] of shapes) {
      const el = document.createElementNS(NS, tag);
      for (const [ak, av] of Object.entries(shapeAttrs)) el.setAttribute(ak, String(av));
      svg.appendChild(el);
    }
    svg.style.cssText = 'display: block; pointer-events: none;';
    return svg;
  }

  _buildCircleAvatar(color, kind = 'login', size = 28) {
    const badge = document.createElement('span');
    const theme = this._getThemeTokens();
    const iconSize = size <= 28 ? 14 : 15;
    badge.style.cssText = `display: inline-flex; align-items: center; justify-content: center; width: ${size}px; height: ${size}px; border-radius: 6px; background: ${color || theme.secondaryBg}; color: ${color ? theme.primaryText : theme.text}; border: 1px solid ${theme.border}; box-sizing: border-box; flex: none;`;
    if (kind === 'sparkle') {
      badge.appendChild(this._svgShapes(iconSize, [
        ['path', { d: 'M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9L12 3z' }]
      ], '2.1'));
    } else if (kind === 'card') {
      badge.appendChild(this._svgShapes(iconSize, [
        ['rect', { x: '2', y: '5', width: '20', height: '14', rx: '2.5' }],
        ['line', { x1: '2', y1: '10', x2: '22', y2: '10' }]
      ], '2'));
    } else if (kind === 'identity') {
      badge.appendChild(this._svgShapes(iconSize, [
        ['circle', { cx: '12', cy: '8', r: '4' }],
        ['path', { d: 'M5 20a7 7 0 0 1 14 0' }]
      ], '2'));
    } else {
      badge.appendChild(this._svgShapes(iconSize, [
        ['circle', { cx: '8.5', cy: '12', r: '3.5' }],
        ['path', { d: 'M12 12h9M18 12v3M21 12v2' }]
      ], '2.2'));
    }
    return badge;
  }

  _buildTotpRingChip(code, remaining, theme, interactive, onCopy, onExpire = null) {
    const formatted = String(code || '').length === 6
      ? `${code.slice(0, 3)} ${code.slice(3)}`
      : String(code || '');
    let secs = Number.isFinite(remaining) ? Math.max(0, Math.min(30, Math.round(remaining))) : (30 - (Math.floor(Date.now() / 1000) % 30));
    const r = 7;
    const circ = 2 * Math.PI * r;
    const offsetFor = (s) => circ * (1 - Math.max(0, Math.min(30, s)) / 30);

    const wrap = document.createElement('span');
    wrap.style.cssText = `display: inline-flex; align-items: center; gap: 6px; padding: 3px 6px; border-radius: 8px; font-family: ui-monospace, "SF Mono", Menlo, monospace; font-size: 12px; font-weight: 650; font-variant-numeric: tabular-nums; color: ${theme.text}; flex: none;`;
    const NS = 'http://www.w3.org/2000/svg';
    const ringSvg = document.createElementNS(NS, 'svg');
    ringSvg.setAttribute('width', '17');
    ringSvg.setAttribute('height', '17');
    ringSvg.setAttribute('viewBox', '0 0 18 18');
    ringSvg.style.cssText = 'transform: rotate(-90deg); flex: none;';
    const track = document.createElementNS(NS, 'circle');
    for (const [k, v] of [['cx', '9'], ['cy', '9'], ['r', String(r)], ['fill', 'none'], ['stroke', theme.border], ['stroke-width', '2.2']]) {
      track.setAttribute(k, v);
    }
    const arc = document.createElementNS(NS, 'circle');
    arc.setAttribute('class', 'nexxpass-totp-arc');
    for (const [k, v] of [
      ['cx', '9'], ['cy', '9'], ['r', String(r)], ['fill', 'none'],
      ['stroke', secs <= 5 ? theme.amber : theme.accent], ['stroke-width', '2.2'],
      ['stroke-linecap', 'round'], ['stroke-dasharray', circ.toFixed(2)],
      ['stroke-dashoffset', offsetFor(secs).toFixed(2)]
    ]) {
      arc.setAttribute(k, v);
    }
    ringSvg.append(track, arc);
    wrap.appendChild(ringSvg);
    // The code goes in as text: nothing from the vault is parsed as HTML.
    const codeText = document.createElement('span');
    codeText.textContent = formatted;
    wrap.appendChild(codeText);

    // Live 1Password-style countdown tick; refreshes menu when the 30s window rolls over.
    this._popoverTimers = this._popoverTimers || [];
    const timerId = setInterval(() => {
      if (!wrap.isConnected) {
        clearInterval(timerId);
        return;
      }
      secs = Math.max(0, secs - 1);
      if (arc) {
        arc.setAttribute('stroke-dashoffset', offsetFor(secs).toFixed(2));
        arc.setAttribute('stroke', secs <= 5 ? theme.amber : theme.accent);
      }
      if (secs === 0) {
        clearInterval(timerId);
        if (typeof onExpire === 'function') onExpire();
      }
    }, 1000);
    this._popoverTimers.push(timerId);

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
    body.style.cssText = 'padding: 6px; max-height: 280px; overflow-y: auto; scrollbar-width: none; display: flex; flex-direction: column; gap: 4px;';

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
      seal.style.cssText = `display: inline-flex; align-items: center; justify-content: center; width: 40px; height: 40px; border-radius: 10px; background: ${sealColor}; color: ${isApproval ? theme.primaryText : '#FFFFFF'};`;
      seal.appendChild(this._svgShapes(17, [
        ['path', { d: 'M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z' }],
        ['line', { x1: '9', y1: '9', x2: '15', y2: '15' }],
        ['line', { x1: '15', y1: '9', x2: '9', y2: '15' }]
      ], '2.1'));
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
      this._positionPopover(popover, anchor);
      this.activePopover = popover;
      return;
    }

    // 1. Locked State UI (compact Liquid Glass lock card)
    if (isLocked) {
      const lockWrap = document.createElement('div');
      lockWrap.style.cssText = 'display: flex; flex-direction: column; align-items: center; text-align: center; padding: 10px 8px 8px; gap: 8px;';

      const seal = document.createElement('span');
      seal.style.cssText = `display: inline-flex; align-items: center; justify-content: center; width: 40px; height: 40px; border-radius: 10px; background: ${theme.accent}; color: ${theme.primaryText};`;
      seal.appendChild(this._svgShapes(17, [
        ['rect', { x: '5', y: '11', width: '14', height: '10', rx: '2' }],
        ['path', { d: 'M8 11V7a4 4 0 0 1 8 0v4' }]
      ], '2.2'));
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
          await this._showAutofillMenu(fields, anchor, { autoFillSingle: true });
          return;
        }

        if (unlockResp?.error?.code === 'VAULT_LOCKED') {
          lockInfo.textContent = nexxpassT('finishUnlocking');
          const unlocked = await this._waitForVaultUnlock(25000);
          if (unlocked) {
            await this._safeSendMessage({ type: 'unlockVault', reason: 'inline_autofill_popover' });
            this._setVaultStatus('unlocked');
            await this._showAutofillMenu(fields, anchor, { autoFillSingle: true });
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
      this._positionPopover(popover, anchor);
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
      const pkPreview = this._previewTargetsFor('login', fields, anchor);
      passkeys.forEach((pk, idx) => {
        renderedCount++;
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; align-items: center; gap: 10px; width: 100%; box-sizing: border-box; padding: 9px 10px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
        item._nexxpassPreviewTargets = pkPreview;
        item.addEventListener('mouseenter', () => {
          item.style.background = theme.cardHover;
          this._showFillPreview(pkPreview);
        });
        item.addEventListener('mouseleave', () => {
          item.style.background = theme.card;
          this._clearFillPreview();
        });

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
        const isLogin = kind === 'login';
        item.style.cssText = isLogin
          ? `all: initial; display: flex; align-items: center; gap: 9px; flex: 1; min-width: 0; box-sizing: border-box; padding: 5px 4px 5px 6px; border-radius: 6px; background: transparent; cursor: pointer; color: ${theme.text}; font-family: inherit;`
          : `all: initial; display: flex; align-items: center; gap: 9px; width: 100%; box-sizing: border-box; padding: 7px 8px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
        const rowPreview = this._previewTargetsFor(kind, fields, anchor);
        item._nexxpassPreviewTargets = rowPreview;
        if (!isLogin) {
          item.addEventListener('mouseenter', () => {
            item.style.background = theme.cardHover;
            this._showFillPreview(rowPreview);
          });
          item.addEventListener('mouseleave', () => {
            item.style.background = theme.card;
            this._clearFillPreview();
          });
        } else {
          item.addEventListener('mouseenter', () => this._showFillPreview(rowPreview));
          item.addEventListener('mouseleave', () => this._clearFillPreview());
        }

        item.appendChild(this._buildCircleAvatar(this._pickAvatarColor(cred.title || cred.domain, idx, kind), kind));

        const left = document.createElement('div');
        left.style.cssText = 'display: flex; flex-direction: column; gap: 1px; overflow: hidden; min-width: 0; flex: 1;';

        const primary = document.createElement('span');
        const secondary = document.createElement('span');

        if (kind === 'totp') {
          primary.textContent = cred.title || cred.domain || window.location.hostname;
          secondary.textContent = nexxpassT('clickToFill');
        } else if (kind === 'card') {
          primary.textContent = cred.title || cred.cardBrand || nexxpassT('paymentCard');
          const fills = this._fillsSummary(fields);
          const brand = cred.cardBrand && cred.cardBrand !== primary.textContent ? cred.cardBrand : '';
          const last4 = cred.cardLast4 || cred.last4;
          const tail = last4 ? `•••• ${String(last4).slice(-4)}` : '';
          secondary.textContent = [brand, tail, fills].filter(Boolean).join(' · ') || nexxpassT('paymentCard');
        } else if (kind === 'identity') {
          // Who it is, then their email: the name in bold, the email under it.
          const { email, name } = this._identityLabels(cred);
          primary.textContent = name || email || nexxpassT('identity');
          const fills = this._fillsSummary(fields);
          secondary.textContent = [email !== primary.textContent ? email : '', fills].filter(Boolean).join(' · ') ||
            nexxpassT('identity');
        } else {
          // Login row: username bold on line 1, site · folder + compact pills on line 2
          primary.textContent = cred.username || cred.title || cred.domain || window.location.hostname;
          const siteLabel = cred.title || cred.domain || window.location.hostname;
          secondary.textContent = cred.folderName ? `${siteLabel} · ${cred.folderName}` : siteLabel;
        }

        primary.style.cssText = `font-size: 12.5px; font-weight: 600; line-height: 1.25; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        secondary.style.cssText = `font-size: 11px; line-height: 1.25; color: ${theme.muted}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; min-width: 0;`;

        left.appendChild(primary);
        if (isLogin) {
          const pills = [];
          const alerts = Array.isArray(cred.securityAlerts) ? cred.securityAlerts : [];
          if (window.location.protocol === 'http:' && cred.scheme === 'https') {
            pills.push({ label: nexxpassT('securityHintHttp'), warn: true, title: nexxpassT('insecurePageWarning') });
          } else if (alerts.includes('weak')) {
            pills.push({ label: nexxpassT('securityHintWeak'), warn: true, title: nexxpassT('securityHintWeakTitle') });
          } else if (alerts.includes('reused')) {
            pills.push({ label: nexxpassT('securityHintReused'), warn: true, title: nexxpassT('securityHintReusedTitle') });
          }
          if (cred.hasTotp || cred.totpCode) pills.push({ label: nexxpassT('has2faBadge'), warn: false });
          if (credentials.length > 1 && cred.lastUsed) pills.push({ label: nexxpassT('lastUsedBadge'), warn: false });

          if (secondary.textContent || pills.length) {
            const subLine = document.createElement('div');
            subLine.style.cssText = 'display: flex; align-items: center; gap: 5px; min-width: 0; overflow: hidden;';
            if (secondary.textContent) subLine.appendChild(secondary);
            for (const p of pills) {
              const pill = document.createElement('span');
              pill.textContent = p.label;
              if (p.warn) {
                pill.dataset.nexxpassSecurityHint = '1';
                if (p.title) pill.title = p.title;
                const warnBg = theme.isDark ? 'rgba(217, 119, 6, 0.18)' : 'rgba(217, 119, 6, 0.12)';
                pill.style.cssText = `font-size: 9.5px; font-weight: 600; line-height: 1.2; padding: 1px 5px; border-radius: 4px; background: ${warnBg}; color: ${theme.amber}; flex: none;`;
              } else {
                pill.style.cssText = `font-size: 9.5px; font-weight: 600; line-height: 1.2; padding: 1px 5px; border-radius: 4px; background: ${theme.accentSoft}; color: ${theme.accentText}; flex: none;`;
              }
              subLine.appendChild(pill);
            }
            left.appendChild(subLine);
          }
        } else if (secondary.textContent) {
          left.appendChild(secondary);
        }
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
            null,
            () => {
              if (this.activePopover && this.activePopoverContext?.anchor === anchor) {
                this._showAutofillMenu(fields, anchor);
              }
            }
          );
          item.appendChild(ringChip);
        }

        // A login saved for https going into a plain-http page could be read
        // on the network: ask once, in the row itself, instead of a dialog.
        const insecurePage = window.location.protocol === 'http:' && cred.scheme === 'https' &&
          (cred.recordType || 'login') === 'login';
        let confirmedInsecure = false;
        item._nexxpassIsInsecurePending = () => insecurePage && !confirmedInsecure && fields.formKind !== 'totp';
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
            const targets = fields.otpInputs?.length ? fields.otpInputs : [anchor];
            const previous = targets.map((el) => ({ el, value: el.value }));
            this._fillOtpInputs(fields.otpInputs, cred.totpCode);
            this._flashFilledFields?.(targets);
            this._showFillFeedback?.({ previous, targets });
          } else {
            this._fillFormWithCredential(fields, cred.id);
          }
        });
        if (isLogin) {
          const rowWrap = document.createElement('div');
          rowWrap.style.cssText = 'display: flex; flex-direction: column; gap: 4px; width: 100%;';

          const rowLine = document.createElement('div');
          rowLine.style.cssText = `display: flex; align-items: center; gap: 2px; width: 100%; box-sizing: border-box; padding: 2px 4px 2px 2px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border};`;
          rowLine.addEventListener('mouseenter', () => { rowLine.style.background = theme.cardHover; });
          rowLine.addEventListener('mouseleave', () => { rowLine.style.background = theme.card; });

          const moreBtn = document.createElement('button');
          moreBtn.type = 'button';
          moreBtn._nexxpassAccessory = true;
          moreBtn.dataset.nexxpassQuickToggle = '1';
          moreBtn.setAttribute('aria-label', nexxpassT('rowQuickActions'));
          moreBtn.setAttribute('aria-expanded', 'false');
          moreBtn.title = nexxpassT('rowQuickActions');
          moreBtn.style.cssText = `all: initial; flex: none; width: 26px; height: 26px; box-sizing: border-box; display: inline-flex; align-items: center; justify-content: center; border-radius: 6px; background: transparent; color: ${theme.muted}; cursor: pointer;`;
          moreBtn.appendChild(this._svgIcon(['M5 12h.01', 'M12 12h.01', 'M19 12h.01']));
          moreBtn.addEventListener('mouseenter', () => { moreBtn.style.background = theme.accentSoft; moreBtn.style.color = theme.text; });
          moreBtn.addEventListener('mouseleave', () => { moreBtn.style.background = 'transparent'; moreBtn.style.color = theme.muted; });

          const quickTray = document.createElement('div');
          quickTray.dataset.nexxpassQuickTray = '1';
          quickTray.style.cssText = 'display: none; flex-wrap: wrap; gap: 4px; padding: 2px 0;';

          const addQuickChip = (labelKey, actionName, onCopy) => {
            const chip = document.createElement('button');
            chip.type = 'button';
            chip._nexxpassAccessory = true;
            chip.dataset.nexxpassQuickAction = actionName;
            const defaultText = nexxpassT(labelKey);
            chip.textContent = defaultText;
            chip.style.cssText = `all: initial; flex: 1; min-width: 0; box-sizing: border-box; padding: 5px 8px; border-radius: 6px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.text}; font-family: inherit; font-size: 11px; font-weight: 550; text-align: center; white-space: nowrap; cursor: pointer;`;
            chip.addEventListener('mouseenter', () => { chip.style.background = theme.cardHover; });
            chip.addEventListener('mouseleave', () => { chip.style.background = theme.secondaryBg; });
            this._onTrustedClick(chip, async (e) => {
              e.stopPropagation();
              const ok = await onCopy();
              if (ok) {
                chip.textContent = nexxpassT('copied');
                chip.style.color = theme.green;
                this._announce?.(nexxpassT('copied'));
                setTimeout(() => {
                  chip.textContent = defaultText;
                  chip.style.color = theme.text;
                }, 1200);
              }
            });
            quickTray.appendChild(chip);
          };

          if (cred.username) {
            addQuickChip('quickCopyUsername', 'username', async () => {
              try {
                await navigator.clipboard?.writeText?.(cred.username);
                return true;
              } catch (_) {
                return false;
              }
            });
          }

          addQuickChip('quickCopyPassword', 'password', async () => {
            const resp = await this._safeSendMessage({
              type: 'getCredentialForFill',
              credentialId: cred.id,
              domain: window.location.hostname
            });
            const pw = resp?.success ? resp.data?.password : '';
            if (!pw) return false;
            return this._copySecretToClipboard
              ? await this._copySecretToClipboard(pw)
              : await navigator.clipboard?.writeText?.(pw).then(() => true).catch(() => false);
          });

          if (cred.hasTotp || cred.totpCode) {
            addQuickChip('quickCopy2fa', 'totp', async () => {
              let code = cred.totpCode ? String(cred.totpCode).replace(/\s+/g, '') : '';
              if (!code) {
                const resp = await this._safeSendMessage({
                  type: 'getCredentialForFill',
                  credentialId: cred.id,
                  domain: window.location.hostname
                });
                const rawTotp = resp?.success ? resp.data?.totp : '';
                if (rawTotp) code = String(rawTotp).split('?')[0].replace(/\s+/g, '');
              }
              if (!code) return false;
              return this._copySecretToClipboard
                ? await this._copySecretToClipboard(code)
                : await navigator.clipboard?.writeText?.(code).then(() => true).catch(() => false);
            });
          }

          this._onTrustedClick(moreBtn, (e) => {
            e.stopPropagation();
            const opening = quickTray.style.display === 'none';
            popover.querySelectorAll('[data-nexxpass-quick-tray]').forEach((t) => {
              t.style.display = 'none';
            });
            popover.querySelectorAll('[data-nexxpass-quick-toggle]').forEach((b) => {
              b.setAttribute('aria-expanded', 'false');
            });
            if (opening) {
              quickTray.style.display = 'flex';
              moreBtn.setAttribute('aria-expanded', 'true');
            }
            this._positionPopover(popover, anchor);
          });

          item._nexxpassRowWrap = rowWrap;
          item._nexxpassQuickTray = quickTray;
          rowLine.append(item, moreBtn);
          rowWrap.append(rowLine, quickTray);
          body.appendChild(rowWrap);
        } else {
          body.appendChild(item);
        }
      });
    }

    // Sign-up email field: the emails saved in the person's identities.
    const emailSuggestions = Array.isArray(response?.emailSuggestions) ? response.emailSuggestions : [];
    const emailPreview = this._previewTargetsFor('email', fields, anchor);
    emailSuggestions.forEach((s) => {
      renderedCount++;
      const item = document.createElement('button');
      item.type = 'button';
      item.style.cssText = `all: initial; display: flex; align-items: center; gap: 10px; width: 100%; box-sizing: border-box; padding: 9px 10px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
      item._nexxpassPreviewTargets = emailPreview;
      item.addEventListener('mouseenter', () => {
        item.style.background = theme.cardHover;
        this._showFillPreview(emailPreview);
      });
      item.addEventListener('mouseleave', () => {
        item.style.background = theme.card;
        this._clearFillPreview();
      });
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
        const previous = [{ el: anchor, value: anchor.value }];
        this._setInputValue(anchor, s.email);
        this._flashFilledFields?.([anchor]);
        this._showFillFeedback?.({ previous, targets: [anchor] });
      });
      body.appendChild(item);
    });

    // Masked / Alias Email suggestion on sign-up forms (SimpleLogin, Addy.io, Fastmail, DuckDuckGo, Custom)
    if (response?.emailAlias?.enabled) {
      renderedCount++;
      const providerNames = {
        simplelogin: 'SimpleLogin',
        addy: 'Addy.io',
        fastmail: 'Fastmail',
        duckduckgo: 'DuckDuckGo',
        custom: nexxpassT('aliasProviderCustom')
      };
      const providerLabel = providerNames[response.emailAlias.provider] || response.emailAlias.provider;
      const aliasItem = document.createElement('button');
      aliasItem.type = 'button';
      aliasItem.dataset.nexxpassAliasEmail = '1';
      aliasItem.style.cssText = `all: initial; display: flex; align-items: center; gap: 10px; width: 100%; box-sizing: border-box; padding: 9px 10px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit;`;
      aliasItem._nexxpassPreviewTargets = emailPreview;
      aliasItem.addEventListener('mouseenter', () => {
        aliasItem.style.background = theme.cardHover;
        this._showFillPreview(emailPreview);
      });
      aliasItem.addEventListener('mouseleave', () => {
        aliasItem.style.background = theme.card;
        this._clearFillPreview();
      });
      aliasItem.appendChild(this._buildCircleAvatar(null, 'sparkle'));
      const left = document.createElement('div');
      left.style.cssText = 'display: flex; flex-direction: column; overflow: hidden; flex: 1;';
      const primary = document.createElement('span');
      primary.textContent = nexxpassT('createMaskedEmail');
      primary.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
      const secondary = document.createElement('span');
      secondary.textContent = providerLabel;
      secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 2px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
      left.append(primary, secondary);
      aliasItem.appendChild(left);

      let creating = false;
      this._onTrustedClick(aliasItem, async () => {
        if (creating) return;
        creating = true;
        secondary.textContent = nexxpassT('creatingMaskedEmail');
        secondary.style.color = theme.muted;
        const resp = await this._safeSendMessage({ type: 'generateEmailAlias' });
        if (resp?.success && resp.email) {
          this._closePopover();
          const previous = [{ el: anchor, value: anchor.value }];
          this._setInputValue(anchor, resp.email);
          this._flashFilledFields?.([anchor]);
          this._showFillFeedback?.({ previous, targets: [anchor] });
          return;
        }
        creating = false;
        secondary.textContent = resp?.error?.message || nexxpassT('maskedEmailFailed');
        secondary.style.color = theme.red;
      });
      body.appendChild(aliasItem);
    }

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

    // On any password field where a generator wasn't already offered, allow
    // on-demand 1Password-style inline password suggestion right in the menu.
    const isPasswordAnchor = anchor?.tagName === 'INPUT' &&
      (anchor.getAttribute('type') || '').toLowerCase() === 'password';
    if (response?.success && !offersGenerated && isPasswordAnchor && typeof NexxPassSignupDetect !== 'undefined') {
      const genBtn = document.createElement('button');
      genBtn.type = 'button';
      genBtn.dataset.nexxpassSuggestPassword = '1';
      genBtn.textContent = nexxpassT('suggestPasswordAction');
      genBtn.style.cssText = `all: initial; display: flex; align-items: center; justify-content: center; gap: 6px; width: 100%; box-sizing: border-box; padding: 7px 10px; margin-top: 2px; border-radius: 8px; border: 1px dashed ${theme.border}; font-family: inherit; font-size: 12px; font-weight: 600; color: ${theme.text}; cursor: pointer; text-align: center;`;
      genBtn.addEventListener('mouseenter', () => { genBtn.style.background = theme.cardHover; });
      genBtn.addEventListener('mouseleave', () => { genBtn.style.background = 'transparent'; });
      this._onTrustedClick(genBtn, () => {
        const pw = this._generateSuggestion(anchor);
        if (!pw) return;
        const genRow = this._buildGeneratorRow(theme, anchor, fields, pw);
        genBtn.replaceWith(genRow);
        if (this.activePopover && this.activePopoverContext?.anchor) {
          this._positionPopover(this.activePopover, this.activePopoverContext.anchor);
        }
      });
      body.appendChild(genBtn);
      popover._nexxpassAfterRows = genBtn;
    }

    // Inline cross-vault search right inside the popover (works on both Chrome
    // and Firefox without relying on chrome.action.openPopup()).
    if (response?.success && !offersGenerated) {
      const search = document.createElement('button');
      search.type = 'button';
      search.dataset.nexxpassOpenInlineSearch = '1';
      search.style.cssText = `all: initial; display: flex; align-items: center; justify-content: center; gap: 6px; width: 100%; box-sizing: border-box; padding: 6px 8px; margin-top: 2px; border-top: 1px solid ${theme.border}; border-radius: 0 0 6px 6px; font-family: inherit; font-size: 11.5px; font-weight: 550; color: ${theme.muted}; cursor: pointer;`;
      search.appendChild(this._svgShapes(12, [
        ['circle', { cx: '11', cy: '11', r: '7.5' }],
        ['path', { d: 'm20 20-4.2-4.2' }]
      ], '2.2'));
      const searchLabel = document.createElement('span');
      searchLabel.textContent = nexxpassT('searchVault');
      search.appendChild(searchLabel);
      search.addEventListener('mouseenter', () => { search.style.background = theme.cardHover; search.style.color = theme.text; });
      search.addEventListener('mouseleave', () => { search.style.background = 'transparent'; search.style.color = theme.muted; });
      this._onTrustedClick(search, () => {
        this._enterInlineVaultSearch(popover, body, anchor, fields, theme);
      });
      body.appendChild(search);
      if (!popover._nexxpassAfterRows) popover._nexxpassAfterRows = search;
    }

    popover.appendChild(body);
    this._mountGuarded(popover);
    this._positionPopover(popover, anchor);
    this.activePopover = popover;
  }

  /**
   * 1Password-style inline cross-vault search inside the open popover.
   * Queries `searchInlineVault` (bounded to 8 metadata-only results, scoped
   * to this tab+frame) so the user can find and fill any login, card, or
   * identity without leaving the page—on both Chrome and Firefox.
   */
  _enterInlineVaultSearch(popover, body, anchor, fields, theme) {
    const savedNodes = [...body.childNodes];
    body.textContent = '';

    const bar = document.createElement('div');
    bar.style.cssText = 'display: flex; align-items: center; gap: 6px;';

    const backBtn = document.createElement('button');
    backBtn.type = 'button';
    backBtn.setAttribute('aria-label', nexxpassT('inlineSearchBack'));
    backBtn.title = nexxpassT('inlineSearchBack');
    backBtn.style.cssText = `all: initial; flex: none; display: inline-flex; align-items: center; justify-content: center; width: 32px; height: 32px; border-radius: 8px; border: 1px solid ${theme.border}; background: ${theme.secondaryBg}; color: ${theme.text}; cursor: pointer;`;
    backBtn.appendChild(this._svgIcon(['M15 18l-6-6 6-6']));
    backBtn.addEventListener('mouseenter', () => { backBtn.style.background = theme.cardHover; });
    backBtn.addEventListener('mouseleave', () => { backBtn.style.background = theme.secondaryBg; });

    const inputWrap = document.createElement('div');
    inputWrap.style.cssText = `flex: 1; min-width: 0; display: flex; align-items: center; gap: 6px; height: 32px; padding: 0 10px; border-radius: 8px; border: 1px solid ${theme.border}; background: ${theme.surface}; box-sizing: border-box;`;
    const input = document.createElement('input');
    input.type = 'text';
    input.dataset.nexxpassVaultSearch = '1';
    input.placeholder = nexxpassT('searchVault');
    input.setAttribute('aria-label', nexxpassT('searchVault'));
    input.autocomplete = 'off';
    input.style.cssText = `all: initial; flex: 1; min-width: 0; font-family: inherit; font-size: 12.5px; color: ${theme.text};`;
    input.addEventListener('focus', () => { inputWrap.style.borderColor = theme.accent; });
    input.addEventListener('blur', () => { inputWrap.style.borderColor = theme.border; });
    inputWrap.appendChild(input);
    bar.append(backBtn, inputWrap);

    const resultsBox = document.createElement('div');
    resultsBox.dataset.nexxpassSearchResults = '1';
    resultsBox.style.cssText = 'display: flex; flex-direction: column; gap: 5px;';

    const hint = document.createElement('div');
    hint.style.cssText = `padding: 8px 6px; font-size: 11.5px; color: ${theme.muted}; text-align: center;`;
    hint.textContent = nexxpassT('inlineSearchHint');
    resultsBox.appendChild(hint);

    let searchTimer = null;
    let searchSeq = 0;

    const renderResults = (creds, query) => {
      resultsBox.textContent = '';
      if (!creds.length) {
        const empty = document.createElement('div');
        empty.style.cssText = `padding: 10px 6px; font-size: 12px; color: ${theme.muted}; text-align: center;`;
        empty.textContent = nexxpassT('popupNoMatches', query);
        resultsBox.appendChild(empty);
        this._positionPopover(popover, anchor);
        return;
      }
      for (const cred of creds) {
        const kind = cred.recordType === 'card'
          ? 'card'
          : cred.recordType === 'identity'
            ? 'identity'
            : 'login';
        const item = document.createElement('button');
        item.type = 'button';
        item.dataset.nexxpassSearchItemId = cred.id || '';
        item.style.cssText = `all: initial; display: flex; align-items: center; gap: 10px; width: 100%; box-sizing: border-box; padding: 8px 10px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit; text-align: left;`;
        const preview = this._previewTargetsFor(kind, fields, anchor);
        item._nexxpassPreviewTargets = preview;
        item.addEventListener('mouseenter', () => {
          item.style.background = theme.cardHover;
          this._showFillPreview(preview);
        });
        item.addEventListener('mouseleave', () => {
          item.style.background = theme.card;
          this._clearFillPreview();
        });
        item.appendChild(this._buildCircleAvatar(null, kind));
        const col = document.createElement('div');
        col.style.cssText = 'display: flex; flex-direction: column; overflow: hidden; flex: 1;';
        const primary = document.createElement('span');
        primary.style.cssText = `font-size: 12.5px; font-weight: 600; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        const secondary = document.createElement('span');
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 1px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        if (kind === 'card') {
          primary.textContent = cred.title || cred.cardBrand || nexxpassT('paymentCard');
          const tail = cred.cardLast4 ? `•••• ${String(cred.cardLast4).slice(-4)}` : '';
          secondary.textContent = [cred.cardBrand, tail].filter(Boolean).join(' · ') || nexxpassT('paymentCard');
        } else if (kind === 'identity') {
          const { email, name } = this._identityLabels(cred);
          primary.textContent = name || email || nexxpassT('identity');
          secondary.textContent = email !== primary.textContent ? email : nexxpassT('identity');
        } else {
          primary.textContent = cred.username || cred.title || cred.domain;
          secondary.textContent = [cred.title || cred.domain, cred.folderName].filter(Boolean).join(' · ');
        }
        col.append(primary);
        if (secondary.textContent) col.append(secondary);
        item.appendChild(col);
        this._onTrustedClick(item, () => {
          this._closePopover();
          this._fillFormWithCredential(fields, cred.id);
        });
        resultsBox.appendChild(item);
      }
      this._positionPopover(popover, anchor);
    };

    input.addEventListener('input', () => {
      clearTimeout(searchTimer);
      const q = input.value.trim();
      if (!q) {
        resultsBox.textContent = '';
        resultsBox.appendChild(hint);
        this._positionPopover(popover, anchor);
        return;
      }
      const seq = ++searchSeq;
      searchTimer = setTimeout(async () => {
        const resp = await this._safeSendMessage({ type: 'searchInlineVault', query: q });
        if (seq !== searchSeq || !resultsBox.isConnected) return;
        if (resp?.success) {
          renderResults(Array.isArray(resp.credentials) ? resp.credentials : [], q);
        } else {
          resultsBox.textContent = '';
          const err = document.createElement('div');
          err.style.cssText = `padding: 8px 6px; font-size: 11.5px; color: ${theme.muted}; text-align: center;`;
          err.textContent = resp?.error?.message || nexxpassT('unlockDesktopToAutofill');
          resultsBox.appendChild(err);
        }
      }, 150);
    });

    this._onTrustedClick(backBtn, () => {
      clearTimeout(searchTimer);
      body.textContent = '';
      for (const node of savedNodes) body.appendChild(node);
      this._positionPopover(popover, anchor);
    });

    body.append(bar, resultsBox);
    this._positionPopover(popover, anchor);
    input.focus({ preventScroll: true });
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
      const reqJson = this._passkeyRequestJsonFor?.(this.conditionalWebAuthn.requestJson, pk.rpId) ||
        this.conditionalWebAuthn.requestJson;
      const authResp = await this._safeSendMessage({
        type: 'authenticatePasskey',
        origin: window.location.origin,
        requestJson: reqJson,
        credentialId: pk.credentialId
      });
      if (authResp?.success && authResp.data?.assertionResponseJson) {
        const condId = this.conditionalWebAuthn.id;
        this.conditionalWebAuthn = null;
        window.postMessage({
          source: 'nexxpass-webauthn-conditional-resolve',
          id: condId,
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
