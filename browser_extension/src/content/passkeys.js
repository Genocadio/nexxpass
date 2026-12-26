/**
 * NexxPass content script: Passkeys: WebAuthn requests relayed from webauthn-hook.js and the prompts
 * for creating and using a passkey.
 */

nexxpassMixin(class FormDetectorPasskeys {
  _closePasskeyBanner() {
    this._activePasskeyDismiss = null;
    this._uiShadow?.querySelectorAll('.nexxpass-save-banner[data-nexxpass-kind="passkey"]').forEach((el) => {
      el._nexxpassObserver?.disconnect();
      el.remove();
    });
  }

  /**
   * Ensures assertion/creation requestJson includes a valid rpId (needed by
   * Rust's FIDO2 parser when sites omit the optional WebAuthn rpId field or
   * match a parent-domain passkey).
   */
  _passkeyRequestJsonFor(requestJson, preferredRpId) {
    if (!requestJson) return requestJson;
    try {
      const parsed = typeof requestJson === 'string' ? JSON.parse(requestJson) : requestJson;
      if (!parsed || typeof parsed !== 'object') return requestJson;
      const pk = parsed.publicKey && typeof parsed.publicKey === 'object' ? parsed.publicKey : parsed;
      const host = (window.location.hostname || '').toLowerCase().replace(/\.+$/, '');
      const cleanPref = String(preferredRpId || '').trim().toLowerCase().replace(/\.+$/, '');
      const prefAllowed = cleanPref && (host === cleanPref || host.endsWith('.' + cleanPref));
      if (!pk.rpId && (prefAllowed || host)) {
        pk.rpId = prefAllowed ? cleanPref : host;
      } else if (prefAllowed && pk.rpId && pk.rpId.toLowerCase() !== cleanPref && host.endsWith('.' + cleanPref)) {
        // Parent-domain passkey picked when site omitted rpId (or used subdomain)
        pk.rpId = cleanPref;
      }
      return JSON.stringify(parsed);
    } catch (_) {
      return requestJson;
    }
  }

  /** Filters discovered passkeys against allowCredentials when the RP specifies a list. */
  _filterAllowedPasskeys(passkeys, options) {
    const allow = Array.isArray(options?.allowCredentials) ? options.allowCredentials : [];
    if (allow.length === 0) return passkeys;
    const allowedIds = new Set(
      allow
        .map((c) => (typeof c?.id === 'string' ? c.id.replace(/=+$/, '') : ''))
        .filter(Boolean)
    );
    if (allowedIds.size === 0) return passkeys;
    return passkeys.filter((pk) => allowedIds.has(String(pk?.credentialId || '').replace(/=+$/, '')));
  }

  async _onWebAuthnMessage(event) {
    if (event.source !== window) return;
    const msg = event.data;
    if (!msg) return;

    const currentOrigin = window.location.origin;
    const currentHost = (window.location.hostname || '').toLowerCase();
    const isSecureOrigin =
      window.location.protocol === 'https:' ||
      currentHost === 'localhost' ||
      currentHost === '127.0.0.1';

    if (msg.source === 'nexxpass-webauthn-conditional-init') {
      if (!isSecureOrigin) return;
      this.conditionalWebAuthn = {
        ...msg,
        origin: currentOrigin
      };
      return;
    }

    if (msg.source !== 'nexxpass-webauthn-req') return;

    let replied = false;
    const reply = (payload) => {
      if (replied) return;
      replied = true;
      window.postMessage({
        source: 'nexxpass-webauthn-resp',
        id: msg.id,
        ...payload
      }, '*');
    };

    if (!chrome.runtime?.id || !isSecureOrigin || !currentHost) {
      reply({ fallbackToNative: true });
      return;
    }

    const effectiveRpId = String(msg.rpId || currentHost).trim().toLowerCase();
    const rpIdMatchesHost =
      currentHost === effectiveRpId || currentHost.endsWith('.' + effectiveRpId);
    if (!effectiveRpId || !rpIdMatchesHost) {
      reply({ fallbackToNative: true });
      return;
    }

    const safeMsg = {
      ...msg,
      origin: currentOrigin,
      rpId: effectiveRpId
    };

    if (safeMsg.kind === 'create') {
      const targetResp = await this._safeSendMessage({
        type: 'getPasskeyAttachTargets',
        rpId: safeMsg.rpId
      });
      const attachTargets =
        targetResp?.success && Array.isArray(targetResp.logins) ? targetResp.logins : [];
      this._renderPasskeyCreatePrompt(safeMsg, reply, attachTargets);
      return;
    }

    if (safeMsg.kind === 'get') {
      const resp = await this._safeSendMessage({
        type: 'discoverPasskeys',
        rpId: safeMsg.rpId,
        includeParentDomains: true,
        promptUnlock: false
      });

      if (!resp?.success) {
        if (resp?.error?.code === 'VAULT_LOCKED') {
          this._setVaultStatus('locked');
          this._renderPasskeyGetPrompt(safeMsg, [], true, reply);
        } else {
          reply({ fallbackToNative: true });
        }
        return;
      }

      this._setVaultStatus('unlocked');
      const discovered = resp.data?.passkeys || [];
      const passkeys = this._filterAllowedPasskeys(discovered, safeMsg.options);
      if (passkeys.length === 0) {
        reply({ fallbackToNative: true });
        return;
      }

      this._renderPasskeyGetPrompt(safeMsg, passkeys, false, reply);
    }
  }

  _buildPasskeyPromptCard(theme) {
    const banner = document.createElement('div');
    banner.className = 'nexxpass-save-banner';
    banner.dataset.nexxpassKind = 'passkey';
    banner.style.cssText = [
      'all: initial',
      'position: fixed',
      'top: 16px',
      'right: 16px',
      'width: 320px',
      `background: ${theme.surface}`,
      `color: ${theme.text}`,
      `border: 1px solid ${theme.border}`,
      'border-radius: 12px',
      `box-shadow: ${theme.shadow}`,
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", sans-serif',
      'font-size: 13px',
      'padding: 16px',
      'display: flex',
      'flex-direction: column',
      'gap: 10px',
      'z-index: 2147483647'
    ].join('; ') + ';';
    return banner;
  }

  _renderPasskeyCreatePrompt(msg, reply, attachTargets = []) {
    this._closePasskeyBanner();
    this._closeSaveBanner();
    const theme = this._getThemeTokens();
    const userLabel = msg.options?.user?.displayName || msg.options?.user?.name || msg.rpId;

    const banner = this._buildPasskeyPromptCard(theme);
    const dismissToNative = () => {
      this._closePasskeyBanner();
      reply({ fallbackToNative: true });
    };
    this._activePasskeyDismiss = dismissToNative;

    const title = document.createElement('div');
    title.style.cssText = `display: flex; align-items: center; gap: 10px; font-size: 14px; font-weight: 650; letter-spacing: -0.2px; color: ${theme.text};`;
    title.appendChild(this._buildCircleAvatar(null, 'login'));
    const headerCol = document.createElement('div');
    headerCol.style.cssText = 'display: flex; flex-direction: column; gap: 2px; min-width: 0; flex: 1;';
    const heading = document.createElement('span');
    heading.dataset.nexxpassHeading = '1';
    heading.textContent = nexxpassT('savePasskeyFor', msg.rpId);
    const sub = document.createElement('span');
    sub.style.cssText = `font-size: 11.5px; font-weight: 400; color: ${theme.muted}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
    sub.textContent = nexxpassT('accountLabel', userLabel);
    headerCol.append(heading, sub);
    title.appendChild(headerCol);

    // Optional existing-login picker: attach passkey to an existing login or save standalone
    let attachSelect = null;
    let attachWrap = null;
    if (Array.isArray(attachTargets) && attachTargets.length > 0) {
      attachWrap = document.createElement('div');
      attachWrap.style.cssText = 'display: flex; flex-direction: column; gap: 4px;';

      const attachLabel = document.createElement('label');
      attachLabel.style.cssText = `font-size: 11px; font-weight: 550; color: ${theme.muted};`;
      attachLabel.textContent = nexxpassT('passkeyAttachDestination');

      attachSelect = document.createElement('select');
      attachSelect.dataset.nexxpassPasskeyAttach = '1';
      attachSelect.setAttribute('aria-label', nexxpassT('passkeyAttachDestination'));
      attachSelect.style.cssText = `width: 100%; box-sizing: border-box; padding: 7px 10px; border-radius: 8px; border: 1px solid ${theme.border}; background: ${theme.card}; color: ${theme.text}; font-family: inherit; font-size: 12px; font-weight: 500; outline: none;`;

      const incomingName = String(msg.options?.user?.name || '').trim().toLowerCase();
      let preferredId = '';
      for (const login of attachTargets) {
        const opt = document.createElement('option');
        opt.value = login.id;
        const label = login.username
          ? (login.title && login.title.toLowerCase() !== login.username.toLowerCase()
            ? `${login.username} (${login.title})`
            : login.username)
          : login.title;
        opt.textContent = nexxpassT('attachPasskeyToLogin', label);
        attachSelect.appendChild(opt);
        if (!preferredId && incomingName && String(login.username || '').trim().toLowerCase() === incomingName) {
          preferredId = login.id;
        }
      }
      const newOpt = document.createElement('option');
      newOpt.value = '';
      newOpt.textContent = nexxpassT('saveAsNewPasskey');
      attachSelect.appendChild(newOpt);
      attachSelect.value = preferredId || attachTargets[0].id;

      attachWrap.append(attachLabel, attachSelect);
    }

    const statusLine = document.createElement('div');
    statusLine.style.cssText = `display: none; font-size: 11.5px; color: ${theme.red}; line-height: 1.35;`;

    const actions = document.createElement('div');
    actions.style.cssText = 'display: flex; gap: 8px;';

    const primaryLabelFor = () =>
      attachSelect?.value ? nexxpassT('attachPasskey') : nexxpassT('saveInNexxPass');

    const saveBtn = document.createElement('button');
    saveBtn.type = 'button';
    saveBtn.textContent = primaryLabelFor();
    saveBtn.style.cssText = `all: initial; flex: 1; cursor: pointer; padding: 8px 14px; border-radius: 8px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-family: inherit; font-size: 12.5px; font-weight: 600; text-align: center;`;
    attachSelect?.addEventListener('change', () => {
      saveBtn.textContent = primaryLabelFor();
    });

    const nativeBtn = document.createElement('button');
    nativeBtn.type = 'button';
    nativeBtn.textContent = nexxpassT('useBrowser');
    nativeBtn.style.cssText = `all: initial; cursor: pointer; padding: 8px 12px; border-radius: 8px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.secondaryText}; font-family: inherit; font-size: 12.5px; font-weight: 550; text-align: center;`;
    nativeBtn.addEventListener('mouseenter', () => { nativeBtn.style.background = theme.cardHover; });
    nativeBtn.addEventListener('mouseleave', () => { nativeBtn.style.background = theme.secondaryBg; });
    this._onTrustedClick(nativeBtn, dismissToNative);

    let busy = false;
    this._onTrustedClick(saveBtn, async () => {
      if (busy) return;
      busy = true;
      saveBtn.textContent = nexxpassT('saving');
      saveBtn.style.opacity = '0.72';
      statusLine.style.display = 'none';
      const reqJson = this._passkeyRequestJsonFor(msg.requestJson, msg.rpId);
      const selectedRecordUuid = attachSelect?.value || '';
      const payload = {
        type: 'registerPasskey',
        origin: msg.origin,
        requestJson: reqJson
      };
      if (selectedRecordUuid) payload.recordUuid = selectedRecordUuid;
      const resp = await this._safeSendMessage(payload);
      if (resp?.success && resp.data?.registrationResponseJson) {
        this._setVaultStatus('unlocked');
        this._closePasskeyBanner();
        reply({ handled: true, credentialJson: resp.data.registrationResponseJson });
        return;
      }
      busy = false;
      saveBtn.style.opacity = '1';
      saveBtn.textContent = primaryLabelFor();
      statusLine.textContent = resp?.error?.message || nexxpassT('passkeySaveFailed');
      statusLine.style.display = 'block';
    });

    actions.append(saveBtn, nativeBtn);
    if (attachWrap) {
      banner.append(title, attachWrap, statusLine, actions);
    } else {
      banner.append(title, statusLine, actions);
    }
    this._mountGuarded(banner);
  }

  _renderPasskeyGetPrompt(msg, passkeys, needsUnlock, reply) {
    this._closePasskeyBanner();
    this._closeSaveBanner();
    const theme = this._getThemeTokens();

    const banner = this._buildPasskeyPromptCard(theme);
    const dismissToNative = () => {
      this._closePasskeyBanner();
      reply({ fallbackToNative: true });
    };
    this._activePasskeyDismiss = dismissToNative;

    const title = document.createElement('div');
    title.style.cssText = `display: flex; align-items: center; gap: 10px; font-size: 14px; font-weight: 650; letter-spacing: -0.2px; color: ${theme.text};`;
    title.appendChild(this._buildCircleAvatar(null, 'login'));
    const heading = document.createElement('span');
    heading.dataset.nexxpassHeading = '1';
    heading.style.cssText = 'min-width: 0; flex: 1; overflow: hidden; text-overflow: ellipsis;';
    heading.textContent = nexxpassT('signInWithPasskey', msg.rpId);
    title.appendChild(heading);
    banner.appendChild(title);

    const statusLine = document.createElement('div');
    statusLine.style.cssText = `display: none; font-size: 11.5px; color: ${theme.red}; line-height: 1.35;`;

    const list = document.createElement('div');
    list.style.cssText = 'display: flex; flex-direction: column; gap: 6px; max-height: 200px; overflow-y: auto; scrollbar-width: none;';

    if (needsUnlock) {
      const unlockBtn = document.createElement('button');
      unlockBtn.type = 'button';
      unlockBtn.textContent = nexxpassT('unlockToViewPasskeys');
      unlockBtn.style.cssText = `all: initial; cursor: pointer; width: 100%; box-sizing: border-box; padding: 8px 14px; border-radius: 8px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-family: inherit; font-size: 12.5px; font-weight: 600; text-align: center;`;
      this._onTrustedClick(unlockBtn, async () => {
        unlockBtn.textContent = nexxpassT('unlocking');
        unlockBtn.style.opacity = '0.72';
        statusLine.style.display = 'none';
        const resp = await this._safeSendMessage({
          type: 'discoverPasskeys',
          rpId: msg.rpId,
          includeParentDomains: true,
          promptUnlock: true
        });
        if (resp?.success) {
          this._setVaultStatus('unlocked');
          const found = this._filterAllowedPasskeys(resp.data?.passkeys || [], msg.options);
          if (found.length > 0) {
            this._renderPasskeyGetPrompt(msg, found, false, reply);
          } else {
            dismissToNative();
          }
          return;
        }
        unlockBtn.style.opacity = '1';
        unlockBtn.textContent = nexxpassT('unlockToViewPasskeys');
        statusLine.textContent = resp?.error?.message || nexxpassT('stillLocked');
        statusLine.style.display = 'block';
      });
      list.appendChild(unlockBtn);
    } else {
      let busy = false;
      for (const pk of passkeys) {
        const item = document.createElement('button');
        item.type = 'button';
        item.dataset.nexxpassPasskeyId = pk.credentialId || '';
        item.style.cssText = `all: initial; display: flex; align-items: center; gap: 10px; width: 100%; box-sizing: border-box; padding: 9px 10px; border-radius: 8px; background: ${theme.card}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text}; font-family: inherit; text-align: left;`;
        item.addEventListener('mouseenter', () => { if (!busy) item.style.background = theme.cardHover; });
        item.addEventListener('mouseleave', () => { if (!busy) item.style.background = theme.card; });

        const col = document.createElement('div');
        col.style.cssText = 'display: flex; flex-direction: column; min-width: 0; flex: 1;';
        const primary = document.createElement('span');
        primary.textContent = pk.userDisplayName || pk.userName || nexxpassT('passkey');
        primary.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        const secondary = document.createElement('span');
        const originalSub = pk.userName || pk.rpId || '';
        secondary.textContent = originalSub;
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted}; margin-top: 2px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
        col.append(primary, secondary);
        item.appendChild(col);

        const badge = document.createElement('span');
        badge.textContent = nexxpassT('passkey');
        badge.style.cssText = `font-size: 10px; font-weight: 600; padding: 2px 6px; border-radius: 6px; background: ${theme.accentSoft}; color: ${theme.accentText}; flex: none;`;
        item.appendChild(badge);

        this._onTrustedClick(item, async () => {
          if (busy) return;
          busy = true;
          statusLine.style.display = 'none';
          item.style.opacity = '0.72';
          secondary.textContent = nexxpassT('signingInPasskey');
          const reqJson = this._passkeyRequestJsonFor(msg.requestJson, pk.rpId || msg.rpId);
          const authResp = await this._safeSendMessage({
            type: 'authenticatePasskey',
            origin: msg.origin,
            requestJson: reqJson,
            credentialId: pk.credentialId
          });
          if (authResp?.success && authResp.data?.assertionResponseJson) {
            this._closePasskeyBanner();
            reply({ handled: true, credentialJson: authResp.data.assertionResponseJson });
            return;
          }
          busy = false;
          item.style.opacity = '1';
          item.style.background = theme.card;
          secondary.textContent = originalSub;
          statusLine.textContent = authResp?.error?.message || nexxpassT('passkeyAuthFailed');
          statusLine.style.display = 'block';
        });
        list.appendChild(item);
      }
    }

    banner.append(list, statusLine);

    const actions = document.createElement('div');
    actions.style.cssText = 'display: flex; justify-content: flex-end;';
    const nativeBtn = document.createElement('button');
    nativeBtn.type = 'button';
    nativeBtn.textContent = nexxpassT('useBrowserDevice');
    nativeBtn.style.cssText = `all: initial; cursor: pointer; padding: 7px 12px; border-radius: 8px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.secondaryText}; font-family: inherit; font-size: 12px; font-weight: 550;`;
    nativeBtn.addEventListener('mouseenter', () => { nativeBtn.style.background = theme.cardHover; });
    nativeBtn.addEventListener('mouseleave', () => { nativeBtn.style.background = theme.secondaryBg; });
    this._onTrustedClick(nativeBtn, dismissToNative);
    actions.appendChild(nativeBtn);
    banner.appendChild(actions);

    this._mountGuarded(banner);
  }
});
