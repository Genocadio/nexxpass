/**
 * NexxPass content script: The NexxPass icon placed in detected fields: creation, positioning and
 * cleanup.
 */

nexxpassMixin(class FormDetectorOverlay {
  /**
   * Attach an autofill overlay near the form's input fields, including the Vault Locked red dot indicator
   */
  _attachAutofillOverlay(fields, customTargets = null) {
    // Suggestions set to "off" or site paused: no icons (right-click and the shortcut still work).
    if (this._menuTrigger === 'off' || this._isSitePaused?.()) return;
    // Cards or addresses switched off in the options: no icon for them.
    if (this._suggestionsOnFor && !this._suggestionsOnFor(fields.formKind)) return;
    const targets = customTargets || [];
    if (!customTargets) {
      if (fields.passwordInputs?.[0]) targets.push(fields.passwordInputs[0]);
      if (fields.usernameInputs?.[0]) targets.push(fields.usernameInputs[0]);
      if (fields.otpInputs?.[0]) targets.push(fields.otpInputs[0]);
    }

    const isLocked = this.vaultStatus !== 'unlocked';

    for (const input of targets) {
      if (!input || input._nexxpassOverlay) continue;
      if (!this._isInputVisible(input)) continue;

      const overlay = document.createElement('div');
      overlay.className = 'nexxpass-autofill-overlay';
      overlay.style.cssText = 'all: initial; position: absolute; z-index: 2147483647; pointer-events: auto;';

      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'nexxpass-autofill-button';
      const label = isLocked
        ? nexxpassT('iconLocked')
        : nexxpassT('iconLabel');
      button.title = label;
      button.setAttribute('aria-label', label);
      button.style.cssText = [
        'all: initial',
        'position: relative',
        'display: flex',
        'align-items: center',
        'justify-content: center',
        'width: 24px',
        'height: 24px',
        'padding: 0',
        'border: none',
        'border-radius: 6px',
        'background: transparent',
        'box-shadow: 0 1px 3px rgba(0, 0, 0, 0.22)',
        'cursor: pointer',
        'transition: transform 120ms ease, box-shadow 120ms ease, opacity 150ms ease'
      ].join('; ') + ';';

      const logo = document.createElement('img');
      // Field suggestion badge: white NexxPass mark on a black circle.
      logo.src = chrome.runtime.getURL('assets/icons/suggestion-icon.png');
      logo.alt = 'NexxPass';
      logo.draggable = false;
      logo.style.cssText = [
        'all: initial',
        'display: block',
        'width: 24px',
        'height: 24px',
        'border-radius: 6px',
        'object-fit: contain',
        'pointer-events: none',
        `opacity: ${isLocked ? '0.74' : '1'}`,
        'transition: opacity 150ms ease'
      ].join('; ') + ';';
      button.appendChild(logo);

      // Subtle red locked dot indicator on top-right corner
      const lockDot = document.createElement('span');
      lockDot.className = 'nexxpass-lock-dot';
      lockDot.style.cssText = [
        'all: initial',
        'position: absolute',
        'top: -1px',
        'right: -1px',
        'width: 7px',
        'height: 7px',
        'border-radius: 50%',
        'background: #DC2626',
        'border: 1.5px solid #FFFFFF',
        'box-shadow: 0 1px 2px rgba(0, 0, 0, 0.35)',
        'pointer-events: none',
        `display: ${isLocked ? 'block' : 'none'}`
      ].join('; ') + ';';
      button.appendChild(lockDot);

      overlay.appendChild(button);

      button.addEventListener('mouseenter', () => {
        button.style.transform = 'scale(1.08)';
        button.style.boxShadow = '0 3px 10px rgba(0, 0, 0, 0.45)';
      });
      button.addEventListener('mouseleave', () => {
        button.style.transform = 'scale(1)';
        button.style.boxShadow = '0 2px 6px rgba(0, 0, 0, 0.32)';
      });

      this._onTrustedClick(button, (e) => {
        e.preventDefault();
        e.stopPropagation();
        this._showAutofillMenu(fields, input);
      });

      this._uiRoot().appendChild(overlay);
      input._nexxpassOverlay = overlay;
      this.overlays.set(input, { overlay, button, logo, lockDot, fields });
      this._positionOverlay(input, overlay);
    }
  }

  _removeOverlay(input, meta) {
    meta.overlay.remove();
    this.overlays.delete(input);
    if (input._nexxpassOverlay === meta.overlay) {
      delete input._nexxpassOverlay;
    }
  }

  _cleanupStaleOverlays() {
    for (const [input, meta] of this.overlays.entries()) {
      const fields = meta.fields;
      const form = input.form || this._closestDeep(input, 'form');
      const isAccountCreationForm = this._isAccountCreationForm(form);
      let eligible = input.isConnected && this._isInputVisible(input);

      if (eligible && fields.formKind === 'login') {
        eligible = fields.passwordInputs?.includes(input)
          ? this._isLoginPasswordCandidate(input, isAccountCreationForm)
          : fields.usernameInputs?.includes(input) &&
            this._isUsernameCandidate(input, {
              hasPasswordField: Boolean(fields.passwordInputs?.length),
              loginContext: this._hasLoginFormContext(form),
              isAccountCreationForm
            });
      } else if (eligible && fields.formKind === 'totp') {
        eligible = this._isOtpInput(input);
      } else if (eligible && fields.formKind === 'card') {
        eligible = this._isCardInput(input);
      } else if (eligible && fields.formKind === 'identity') {
        eligible = Object.values(fields.identityInputs || {}).includes(input);
      }

      if (!eligible) {
        this._removeOverlay(input, meta);
        if (this.detectedForms.get(input) === fields) {
          this.detectedForms.delete(input);
        }
      }
    }
    for (const [key] of this.detectedForms.entries()) {
      if (!key?.isConnected) this.detectedForms.delete(key);
    }
    if (this.activePopover && this.activePopoverContext) {
      const anchor = this.activePopoverContext.anchor;
      if (!anchor || !anchor.isConnected || !this._isInputVisible(anchor)) {
        this._closePopover();
      }
    }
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
      for (const [input, meta] of this.overlays.entries()) {
        if (!input.isConnected) {
          this._removeOverlay(input, meta);
          continue;
        }
        this._positionOverlay(input, meta.overlay);
      }
      if (this.activePopover && this.activePopoverContext) {
        const anchor = this.activePopoverContext.anchor;
        if (!anchor || !anchor.isConnected || !this._isInputVisible(anchor)) {
          this._closePopover();
          return;
        }
        const rect = anchor.getBoundingClientRect();
        if (rect.bottom < 0 || rect.top > window.innerHeight) {
          this._closePopover();
        } else {
          this._clearFillPreview?.();
          this._positionPopover?.(this.activePopover, anchor);
        }
      }
    });
  }
});
