/**
 * NexxPass content script: Passkeys: WebAuthn requests relayed from webauthn-hook.js and the prompts
 * for creating and using a passkey.
 */

nexxpassMixin(class FormDetectorPasskeys {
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

    const reply = (payload) => {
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
      this._renderPasskeyCreatePrompt(safeMsg, reply);
      return;
    }

    if (safeMsg.kind === 'get') {
      const resp = await this._safeSendMessage({
        type: 'discoverPasskeys',
        rpId: safeMsg.rpId,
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
      const passkeys = resp.data?.passkeys || [];
      if (passkeys.length === 0) {
        reply({ fallbackToNative: true });
        return;
      }

      this._renderPasskeyGetPrompt(safeMsg, passkeys, false, reply);
    }
  }

  _renderPasskeyCreatePrompt(msg, reply) {
    this._closeSaveBanner();
    const theme = this._getThemeTokens();
    const userLabel = msg.options?.user?.displayName || msg.options?.user?.name || msg.rpId;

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
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'padding: 16px',
      'z-index: 2147483647'
    ].join('; ') + ';';

    const title = document.createElement('div');
    title.style.cssText = `display: flex; align-items: center; gap: 8px; font-weight: 600; margin-bottom: 6px; color: ${theme.text};`;
    const icon = document.createElement('img');
    icon.src = chrome.runtime.getURL('assets/icons/icon-48.png');
    icon.alt = '';
    icon.style.cssText = `width: 20px; height: 20px; border-radius: 6px; border: 1px solid ${theme.border};`;
    const heading = document.createElement('span');
    heading.dataset.nexxpassHeading = '1';
    heading.textContent = nexxpassT('savePasskeyFor', msg.rpId);
    title.appendChild(icon);
    title.appendChild(heading);

    const sub = document.createElement('div');
    sub.style.cssText = `font-size: 12px; color: ${theme.muted}; margin-bottom: 12px;`;
    sub.textContent = nexxpassT('accountLabel', userLabel);

    const actions = document.createElement('div');
    actions.style.cssText = 'display: flex; gap: 8px; justify-content: flex-end;';

    const nativeBtn = document.createElement('button');
    nativeBtn.type = 'button';
    nativeBtn.textContent = nexxpassT('useBrowser');
    nativeBtn.style.cssText = `all: initial; cursor: pointer; padding: 7px 12px; border-radius: 8px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.secondaryText}; font-size: 12px; font-weight: 500;`;
    this._onTrustedClick(nativeBtn, () => {
      this._closeSaveBanner();
      reply({ fallbackToNative: true });
    });

    const saveBtn = document.createElement('button');
    saveBtn.type = 'button';
    saveBtn.textContent = nexxpassT('saveInNexxPass');
    saveBtn.style.cssText = `all: initial; cursor: pointer; padding: 7px 14px; border-radius: 8px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-size: 12px; font-weight: 600;`;
    this._onTrustedClick(saveBtn, async () => {
      saveBtn.textContent = nexxpassT('saving');
      const resp = await this._safeSendMessage({
        type: 'registerPasskey',
        origin: msg.origin,
        requestJson: msg.requestJson
      });
      if (resp?.success && resp.data?.registrationResponseJson) {
        this._setVaultStatus('unlocked');
        this._closeSaveBanner();
        reply({ handled: true, credentialJson: resp.data.registrationResponseJson });
      } else {
        sub.textContent = resp?.error?.message || nexxpassT('passkeySaveFailed');
        sub.style.color = this._getThemeTokens().amber;
        saveBtn.textContent = nexxpassT('saveInNexxPass');
      }
    });

    actions.appendChild(nativeBtn);
    actions.appendChild(saveBtn);
    banner.appendChild(title);
    banner.appendChild(sub);
    banner.appendChild(actions);
    this._mountGuarded(banner);
  }

  _renderPasskeyGetPrompt(msg, passkeys, needsUnlock, reply) {
    this._closeSaveBanner();
    const theme = this._getThemeTokens();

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
      'font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif',
      'font-size: 13px',
      'padding: 16px',
      'z-index: 2147483647'
    ].join('; ') + ';';

    const title = document.createElement('div');
    title.style.cssText = `display: flex; align-items: center; gap: 8px; font-weight: 600; margin-bottom: 8px; color: ${theme.text};`;
    const icon = document.createElement('img');
    icon.src = chrome.runtime.getURL('assets/icons/icon-48.png');
    icon.alt = '';
    icon.style.cssText = `width: 20px; height: 20px; border-radius: 6px; border: 1px solid ${theme.border};`;
    const heading = document.createElement('span');
    heading.dataset.nexxpassHeading = '1';
    heading.textContent = nexxpassT('signInWithPasskey', msg.rpId);
    title.appendChild(icon);
    title.appendChild(heading);
    banner.appendChild(title);

    const list = document.createElement('div');
    list.style.cssText = 'display: flex; flex-direction: column; gap: 6px; margin-bottom: 10px; max-height: 180px; overflow-y: auto; scrollbar-width: none;';

    if (needsUnlock) {
      const unlockBtn = document.createElement('button');
      unlockBtn.type = 'button';
      unlockBtn.textContent = nexxpassT('unlockToViewPasskeys');
      unlockBtn.style.cssText = `all: initial; cursor: pointer; padding: 8px 14px; border-radius: 8px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-size: 12px; font-weight: 600; text-align: center;`;
      this._onTrustedClick(unlockBtn, async () => {
        unlockBtn.textContent = nexxpassT('unlocking');
        const resp = await this._safeSendMessage({
          type: 'discoverPasskeys',
          rpId: msg.rpId,
          promptUnlock: true
        });
        if (resp?.success) {
          this._setVaultStatus('unlocked');
          const found = resp.data?.passkeys || [];
          if (found.length > 0) {
            this._renderPasskeyGetPrompt(msg, found, false, reply);
          } else {
            this._closeSaveBanner();
            reply({ fallbackToNative: true });
          }
        } else {
          unlockBtn.textContent = nexxpassT('unlockToViewPasskeys');
        }
      });
      list.appendChild(unlockBtn);
    } else {
      for (const pk of passkeys) {
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = `all: initial; display: flex; flex-direction: column; padding: 8px 10px; border-radius: 8px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; cursor: pointer; color: ${theme.text};`;
        const primary = document.createElement('span');
        primary.textContent = pk.userDisplayName || pk.userName || nexxpassT('passkey');
        primary.style.cssText = 'font-size: 13px; font-weight: 600;';
        const secondary = document.createElement('span');
        secondary.textContent = pk.userName || pk.rpId;
        secondary.style.cssText = `font-size: 11px; color: ${theme.muted};`;
        item.appendChild(primary);
        item.appendChild(secondary);
        this._onTrustedClick(item, async () => {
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
    nativeBtn.textContent = nexxpassT('useBrowserDevice');
    nativeBtn.style.cssText = `all: initial; cursor: pointer; padding: 6px 12px; border-radius: 8px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.secondaryText}; font-size: 12px;`;
    this._onTrustedClick(nativeBtn, () => {
      this._closeSaveBanner();
      reply({ fallbackToNative: true });
    });
    actions.appendChild(nativeBtn);
    banner.appendChild(actions);

    this._mountGuarded(banner);
  }
});
