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

// The content script is split by feature. This file holds the FormDetector
// class (state, lifecycle, messaging, DOM helpers, rescans); each feature file
// adds its methods with nexxpassMixin(). Load order is set in manifest.json:
//   core.js, trusted-ui.js, detection.js, overlay.js, menu.js, fill.js,
//   capture.js, save-banner.js, passkeys.js, main.js (starts it).

// DOM-driven rescans are coalesced and run when idle, at most this late.
const RESCAN_IDLE_TIMEOUT_MS = 250;
// Where requestIdleCallback is missing (Safari), a short coalescing delay.
const RESCAN_FALLBACK_DELAY_MS = 60;

const OBSERVED_FORM_ATTRIBUTES = [
  'action', 'autocomplete', 'aria-label', 'class', 'disabled', 'hidden', 'id',
  'name', 'placeholder', 'readonly', 'style', 'type'
];

/**
 * UI text in the browser's language, from _locales/<lang>/messages.json.
 * `subs` fill the message's placeholders in order. A missing message shows
 * its key, and test/locales.test.js fails on any key the code uses that a
 * locale lacks.
 */
function nexxpassT(key, ...subs) {
  try {
    const text = chrome.i18n?.getMessage(key, subs.map(String));
    if (text) return text;
  } catch (_) {
    // extension context gone: fall through
  }
  return key;
}
globalThis.nexxpassT = nexxpassT;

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
    this._lastUrl = window.location.href;
    this._lastHost = window.location.hostname;
    this._bannerToken = 0;
    this._bannerDismissTimer = null;
    this._captureSeq = 0;
    this._pendingTotpSecret = null;
    this._lastPromptSignature = '';
    this._lastPromptAt = 0;
    this._boundReposition = () => this._scheduleReposition();
    this._boundWindowFocus = () => this._refreshVaultStatus();
    this._boundOutsideClick = (e) => {
      const target = this._eventTargetDeep(e);
      if (
        this.activePopover &&
        !this.activePopover.contains(target) &&
        !this._isOwnUi(target) &&
        // A click in the menu's own field keeps it open (see inline-menu.js).
        target !== this.activePopoverContext?.anchor
      ) {
        this._closePopover();
      }
    };
    this._boundKeyDown = (e) => {
      if (e.key === 'Escape') {
        if (this._activePasskeyDismiss) {
          this._activePasskeyDismiss();
          return;
        }
        const anchor = this.activePopoverContext?.anchor;
        const menuHadFocus = Boolean(this.activePopover && this._uiShadow?.activeElement);
        // Dismissed: no automatic menu on this field until it loses focus.
        if (this.activePopover && anchor) this._suppressedAnchor = anchor;
        this._closePopover();
        if (menuHadFocus) anchor?.focus?.({ preventScroll: true });
        return;
      }
      this._onMenuKey(e);
    };
    this._boundVisibility = () => {
      if (document.hidden) {
        this._closePopover();
      } else if (this._rescanWhenVisible) {
        this._rescanWhenVisible = false;
        this._scheduleRescan({ rescan: true });
      }
    };
    this._boundFocusIn = (e) => {
      if (!this.activePopover || !this.activePopoverContext) return;
      const target = this._eventTargetDeep(e);
      if (!target) return;
      if (this.activePopover.contains(target)) return;
      if (this._isOwnUi(target)) return;
      if (target === this.activePopoverContext.anchor) return;
      if (this._containsDeep(this.activePopoverContext.anchor, target)) return;
      this._closePopover();
    };
    this._boundPopState = () => this._onUrlChange();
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
    this._installManualFallback();
    this._installInlineMenu();

    // Initial scan on page load
    this.scanForForms();
    this._scheduleTotpSetupScan();

    // Monitor for dynamically added forms (SPAs)
    this._setupMutationObserver();

    // Keep overlays aligned with inputs on scroll/resize
    window.addEventListener('scroll', this._boundReposition, { capture: true, passive: true });
    window.addEventListener('resize', this._boundReposition, { passive: true });
    window.addEventListener('focus', this._boundWindowFocus, { passive: true });
    window.addEventListener('keydown', this._boundKeyDown, true);
    window.addEventListener('popstate', this._boundPopState);
    window.addEventListener('hashchange', this._boundPopState);
    document.addEventListener('visibilitychange', this._boundVisibility);
    document.addEventListener('focusin', this._boundFocusIn, true);
    document.addEventListener('click', this._boundOutsideClick, true);
    // A submit only counts right after a real click or key press. Its own
    // isTrusted says nothing: the browser marks a script's requestSubmit() as
    // trusted too, and many sites submit from script after the user's click.
    this._boundTrustedInteraction = (e) => this._noteTrustedInteraction(e);
    document.addEventListener('pointerdown', this._boundTrustedInteraction, true);
    document.addEventListener('keydown', this._boundTrustedInteraction, true);
    // Which password values a person typed (or pasted): capture saves only
    // those and the ones NexxPass filled, never a value the page set itself.
    this._boundTrustedInput = (e) => {
      if (!e.isTrusted) return;
      const el = this._eventTargetDeep(e);
      if (el?.tagName === 'INPUT') el._nexxpassUserTyped = true;
    };
    document.addEventListener('input', this._boundTrustedInput, true);
    document.addEventListener('paste', this._boundTrustedInput, true);
    this._boundEnterSubmit = (e) => {
      if (e.isTrusted && e.key === 'Enter') this._onEnterKeySubmit?.(e);
    };
    document.addEventListener('keydown', this._boundEnterSubmit, true);
    document.addEventListener('submit', (e) => {
      if (this._hadRecentTrustedInteraction()) this._onFormSubmit(e.target);
    }, true);
    document.addEventListener('click', (e) => {
      if (e.isTrusted) this._onPotentialSubmitClick(e);
    }, true);
    window.addEventListener('message', (e) => this._onWebAuthnMessage(e));
    // Ask webauthn-hook.js (document_start) to replay any early conditional UI init.
    window.postMessage({ source: 'nexxpass-webauthn-ready' }, '*');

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
        this._showHandedOverSave(resp.pendingSave);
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
          ? nexxpassT('iconLocked')
          : nexxpassT('iconLabel');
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
          message: nexxpassT('extensionReloaded')
        }
      };
    }
    try {
      const resp = await chrome.runtime.sendMessage(message);
      return resp || {
        success: false,
        error: { message: nexxpassT('openDesktopApp') }
      };
    } catch (err) {
      const msg = err?.message || '';
      const invalidated = msg.includes('Extension context invalidated') || !chrome.runtime?.id;
      return {
        success: false,
        error: {
          code: invalidated ? 'CONTEXT_INVALIDATED' : 'RUNTIME_ERROR',
          message: invalidated
            ? nexxpassT('extensionReloaded')
            : (msg || nexxpassT('reconnecting'))
        }
      };
    }
  }

  _onUrlChange() {
    const url = window.location.href;
    if (url === this._lastUrl) return;
    this._lastUrl = url;
    this._closePopover();
    this._closeFillFeedback?.();
    const hostChanged = window.location.hostname !== this._lastHost;
    this._lastHost = window.location.hostname;
    if (hostChanged) {
      this._closeSaveBanner();
      this._lastFilled = null;
      if (chrome.runtime?.id) {
        chrome.runtime.sendMessage({ type: 'clearPendingSave' }).catch(() => {});
      }
    }
    this.dismissedTotpSecrets.clear();
    this._closePasskeyBanner?.();
    this._cleanupStaleOverlays();
    this.scanForForms();
    this._scheduleTotpSetupScan();
  }

  /**
   * Handle messages from popup or background
   */
  async _handleMessage(request, sendResponse) {
    switch (request.type) {
      case 'manualAction':
        // Context menu or keyboard shortcut (see manual.js)
        sendResponse({ handled: await this._onManualAction(request.action) });
        break;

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

      case 'fillCardFrame': {
        const count = this._fillCardFrame?.(request.card) || 0;
        sendResponse({ success: count > 0, filled: count });
        break;
      }

      case 'clearClipboard': {
        this._clearCopiedSecretIfMatch?.(null);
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
  /**
   * Coalesce DOM-driven rescans. Single-page apps can emit hundreds of
   * mutation batches per second; scanning synchronously on each one walks the
   * whole (shadow) DOM every time. Batches that arrive while a scan is pending
   * fold into it, and the scan runs when the main thread is idle (bounded by
   * a short timeout so a new login form still gets its icon promptly).
   */
  _scheduleRescan({ rescan = true, cleanup = false } = {}) {
    this._pendingRescan = this._pendingRescan || rescan;
    this._pendingCleanup = this._pendingCleanup || cleanup;
    if (this._rescanHandle != null) return;
    const run = () => {
      this._rescanHandle = null;
      const doRescan = this._pendingRescan;
      const doCleanup = this._pendingCleanup;
      if (doRescan && typeof document !== 'undefined' && document.hidden) {
        // Background tab: nobody can use an icon there. Scan once it's shown.
        this._rescanWhenVisible = true;
        return;
      }
      this._pendingRescan = false;
      this._pendingCleanup = false;
      if (doCleanup) this._cleanupStaleOverlays();
      if (doRescan) {
        this.scanForForms();
        this._scheduleTotpSetupScan();
      }
    };
    if (typeof window.requestIdleCallback === 'function') {
      this._rescanHandle = { idle: window.requestIdleCallback(run, { timeout: RESCAN_IDLE_TIMEOUT_MS }) };
    } else {
      this._rescanHandle = { timer: setTimeout(run, RESCAN_FALLBACK_DELAY_MS) };
    }
  }

  _cancelScheduledRescan() {
    const handle = this._rescanHandle;
    if (!handle) return;
    if (handle.idle != null && typeof window.cancelIdleCallback === 'function') {
      window.cancelIdleCallback(handle.idle);
    }
    if (handle.timer != null) clearTimeout(handle.timer);
    this._rescanHandle = null;
    this._pendingRescan = false;
    this._pendingCleanup = false;
  }

  _setupMutationObserver() {
    this.mutationObserver = new MutationObserver((mutations) => {
      if (window.location.href !== this._lastUrl) {
        this._onUrlChange();
        return;
      }
      let shouldRescan = false;
      let needsCleanup = false;

      for (const mutation of mutations) {
        // Both outcomes already decided: the rest of the batch adds nothing.
        if (shouldRescan && needsCleanup) break;

        if (mutation.type === 'attributes') {
          if (shouldRescan) continue;
          const target = mutation.target;
          if (target.matches?.('input, form') ||
              target.querySelector?.('input, form') ||
              Array.from(this.overlays.keys()).some(
                input => this._containsDeep(target, input)
              )) {
            needsCleanup = true;
            shouldRescan = true;
          }
          continue;
        }

        if (mutation.type === 'childList') {
          if (mutation.removedNodes.length > 0) {
            needsCleanup = true;
            if (!shouldRescan) {
              for (const node of mutation.removedNodes) {
                if (node.nodeType === 1 &&
                    (node.matches?.('form, input') ||
                     node.querySelector?.('form, input'))) {
                  shouldRescan = true;
                  break;
                }
              }
            }
          }
          for (const node of mutation.addedNodes) {
            if (node.nodeType !== 1) continue;
            if (node.shadowRoot) {
              this._observeShadowRoot(node.shadowRoot);
              shouldRescan = true;
            }
            if (shouldRescan) continue;
            if (node.matches?.('form, input, a[href^="otpauth://"], img, canvas, code') ||
                node.querySelector?.('form, input, a[href^="otpauth://"], canvas, code') ||
                node.tagName?.includes('-')) {
              // A custom element may host inputs in its shadow subtree.
              shouldRescan = true;
            }
          }
        }
      }

      if (shouldRescan || needsCleanup) {
        this._scheduleRescan({ rescan: shouldRescan, cleanup: needsCleanup });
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
    this._cancelScheduledRescan();
    if (this.intersectionObserver) {
      this.intersectionObserver.disconnect();
    }
    clearTimeout(this._totpScanTimer);
    window.removeEventListener('scroll', this._boundReposition, { capture: true });
    window.removeEventListener('resize', this._boundReposition);
    window.removeEventListener('focus', this._boundWindowFocus);
    window.removeEventListener('keydown', this._boundKeyDown, true);
    document.removeEventListener('contextmenu', this._boundContextMenu, true);
    this._removeInlineMenuListeners();
    window.removeEventListener('popstate', this._boundPopState);
    window.removeEventListener('hashchange', this._boundPopState);
    document.removeEventListener('visibilitychange', this._boundVisibility);
    document.removeEventListener('focusin', this._boundFocusIn, true);
    document.removeEventListener('click', this._boundOutsideClick, true);
    clearTimeout(this._bannerDismissTimer);
    clearTimeout(this._clipboardClearTimer);
    this._closePopover();
    this._closeFillFeedback?.();
    this._uiShadow?.querySelectorAll('.nexxpass-autofill-overlay').forEach(el => el.remove());
    this._uiHost?.remove();
    document.removeEventListener('pointerdown', this._boundTrustedInteraction, true);
    document.removeEventListener('keydown', this._boundTrustedInteraction, true);
    document.removeEventListener('input', this._boundTrustedInput, true);
    document.removeEventListener('paste', this._boundTrustedInput, true);
    document.removeEventListener('keydown', this._boundEnterSubmit, true);
    this.overlays.clear();
  }
}

/**
 * Adds a feature file's methods to FormDetector. A name defined twice is a
 * bug, so it fails loudly instead of one file silently replacing another.
 */
function nexxpassMixin(featureClass) {
  for (const name of Object.getOwnPropertyNames(featureClass.prototype)) {
    if (name === 'constructor') continue;
    if (Object.prototype.hasOwnProperty.call(FormDetector.prototype, name)) {
      throw new Error(`NexxPass: ${name} is defined twice`);
    }
    Object.defineProperty(
      FormDetector.prototype,
      name,
      Object.getOwnPropertyDescriptor(featureClass.prototype, name)
    );
  }
}

// Content scripts share one global object; these are what the other files use.
globalThis.FormDetector = FormDetector;
globalThis.nexxpassMixin = nexxpassMixin;
