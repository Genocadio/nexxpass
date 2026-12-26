/**
 * NexxPass content script: Manual fallback for when detection is wrong.
 *  - Right-click a field → "NexxPass" → show suggestions there, or choose it
 *    as the username / password field for this site (remembered per host by
 *    field-overrides.js), or forget those choices.
 *  - The keyboard shortcut (manifest "commands") opens the menu on the
 *    focused field, or on the page's login form if no field has focus.
 * The background sends these as { type: 'manualAction', action } to the
 * frame the user right-clicked in (or to every frame, for the shortcut).
 */

// How long after the right-click its target still counts.
const CONTEXT_TARGET_TTL_MS = 60000;

nexxpassMixin(class FormDetectorManual {
  _installManualFallback() {
    this._fieldOverrides = null;
    this._hasPageChoices = false;
    this._contextTarget = null;
    this._boundContextMenu = (e) => {
      if (!e.isTrusted) return;
      const el = this._eventTargetDeep(e);
      if (this._isOwnUi(el)) return;
      // A right-click elsewhere closes the menu, as a left click does.
      if (this.activePopover) this._closePopover();
      this._contextTarget = this._isManualTarget(el) ? { el, at: Date.now() } : null;
    };
    document.addEventListener('contextmenu', this._boundContextMenu, true);
    this._loadFieldOverrides();
  }

  async _loadFieldOverrides() {
    const key = NexxPassFieldOverrides.STORAGE_KEY;
    try {
      const all = (await chrome.storage.local.get(key))?.[key];
      this._fieldOverrides = NexxPassFieldOverrides.forHost(all, window.location.hostname);
      if (this._fieldOverrides) this.scanForForms();
    } catch (_) {
      // storage unavailable (extension reloaded): detection works without it
    }
  }

  _isManualTarget(el) {
    if (!el || el.tagName !== 'INPUT' || el.disabled || el.readOnly || this._isOwnUi(el)) return false;
    const type = (el.getAttribute('type') || 'text').toLowerCase();
    return ['text', 'email', 'tel', 'password', 'number', 'url', 'search'].includes(type);
  }

  /** Whether the user chose this input as `role` ('username' | 'password'). */
  _isChosenField(el, role) {
    if (!el) return false;
    if (el._nexxpassChosenRole) return el._nexxpassChosenRole === role;
    const fp = this._fieldOverrides?.[role];
    return Boolean(fp && NexxPassFieldOverrides.matches(el, fp));
  }

  _chosenInputs(role) {
    return this._querySelectorAllDeep('input')
      .filter(el => this._isChosenField(el, role) && this._isInputVisible(el));
  }

  /**
   * Runs at the end of every scan: each chosen field gets an icon whose menu
   * fills the chosen username and password, whatever detection thought.
   */
  _applyFieldOverrides() {
    if (!this._fieldOverrides && !this._hasPageChoices) return;
    const users = this._chosenInputs('username');
    const passwords = this._chosenInputs('password');
    for (const input of [...users, ...passwords]) {
      const form = input.form || this._closestDeep(input, 'form');
      const scope = form || this._closestDeep(input, 'fieldset, [role="form"], section, main') || document;
      const inScope = new Set(this._querySelectorAllDeep('input', scope));
      const detected = Array.from(this.detectedForms.values()).find(
        f => !f.manual && (f.usernameInputs?.includes(input) || f.passwordInputs?.includes(input))
      );
      const user = users.find(el => inScope.has(el)) ||
        detected?.usernameInputs?.find(el => !this._isChosenField(el, 'password')) || null;
      let pw = passwords.filter(el => inScope.has(el));
      if (pw.length === 0) {
        pw = detected?.passwordInputs ||
          [...inScope].filter(el => el.type === 'password' && this._isInputVisible(el) && el !== user);
      }
      const prev = this.detectedForms.get(input);
      if (prev?.manual && prev.usernameInputs[0] === (user || undefined) &&
          prev.passwordInputs.length === pw.length && prev.passwordInputs.every((el, i) => el === pw[i]) &&
          this.overlays.get(input)?.fields === prev) {
        continue;
      }
      const fields = {
        formKind: 'login',
        usernameInputs: user ? [user] : [],
        passwordInputs: pw,
        otpInputs: [],
        submitButton: detected?.submitButton ||
          (form && this._querySelectorDeep('button[type="submit"], input[type="submit"]', form)) || null,
        form: form || null,
        manual: true
      };
      this.detectedForms.set(input, fields);
      const meta = this.overlays.get(input);
      if (meta) this._removeOverlay(input, meta);
      this._attachAutofillOverlay(fields, [input]);
    }
  }

  /** What the menu should fill for a field the user pointed at. */
  _fieldsForManualTarget(el) {
    const known = this.detectedForms.get(el) ||
      Array.from(this.detectedForms.values()).find(
        f => Object.values(f).some(v => Array.isArray(v) && v.includes(el))
      );
    if (known) return known;
    const form = el.form || this._closestDeep(el, 'form');
    const scope = form || this._closestDeep(el, 'fieldset, [role="form"], section, main') || document;
    const inputs = this._querySelectorAllDeep('input', scope).filter(i => this._isInputVisible(i));
    const isPassword = el.type === 'password' || this._isChosenField(el, 'password');
    const textLike = (i) => ['text', 'email', 'tel', ''].includes((i.getAttribute('type') || 'text').toLowerCase());
    const before = inputs.slice(0, Math.max(0, inputs.indexOf(el))).filter(i => i !== el && textLike(i));
    return {
      formKind: 'login',
      usernameInputs: isPassword ? before.slice(-1) : [el],
      passwordInputs: isPassword ? [el] : inputs.filter(i => i.type === 'password'),
      otpInputs: [],
      submitButton: (form && this._querySelectorDeep('button[type="submit"], input[type="submit"]', form)) || null,
      form: form || null,
      manual: true
    };
  }

  _focusedManualTarget() {
    if (!document.hasFocus()) return null;
    let el = document.activeElement;
    while (el?.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
    return this._isManualTarget(el) ? el : null;
  }

  async _onManualAction(action) {
    // A context-menu click or the shortcut is the user's own action.
    this._lastTrustedInteractionAt = Date.now();

    if (action === 'forget-fields') {
      await this._forgetChosenFields();
      return true;
    }

    let el = null;
    if (action === 'fill-focused') {
      // Focus inside a child frame: that frame answers the shortcut.
      if (['IFRAME', 'FRAME'].includes(document.activeElement?.tagName)) return false;
      el = this._focusedManualTarget();
      if (!el && document.hasFocus()) {
        // No field focused: the page's first login form, like Bitwarden's shortcut.
        const fields = Array.from(this.detectedForms.values()).find(
          f => (f.formKind || 'login') === 'login' &&
            [...(f.usernameInputs || []), ...(f.passwordInputs || [])].some(i => i.isConnected && this._isInputVisible(i))
        );
        el = [...(fields?.usernameInputs || []), ...(fields?.passwordInputs || [])]
          .find(i => i.isConnected && this._isInputVisible(i)) || null;
      }
    } else {
      const ctx = this._contextTarget;
      if (ctx && ctx.el.isConnected && Date.now() - ctx.at < CONTEXT_TARGET_TTL_MS) el = ctx.el;
    }
    if (!el) return false;

    if (action === 'use-username' || action === 'use-password') {
      await this._chooseField(el, action === 'use-username' ? 'username' : 'password');
    }

    // 1Password/Bitwarden-style second press of Cmd+Shift+L while the menu is
    // already open on this field immediately fills the highlighted (or top) match.
    if (action === 'fill-focused' && this.activePopover && this.activePopoverContext?.anchor === el) {
      const targetBtn = (this._menuHighlight?.isConnected && this._menuHighlight.style.display !== 'none')
        ? this._menuHighlight
        : [...this.activePopover.querySelectorAll('button')].find(
            (b) => b._nexxpassActivate && !b._nexxpassAccessory && b.style.display !== 'none' &&
              (b._nexxpassFilter || b._nexxpassPreviewTargets?.length)
          );
      if (targetBtn?._nexxpassActivate) {
        targetBtn._nexxpassActivate();
        return true;
      }
    }

    el.focus({ preventScroll: true });
    await this._showAutofillMenu(this._fieldsForManualTarget(el), el);
    return true;
  }

  async _chooseField(el, role) {
    // One chosen field per role on the page.
    for (const other of this._querySelectorAllDeep('input')) {
      if (other._nexxpassChosenRole === role) delete other._nexxpassChosenRole;
    }
    el._nexxpassChosenRole = role;
    this._hasPageChoices = true;

    const fp = NexxPassFieldOverrides.fingerprint(el);
    if (fp) {
      const key = NexxPassFieldOverrides.STORAGE_KEY;
      const host = window.location.hostname;
      try {
        const all = (await chrome.storage.local.get(key))?.[key];
        const next = NexxPassFieldOverrides.remember(all, host, role, fp);
        await chrome.storage.local.set({ [key]: next });
        this._fieldOverrides = NexxPassFieldOverrides.forHost(next, host);
      } catch (_) {
        // kept for this page only
      }
    }

    // Drop what detection built around this field so the scan rebuilds it.
    for (const [key, fields] of Array.from(this.detectedForms.entries())) {
      if (Object.values(fields).some(v => Array.isArray(v) && v.includes(el))) {
        this.detectedForms.delete(key);
        for (const [input, meta] of Array.from(this.overlays.entries())) {
          if (meta.fields === fields) this._removeOverlay(input, meta);
        }
      }
    }
    this.scanForForms();
    this._announce(nexxpassT(fp ? 'fieldRemembered' : 'fieldChosenForPage'));
  }

  async _forgetChosenFields() {
    const key = NexxPassFieldOverrides.STORAGE_KEY;
    try {
      const all = (await chrome.storage.local.get(key))?.[key];
      await chrome.storage.local.set({ [key]: NexxPassFieldOverrides.forget(all, window.location.hostname) });
    } catch (_) {}
    this._fieldOverrides = null;
    this._hasPageChoices = false;
    for (const el of this._querySelectorAllDeep('input')) delete el._nexxpassChosenRole;
    for (const [key, fields] of Array.from(this.detectedForms.entries())) {
      if (!fields.manual) continue;
      this.detectedForms.delete(key);
      for (const [input, meta] of Array.from(this.overlays.entries())) {
        if (meta.fields === fields) this._removeOverlay(input, meta);
      }
    }
    this.scanForForms();
    this._announce(nexxpassT('fieldsForgotten'));
  }
});
