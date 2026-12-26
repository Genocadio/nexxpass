/**
 * NexxPass content script: NexxPass's in-page UI root and the rules for acting on it: one closed
 * shadow root for every icon, menu and banner; only real user clicks count;
 * menus and banners ignore clicks while new or covered (clickjacking guard).
 */

// Clicks on a menu or banner this soon after it appears are ignored (bait-and-switch guard).
const UI_EARLY_CLICK_MS = 350;
// IntersectionObserver v2 reports whether an element is really visible (not covered or faded).
// It counts backdrop-filter as an effect, so NexxPass's UI uses opaque surfaces instead of blur.
const UI_VISIBILITY_V2 = typeof IntersectionObserverEntry !== 'undefined' &&
  'isVisible' in IntersectionObserverEntry.prototype;

nexxpassMixin(class FormDetectorTrustedUi {
  /**
   * NexxPass's in-page UI (field icons, menu, banners) lives in one closed
   * shadow root, so page scripts can neither read entry names out of it nor
   * restyle or script it. Events from inside it reach page-level listeners
   * retargeted to the host element.
   */
  _uiRoot() {
    if (!this._uiHost) {
      const host = document.createElement('nexxpass-ui');
      // !important inline: page stylesheets can't hide, fade or move it.
      for (const [prop, value] of [
        ['all', 'initial'], ['display', 'block'], ['position', 'absolute'], ['top', '0'], ['left', '0'],
        ['width', '0'], ['height', '0'], ['overflow', 'visible'], ['z-index', '2147483647'],
        ['opacity', '1'], ['visibility', 'visible'], ['pointer-events', 'auto'], ['transform', 'none'],
        ['filter', 'none'], ['clip-path', 'none']
      ]) {
        host.style.setProperty(prop, value, 'important');
      }
      this._uiShadow = host.attachShadow({ mode: 'closed' });
      // Lists still scroll (wheel, trackpad, keys); the bar is never drawn.
      const style = document.createElement('style');
      style.textContent = '*{scrollbar-width:none}*::-webkit-scrollbar{display:none;width:0;height:0}';
      this._uiShadow.appendChild(style);
      this._uiHost = host;
    }
    if (!this._uiHost.isConnected) {
      (document.documentElement || document.body).appendChild(this._uiHost);
    }
    return this._uiShadow;
  }

  _isOwnUi(target) {
    if (!target) return false;
    if (this._uiHost && (target === this._uiHost || this._uiShadow?.contains(target))) return true;
    return Boolean(this._closestDeep(target, '.nexxpass-save-banner, .nexxpass-autofill-popover, .nexxpass-autofill-overlay'));
  }

  /**
   * Click handler for NexxPass's own controls. Only a real user click (or
   * keyboard activation) counts: page scripts calling .click() or
   * dispatching synthetic events cannot fill, save or approve anything.
   */
  _onTrustedClick(el, handler) {
    el._nexxpassActivate = handler; // keyboard activation from the menu
    el.addEventListener('click', (e) => {
      if (!e.isTrusted || !this._uiClickVouched(el)) {
        e.preventDefault();
        e.stopImmediatePropagation();
        return;
      }
      return handler(e);
    });
  }

  /**
   * Adds a menu or banner to the UI root with a clickjacking guard (Bramble's
   * visibility vouch): clicks in its first moments are ignored, so a page
   * can't open it under a click the user aimed at something else, and where
   * the browser can tell (IntersectionObserver v2, Chromium), clicks are
   * ignored while something covers or fades it.
   */
  _mountGuarded(el) {
    el.dataset.nexxpassGuard = '1';
    el._nexxpassShownAt = performance.now();
    this._applyAccessibility(el);
    this._uiRoot().appendChild(el);
    if (UI_VISIBILITY_V2) {
      el._nexxpassVisible = false;
      try {
        const io = new IntersectionObserver((entries) => {
          for (const entry of entries) entry.target._nexxpassVisible = entry.isVisible;
        }, { threshold: [1.0], trackVisibility: true, delay: 100 });
        io.observe(el);
        el._nexxpassObserver = io;
      } catch (_) {
        el._nexxpassVisible = true;
      }
    }
    return el;
  }

  /**
   * Screen-reader semantics for a menu or prompt: a menu of entries is a
   * listbox of options (Bitwarden's inline menu), anything else is a dialog
   * named by its heading. Either is announced when it appears, since it shows
   * up without taking focus.
   */
  _applyAccessibility(el) {
    const heading = el.querySelector('[data-nexxpass-heading]');
    const options = [...el.querySelectorAll('button')].filter(
      b => b._nexxpassActivate && !b._nexxpassAccessory
    );
    const isMenu = el.classList.contains('nexxpass-autofill-popover');
    if (isMenu && !heading && options.length) {
      el.setAttribute('role', 'listbox');
      el.setAttribute('aria-label', nexxpassT('menuLabel'));
      options.forEach((option, i) => {
        if (!option.id) option.id = `nexxpass-option-${Date.now().toString(36)}-${i}`;
        option.setAttribute('role', 'option');
        option.setAttribute('aria-selected', 'false');
        option.tabIndex = -1;
      });
      this._announce(nexxpassT('menuAnnouncement', String(options.length)));
      return;
    }
    el.setAttribute('role', 'dialog');
    if (heading) {
      if (!heading.id) heading.id = `nexxpass-heading-${Date.now().toString(36)}`;
      el.setAttribute('aria-labelledby', heading.id);
      this._announce(heading.textContent || '');
    } else {
      el.setAttribute('aria-label', nexxpassT('extName'));
    }
  }

  /** Reads `text` out through a polite live region inside the UI root. */
  _announce(text) {
    if (!text) return;
    let region = this._liveRegion;
    if (!region || !region.isConnected) {
      region = document.createElement('div');
      region.setAttribute('aria-live', 'polite');
      region.setAttribute('role', 'status');
      region.style.cssText =
        'all: initial; position: fixed; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap;';
      this._uiRoot().appendChild(region);
      this._liveRegion = region;
    }
    region.textContent = '';
    // A change after a tick is what makes screen readers speak it.
    setTimeout(() => { region.textContent = text; }, 50);
  }

  _uiClickVouched(el) {
    const guard = el.closest?.('[data-nexxpass-guard]');
    if (!guard) return true;
    if (performance.now() - (guard._nexxpassShownAt || 0) < UI_EARLY_CLICK_MS) return false;
    if (UI_VISIBILITY_V2 && guard._nexxpassVisible === false) {
      console.warn('[NexxPass] Ignored a click: the NexxPass prompt was covered or faded.');
      return false;
    }
    return true;
  }

  /** Records the last real user action, so capture can tell user submits from scripted ones. */
  _noteTrustedInteraction(e) {
    if (e?.isTrusted) this._lastTrustedInteractionAt = Date.now();
  }

  _hadRecentTrustedInteraction(windowMs = 10000) {
    return Date.now() - (this._lastTrustedInteractionAt || 0) <= windowMs;
  }
});
