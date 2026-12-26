/**
 * NexxPass content script: Opening the menu from the field itself, like
 * Bitwarden's inline menu and 1Password, and narrowing it as you type, like
 * the browser's own autofill.
 *
 *  - A real click (or tap) in a detected field opens the menu below it; the
 *    down arrow in the field opens it too. Focus alone never does: pages
 *    focus fields on load and from scripts.
 *  - Typing in a username, email or name field narrows the list to what
 *    matches (suggest-filter.js) and reopens it when something matches.
 *    What is typed stays in the page: the list the menu already has is
 *    filtered, nothing is sent per keystroke. Password, one-time-code and
 *    card-number fields are never filtered: typing there closes the menu.
 *  - Quiet when there is nothing to offer: locked vault, no access, no
 *    matches, or the field already holds exactly the one suggestion.
 *  - Doesn't nag: after Escape it stays closed on that field until the field
 *    loses focus.
 *  - Every field of an address or card form opens the same menu (the icon
 *    sits on one of them).
 *
 * The person chooses how much of this they want (options page):
 *   menu: 'click' (default) | 'icon': only the field's icon | 'off': no icons
 *   cards / addresses and contact info: on (default) | off
 * The right-click menu and the keyboard shortcut work in every mode.
 */

const MENU_TRIGGER_KEY = 'nexxpassMenuTrigger';
const MENU_TRIGGERS = ['click', 'icon', 'off'];
const GENERATOR_PREFS_KEY = 'nexxpassGeneratorPrefs';
const SUGGEST_CARDS_KEY = 'nexxpassSuggestCards';
const SUGGEST_IDENTITIES_KEY = 'nexxpassSuggestIdentities';
const PAUSED_DOMAINS_KEY = 'nxpPausedDomains';
const CLIPBOARD_CLEAR_KEY = 'nexxpassClipboardClearSec';
const TYPEAHEAD_DELAY_MS = 120;
const TYPEAHEAD_CACHE_MS = 30000;

nexxpassMixin(class FormDetectorInlineMenu {
  _installInlineMenu() {
    this._menuTrigger = 'click';
    this._suppressedAnchor = null;
    this._generatorPrefs = {};
    this._suggestKinds = { card: true, identity: true };
    this._pausedDomains = new Set();
    this._clipboardClearSec = 30;
    this._typeaheadTimer = null;
    this._lastMenuAnswer = null;
    this._lastTabNavAt = 0;

    this._boundFieldClick = (e) => this._onFieldClick(e);
    this._boundFieldKeyDown = (e) => this._onFieldKeyDown(e);
    this._boundFieldInput = (e) => this._onFieldInput(e);
    this._boundFieldFocusIn = (e) => this._onFieldFocusIn(e);
    this._boundFieldFocusOut = (e) => this._onFieldFocusOut(e);
    document.addEventListener('click', this._boundFieldClick, true);
    document.addEventListener('keydown', this._boundFieldKeyDown, true);
    document.addEventListener('input', this._boundFieldInput, true);
    document.addEventListener('focusin', this._boundFieldFocusIn, true);
    document.addEventListener('focusout', this._boundFieldFocusOut, true);

    this._loadInlineMenuSettings();
    try {
      chrome.storage.onChanged?.addListener((changes, area) => {
        if (area !== 'local') return;
        if (changes[MENU_TRIGGER_KEY]) this._setMenuTrigger(changes[MENU_TRIGGER_KEY].newValue);
        if (changes[GENERATOR_PREFS_KEY]) this._generatorPrefs = changes[GENERATOR_PREFS_KEY].newValue || {};
        if (changes[SUGGEST_CARDS_KEY]) this._setSuggestKind('card', changes[SUGGEST_CARDS_KEY].newValue);
        if (changes[SUGGEST_IDENTITIES_KEY]) this._setSuggestKind('identity', changes[SUGGEST_IDENTITIES_KEY].newValue);
        if (changes[PAUSED_DOMAINS_KEY]) this._setPausedDomains(changes[PAUSED_DOMAINS_KEY].newValue);
        if (changes[CLIPBOARD_CLEAR_KEY]) this._setClipboardClearSec(changes[CLIPBOARD_CLEAR_KEY].newValue);
      });
    } catch (_) {
      // settings still apply on the next page load
    }
  }

  _removeInlineMenuListeners() {
    document.removeEventListener('click', this._boundFieldClick, true);
    document.removeEventListener('keydown', this._boundFieldKeyDown, true);
    document.removeEventListener('input', this._boundFieldInput, true);
    document.removeEventListener('focusin', this._boundFieldFocusIn, true);
    document.removeEventListener('focusout', this._boundFieldFocusOut, true);
    clearTimeout(this._typeaheadTimer);
  }

  async _loadInlineMenuSettings() {
    try {
      const res = await chrome.storage.local.get([
        MENU_TRIGGER_KEY, GENERATOR_PREFS_KEY, SUGGEST_CARDS_KEY, SUGGEST_IDENTITIES_KEY,
        PAUSED_DOMAINS_KEY, CLIPBOARD_CLEAR_KEY
      ]);
      const prefs = res?.[GENERATOR_PREFS_KEY];
      if (prefs && typeof prefs === 'object') this._generatorPrefs = prefs;
      this._setSuggestKind('card', res?.[SUGGEST_CARDS_KEY]);
      this._setSuggestKind('identity', res?.[SUGGEST_IDENTITIES_KEY]);
      this._setClipboardClearSec(res?.[CLIPBOARD_CLEAR_KEY]);
      this._setPausedDomains(res?.[PAUSED_DOMAINS_KEY]);
      this._setMenuTrigger(res?.[MENU_TRIGGER_KEY]);
    } catch (_) {
      // defaults
    }
  }

  _normalizePauseHost(host = window.location.hostname) {
    return String(host || '').trim().toLowerCase().replace(/\.+$/, '').replace(/^www\./, '');
  }

  _isSitePaused() {
    const host = this._normalizePauseHost();
    return Boolean(host && this._pausedDomains?.has(host));
  }

  _setPausedDomains(list) {
    const wasPaused = this._isSitePaused();
    const next = new Set(
      (Array.isArray(list) ? list : [])
        .map((d) => this._normalizePauseHost(d))
        .filter(Boolean)
    );
    this._pausedDomains = next;
    const isNowPaused = this._isSitePaused();
    if (isNowPaused === wasPaused) return;
    if (isNowPaused) {
      this._closePopover();
      for (const [input, meta] of Array.from(this.overlays.entries())) this._removeOverlay(input, meta);
    } else if (this._menuTrigger !== 'off') {
      this.scanForForms();
    }
  }

  _setClipboardClearSec(value) {
    if (typeof value === 'number' && Number.isFinite(value) && value >= 0) {
      this._clipboardClearSec = value;
    } else {
      this._clipboardClearSec = 30;
    }
  }

  /** Applies a trigger setting; 'off' takes the icons away, other modes bring them back. */
  _setMenuTrigger(value) {
    const next = MENU_TRIGGERS.includes(value) ? value : 'click';
    if (next === this._menuTrigger) return;
    const iconsChange = next === 'off' || this._menuTrigger === 'off';
    this._menuTrigger = next;
    if (!iconsChange) return;
    if (next === 'off') {
      this._closePopover();
      for (const [input, meta] of Array.from(this.overlays.entries())) this._removeOverlay(input, meta);
    } else {
      this.scanForForms();
    }
  }

  /** Cards or addresses switched on or off (missing means on). */
  _setSuggestKind(kind, value) {
    const on = value !== false;
    if (this._suggestKinds[kind] === on) return;
    this._suggestKinds[kind] = on;
    if (!on) {
      if (this.activePopoverContext?.fields?.formKind === kind) this._closePopover();
      for (const [input, meta] of Array.from(this.overlays.entries())) {
        if (meta.fields?.formKind === kind) this._removeOverlay(input, meta);
      }
    } else {
      for (const [input, fields] of this.detectedForms.entries()) {
        if (fields.formKind === kind) this._attachAutofillOverlay(fields, [input]);
      }
      this.scanForForms();
    }
  }

  /** Whether automatic suggestions (icons, inline menu) are on for this kind of form. */
  _suggestionsOnFor(formKind) {
    if (formKind === 'card' || formKind === 'identity') return this._suggestKinds?.[formKind] !== false;
    return true;
  }

  /** The detected fields `el` belongs to, or null if NexxPass doesn't handle it. */
  _inlineFieldsFor(el) {
    const meta = this.overlays.get(el);
    if (meta?.fields) return meta.fields;
    // Sign-up fields live only with their icon (on the new-password field).
    const all = [...this.detectedForms.values(), ...[...this.overlays.values()].map(m => m.fields).filter(Boolean)];
    // A field of an address or card form is that form's, even when a login
    // elsewhere on the page picked it as a possible username.
    for (const fields of all) {
      for (const key of ['identityInputs', 'cardInputs']) {
        if (fields[key] && Object.values(fields[key]).includes(el)) return fields;
      }
    }
    for (const fields of all) {
      for (const key of ['usernameInputs', 'passwordInputs', 'newPasswordInputs', 'otpInputs']) {
        if (fields[key]?.includes?.(el)) return fields;
      }
    }
    return null;
  }

  /**
   * Whether typing in `el` narrows the list: username, email and name-like
   * fields. Never a password, a one-time code or a card number / code.
   */
  _isTypeaheadField(el, fields) {
    if (el?.tagName !== 'INPUT') return false;
    const type = (el.getAttribute('type') || 'text').toLowerCase();
    if (!['text', 'email', 'tel', 'search', ''].includes(type)) return false;
    if (this._isOtpInput?.(el)) return false;
    const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
    if (/\b(cc-number|cc-csc|one-time-code|current-password|new-password)\b/.test(ac)) return false;
    const ci = fields?.cardInputs;
    if (ci && (el === ci.cardNumber || el === ci.cardCode)) return false;
    return true;
  }

  _onFieldClick(e) {
    if (!e.isTrusted || this._menuTrigger !== 'click' || this._isSitePaused()) return;
    const el = this._eventTargetDeep(e);
    if (el?.tagName !== 'INPUT' || this._isOwnUi(el)) return;
    if (this.activePopover && this.activePopoverContext?.anchor === el) return;
    if (el === this._suppressedAnchor) return;
    const fields = this._inlineFieldsFor(el);
    if (!fields || !this._suggestionsOnFor(fields.formKind)) return;
    // A password field with something in it is being typed, not filled. A
    // username or email field with text gets the suggestions that match it.
    if ((el.value || '').length > 0 && !this._isTypeaheadField(el, fields)) return;
    this._showAutofillMenu(fields, el, { auto: true });
  }

  _onFieldKeyDown(e) {
    if (!e.isTrusted) return;
    if (e.key === 'Tab' && !e.altKey && !e.ctrlKey && !e.metaKey) {
      this._lastTabNavAt = Date.now();
      return;
    }
    if (e.key !== 'ArrowDown' || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
    if (this._menuTrigger !== 'click' || this._isSitePaused() || this.activePopover) return;
    const el = this._eventTargetDeep(e);
    if (el?.tagName !== 'INPUT' || this._isOwnUi(el)) return;
    if ((el.getAttribute('type') || '').toLowerCase() === 'number') return; // its own arrow keys
    const fields = this._inlineFieldsFor(el);
    if (!fields) return;
    e.preventDefault();
    this._suppressedAnchor = null; // asked for it explicitly
    this._showAutofillMenu(fields, el);
  }

  /**
   * 1Password-style Tab navigation: when the user presses Tab to move into a
   * detected field, quietly open suggestions there (scripted .focus() never
   * sets _lastTabNavAt, so page-load focus stays silent).
   */
  _onFieldFocusIn(e) {
    if (this._menuTrigger !== 'click' || this._isSitePaused()) return;
    if (Date.now() - (this._lastTabNavAt || 0) > 200) return;
    const el = this._eventTargetDeep(e);
    if (el?.tagName !== 'INPUT' || this._isOwnUi(el)) return;
    if (this.activePopover && this.activePopoverContext?.anchor === el) return;
    if (el === this._suppressedAnchor) return;
    const fields = this._inlineFieldsFor(el);
    if (!fields || !this._suggestionsOnFor(fields.formKind)) return;
    if ((el.value || '').length > 0 && !this._isTypeaheadField(el, fields)) return;
    this._showAutofillMenu(fields, el, { auto: true });
  }

  /**
   * Typing in a field: narrow the open list, or open it once something
   * matches. In a field that isn't filtered (password…), close it.
   */
  _onFieldInput(e) {
    if (!e.isTrusted) return;
    const el = this._eventTargetDeep(e);
    if (el?.tagName !== 'INPUT' || this._isOwnUi(el)) return;
    const ctx = this.activePopoverContext;
    const open = Boolean(this.activePopover && ctx?.anchor === el);
    const fields = open ? ctx.fields : this._inlineFieldsFor(el);
    if (!fields) return;

    if (!this._isTypeaheadField(el, fields)) {
      if (open && ctx.auto) {
        this._closePopover();
        this._suppressedAnchor = el;
      }
      return;
    }
    if (open) {
      this._applyMenuFilter(el.value || '');
      return;
    }
    if (this._menuTrigger !== 'click' || this._isSitePaused() || this.activePopover || el === this._suppressedAnchor) return;
    if (!this._suggestionsOnFor(fields.formKind)) return;
    if (!(el.value || '').trim()) return; // emptied: a click or the down arrow brings the full list
    // A recent answer for this field with nothing matching: don't ask again.
    const last = this._lastMenuAnswer;
    if (last?.anchor === el && Date.now() - last.at < TYPEAHEAD_CACHE_MS &&
        !this._answerMatches(last.response, el.value)) return;
    clearTimeout(this._typeaheadTimer);
    this._typeaheadTimer = setTimeout(() => {
      if (this._getActiveElementDeep() !== el || this.activePopover) return;
      this._showAutofillMenu(fields, el, { auto: true });
    }, TYPEAHEAD_DELAY_MS);
  }

  /** Whether any suggestion in an earlier answer matches `typed`. */
  _answerMatches(response, typed) {
    const rows = [
      ...(Array.isArray(response?.credentials) ? response.credentials : []).map(c => this._filterValuesOf(c)),
      ...(Array.isArray(response?.emailSuggestions) ? response.emailSuggestions : []).map(s => [s.email, s.name])
    ];
    return rows.some(values => NexxPassSuggestFilter.bestMatch(values, typed).score !== NexxPassSuggestFilter.NONE);
  }

  /** What a suggestion is matched on: what the person sees and types. */
  _filterValuesOf(cred) {
    if (cred?.recordType === 'card') return [cred.title, cred.cardBrand];
    if (cred?.recordType === 'identity') {
      // First value = the row's bold line (name, else email), for the bold match.
      const { email, name } = this._identityLabels(cred);
      return [name || email, email, cred.title];
    }
    return [cred?.username, cred?.title];
  }

  /**
   * Narrows the open menu to the entries matching `query`, best first, with
   * the matching part in bold. Closes it when nothing matches or the field
   * holds exactly the only match.
   */
  _applyMenuFilter(query) {
    const popover = this.activePopover;
    if (!popover) return;
    const rows = [...popover.querySelectorAll('button')].filter(b => b._nexxpassFilter);
    if (!rows.length) return;
    const matches = NexxPassSuggestFilter.filter(rows, query, row => row._nexxpassFilter.values);
    const shown = new Set(matches.map(m => m.item));
    const only = matches.length === 1 ? matches[0].item : null;
    if (!matches.length || (only && NexxPassSuggestFilter.isExact(only._nexxpassFilter.values, query))) {
      this._closePopover();
      return;
    }
    for (const row of rows) {
      const visible = shown.has(row);
      const wrap = row._nexxpassRowWrap || row;
      // Never clear `style.display = ''`: rows use `all: initial; display: flex`,
      // so clearing `display` resets to `inline` and stacks flex children vertically.
      row.style.display = visible ? 'flex' : 'none';
      if (wrap !== row) wrap.style.display = visible ? 'flex' : 'none';
      if (!visible && row._nexxpassQuickTray) row._nexxpassQuickTray.style.display = 'none';
      if (!visible && row === this._menuHighlight) this._menuHighlight = null;
    }
    // Best first, in front of whatever follows the list ("Search vault").
    const firstNode = rows[0]._nexxpassRowWrap || rows[0];
    const parent = firstNode.parentNode;
    const after = popover._nexxpassAfterRows && popover._nexxpassAfterRows.parentNode === parent
      ? popover._nexxpassAfterRows : null;
    for (const m of matches) {
      const node = m.item._nexxpassRowWrap || m.item;
      if (node.parentNode === parent) parent.insertBefore(node, after);
      this._boldMatch(m.item, m.valueIndex === 0 ? query : '');
    }
    if (popover._nexxpassShownCount !== matches.length) {
      popover._nexxpassShownCount = matches.length;
      this._announce?.(nexxpassT('suggestionsCount', String(matches.length)));
    }
  }

  /** The typed part of the row's main line in bold (DOM nodes, no HTML). */
  _boldMatch(row, query) {
    const f = row._nexxpassFilter;
    const el = f?.primaryEl;
    if (!el) return;
    const text = f.primaryText;
    const at = query ? NexxPassSuggestFilter.locate(text, query) : null;
    el.textContent = '';
    if (!at || at.score === NexxPassSuggestFilter.NONE || !query.trim()) {
      el.textContent = text;
      return;
    }
    const len = Array.from(query.trim()).length;
    const chars = Array.from(text);
    const theme = this._getThemeTokens();
    const strong = document.createElement('span');
    strong.style.cssText = `all: unset; font-weight: 750; background: ${theme.accentSoft}; border-radius: 3px; padding: 0 1px;`;
    strong.textContent = chars.slice(at.start, at.start + len).join('');
    el.append(chars.slice(0, at.start).join(''), strong, chars.slice(at.start + len).join(''));
  }

  _onFieldFocusOut(e) {
    const el = this._eventTargetDeep(e);
    if (el && el === this._suppressedAnchor) this._suppressedAnchor = null;
  }

  /** Still worth opening when the answer arrives: the field kept focus and no other menu opened. */
  _autoMenuStillWanted(anchor) {
    if (this._menuTrigger !== 'click' || this._isSitePaused() || this.activePopover) return false;
    if (anchor === this._suppressedAnchor || !anchor?.isConnected) return false;
    return this._getActiveElementDeep() === anchor;
  }

  /** Whether an automatic menu would show the person anything useful. */
  _menuHasSuggestions(anchor, fields, response) {
    const credentials = Array.isArray(response?.credentials) ? response.credentials : [];
    const passkeys = Array.isArray(response?.passkeys) ? response.passkeys : [];
    const emails = Array.isArray(response?.emailSuggestions) ? response.emailSuggestions : [];
    const kind = fields.formKind || 'login';
    const typed = this._isTypeaheadField(anchor, fields) ? (anchor.value || '') : '';
    if (typed.trim()) return this._answerMatches(response, typed);
    if (emails.length > 0 || response?.emailAlias?.enabled) return true;
    // A pure sign-up form lists no logins (menu.js): they can't fill it.
    const listsLogins = kind !== 'signup' || (fields.passwordInputs?.length || 0) > 0;
    if (credentials.length > 0 && listsLogins) return true;
    if (passkeys.length > 0 && kind === 'login') return true;
    return this._offersGeneratedPassword(anchor, fields);
  }
});
