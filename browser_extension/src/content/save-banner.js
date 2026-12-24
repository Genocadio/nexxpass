/**
 * NexxPass content script: The save / update prompt, the never-save list, and 2FA setup keys found on
 * the page.
 */

nexxpassMixin(class FormDetectorSaveBanner {
  /**
   * Scan page for 2FA Authenticator setup keys (otpauth:// links, QR codes via BarcodeDetector, or Base32 keys)
   */
  _scheduleTotpSetupScan() {
    clearTimeout(this._totpScanTimer);
    this._totpScanTimer = setTimeout(() => this._scanForTotpSetupSecrets(), 700);
  }

  async _scanForTotpSetupSecrets() {
    if (this._uiRoot().querySelector('.nexxpass-save-banner[data-nexxpass-kind="passkey"]')) return;
    // 1. Direct otpauth:// links or elements on page (including Shadow DOM)
    const otpLink = this._querySelectorDeep('a[href^="otpauth://totp/"], a[href^="otpauth://"]');
    if (otpLink?.href && !this.dismissedTotpSecrets.has(otpLink.href)) {
      this._promptSaveTotpSecret(otpLink.href);
      return;
    }

    // 2. Scan visible QR images / canvases using BarcodeDetector if supported by the browser
    if (typeof window.BarcodeDetector === 'function') {
      try {
        const detector = new window.BarcodeDetector({ formats: ['qr_code'] });
        const candidates = this._querySelectorAllDeep('img, canvas').filter(el => {
          const r = el.getBoundingClientRect();
          return r.width >= 90 && r.width <= 420 && r.height >= 90 && r.height <= 420;
        });
        for (const el of candidates.slice(0, 6)) {
          try {
            const barcodes = await detector.detect(el);
            for (const bc of barcodes) {
              if (bc.rawValue && bc.rawValue.startsWith('otpauth://') && !this.dismissedTotpSecrets.has(bc.rawValue)) {
                this._promptSaveTotpSecret(bc.rawValue);
                return;
              }
            }
          } catch (_) {}
        }
      } catch (_) {}
    }

    // 3. Look for visible Base32 setup keys on 2FA setup pages
    const bodyText = (document.body?.innerText || '').toLowerCase();
    if (!/two-factor|2fa|authenticator app|scan.*qr|setup key|secret key|manual entry/.test(bodyText)) {
      return;
    }

    const secretElements = this._querySelectorAllDeep('code, kbd, pre, input[readonly], [data-secret], [data-clipboard-text]');
    for (const el of secretElements) {
      const raw = (
        el.getAttribute('data-secret') ||
        el.getAttribute('data-clipboard-text') ||
        el.value ||
        el.textContent ||
        ''
      ).trim();
      const cleaned = raw.replace(/[\s\-]+/g, '').toUpperCase();
      if (/^[A-Z2-7]{16,64}$/.test(cleaned) && !this.dismissedTotpSecrets.has(cleaned)) {
        this._promptSaveTotpSecret(cleaned);
        return;
      }
    }
  }

  async _promptSaveTotpSecret(totpSecret) {
    if (this.dismissedTotpSecrets.has(totpSecret) || this._pendingTotpSecret === totpSecret) return;
    this._pendingTotpSecret = totpSecret;
    let account = this._getCachedStepUsername() || '';
    let issuer = window.location.hostname;

    if (totpSecret.startsWith('otpauth://')) {
      try {
        const u = new URL(totpSecret);
        const label = decodeURIComponent(u.pathname.replace(/^\/\/(totp|hotp)\//, '').replace(/^\//, ''));
        if (label.includes(':')) {
          const parts = label.split(':');
          issuer = parts[0].trim() || issuer;
          account = parts.slice(1).join(':').trim() || account;
        } else if (label) {
          account = label.trim();
        }
        if (u.searchParams.get('issuer')) {
          issuer = u.searchParams.get('issuer').trim();
        }
      } catch (_) {}
    }

    const capture = {
      recordType: 'authenticator',
      domain: window.location.hostname,
      url: window.location.href,
      title: issuer || window.location.hostname,
      username: account,
      totpSecret
    };

    const resp = await this._safeSendMessage({
      type: 'capturePendingSave',
      capture
    });
    this._pendingTotpSecret = null;
    if (resp?.error?.code === 'CONTEXT_INVALIDATED') return;
    const shown = await this._renderSaveBanner(capture, resp?.matchedCredential || null);
    if (shown) this.dismissedTotpSecrets.add(totpSecret);
  }

  _removeSaveBannerDom() {
    this._uiRoot().querySelectorAll('.nexxpass-save-banner[data-nexxpass-kind="save"]').forEach(el => { el._nexxpassObserver?.disconnect(); el.remove(); });
  }

  _closeSaveBanner() {
    this._bannerToken = (this._bannerToken || 0) + 1;
    if (this._bannerDismissTimer) {
      clearTimeout(this._bannerDismissTimer);
      this._bannerDismissTimer = null;
    }
    this._removeSaveBannerDom();
  }

  async _isNeverSaveDomain(domain) {
    const clean = (domain || '').toLowerCase().replace(/^www\./, '');
    if (!clean || typeof chrome === 'undefined' || !chrome.storage?.local) return false;
    try {
      const res = await chrome.storage.local.get('nxpNeverSaveDomains');
      const list = Array.isArray(res?.nxpNeverSaveDomains) ? res.nxpNeverSaveDomains : [];
      return list.includes(clean);
    } catch (_) {
      return false;
    }
  }

  async _addNeverSaveDomain(domain) {
    const clean = (domain || '').toLowerCase().replace(/^www\./, '');
    if (!clean || typeof chrome === 'undefined' || !chrome.storage?.local) return;
    try {
      const res = await chrome.storage.local.get('nxpNeverSaveDomains');
      const list = Array.isArray(res?.nxpNeverSaveDomains) ? res.nxpNeverSaveDomains : [];
      if (!list.includes(clean)) {
        list.push(clean);
        await chrome.storage.local.set({ nxpNeverSaveDomains: list });
      }
    } catch (_) {}
  }

  _scorePasswordSegments(pw) {
    if (!pw) return 1;
    let score = 1;
    if (pw.length >= 8) score++;
    if (pw.length >= 12) score++;
    if (/[a-z]/.test(pw) && /[A-Z]/.test(pw)) score++;
    if (/[0-9]/.test(pw) && /[^A-Za-z0-9]/.test(pw)) score++;
    return Math.min(5, score);
  }

  async _renderSaveBanner(capture, matchedCredential) {
    const token = (this._bannerToken = (this._bannerToken || 0) + 1);
    if (await this._isNeverSaveDomain(capture?.domain)) {
      return false;
    }
    if (token !== this._bannerToken) return false;
    if (!document.body) return false;
    this._removeSaveBannerDom();
    if (this._bannerDismissTimer) {
      clearTimeout(this._bannerDismissTimer);
      this._bannerDismissTimer = null;
    }
    const theme = this._getThemeTokens();
    const isTotpCapture = capture.recordType === 'authenticator' || Boolean(capture.totpSecret && !capture.password);
    const domainClean = (capture.domain || window.location.hostname || '').replace(/^www\./i, '');

    const banner = document.createElement('div');
    banner.className = 'nexxpass-save-banner';
    banner.dataset.nexxpassKind = 'save';
    banner.style.cssText = [
      'all: initial',
      'position: fixed',
      'top: 16px',
      'right: 16px',
      'width: 316px',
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
      'gap: 11px',
      'z-index: 2147483647'
    ].join('; ') + ';';

    const dismiss = () => {
      this._closeSaveBanner();
      if (chrome.runtime?.id) {
        chrome.runtime.sendMessage({ type: 'clearPendingSave' }).catch(() => {});
      }
    };

    // Header (Title + domain subtitle)
    const header = document.createElement('div');
    header.style.cssText = 'display: flex; flex-direction: column; gap: 2px;';
    const heading = document.createElement('div');
    heading.style.cssText = `font-size: 15px; font-weight: 650; letter-spacing: -0.25px; color: ${theme.text};`;
    heading.dataset.nexxpassHeading = '1';
    heading.textContent = matchedCredential
      ? (isTotpCapture ? nexxpassT('saveAttach2faTitle') : nexxpassT('saveUpdateTitle'))
      : (isTotpCapture
          ? nexxpassT('saveAuthenticatorTitle')
          : capture.recordType === 'card'
            ? nexxpassT('saveCardTitle')
            : capture.recordType === 'identity'
              ? nexxpassT('saveIdentityTitle')
              : nexxpassT('saveLoginTitle'));
    const domainSub = document.createElement('div');
    domainSub.style.cssText = `font-size: 12px; color: ${theme.muted};`;
    domainSub.textContent = domainClean;
    header.appendChild(heading);
    header.appendChild(domainSub);
    banner.appendChild(header);

    const statusLine = document.createElement('div');
    statusLine.style.cssText = `display: none; font-size: 12px; color: ${theme.amber};`;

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
          this._setVaultStatus('unlocked');
          await chrome.runtime.sendMessage({ type: 'clearPendingSave' }).catch(() => {});
          this._closeSaveBanner();
        } else {
          statusLine.textContent = resp?.error?.message || nexxpassT('saveFailed');
          statusLine.style.display = 'block';
        }
      } catch (err) {
        statusLine.textContent = err.message || nexxpassT('saveFailed');
        statusLine.style.display = 'block';
      }
    };

    if (matchedCredential) {
      // View 5 · Update saved password
      const existingCard = document.createElement('div');
      existingCard.style.cssText = `display: flex; align-items: center; gap: 10px; padding: 10px 12px; border-radius: 10px; background: ${theme.card}; border: 1px solid ${theme.border};`;
      existingCard.appendChild(this._buildCircleAvatar(null, 'login'));
      const infoCol = document.createElement('div');
      infoCol.style.cssText = 'display: flex; flex-direction: column; overflow: hidden; flex: 1;';
      const itemTitle = document.createElement('span');
      itemTitle.textContent = matchedCredential.title || domainClean;
      itemTitle.style.cssText = `font-size: 13px; font-weight: 600; color: ${theme.text}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
      const itemUser = document.createElement('span');
      itemUser.textContent = matchedCredential.username || capture.username || '';
      itemUser.style.cssText = `font-size: 11.5px; color: ${theme.muted}; margin-top: 1px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;`;
      infoCol.appendChild(itemTitle);
      if (itemUser.textContent) infoCol.appendChild(itemUser);
      existingCard.appendChild(infoCol);
      banner.appendChild(existingCard);

      if (capture.password) {
        const pwCard = document.createElement('div');
        pwCard.style.cssText = `display: flex; flex-direction: column; gap: 8px; padding: 10px 12px; border-radius: 10px; background: ${theme.card}; border: 1px solid ${theme.border};`;
        const pwRow = document.createElement('div');
        pwRow.style.cssText = 'display: flex; align-items: center; justify-content: space-between; gap: 10px;';
        const newLbl = document.createElement('span');
        newLbl.textContent = nexxpassT('newLabel');
        newLbl.style.cssText = `font-size: 12px; color: ${theme.muted};`;
        const dots = document.createElement('span');
        dots.textContent = '•'.repeat(Math.min(12, Math.max(8, capture.password.length)));
        dots.style.cssText = `font-size: 13px; letter-spacing: 1.5px; color: ${theme.text};`;
        pwRow.appendChild(newLbl);
        pwRow.appendChild(dots);
        pwCard.appendChild(pwRow);

        const segCount = this._scorePasswordSegments(capture.password);
        const segColor = segCount >= 4 ? theme.green : segCount >= 3 ? theme.amber : theme.red;
        const bar = document.createElement('div');
        bar.style.cssText = 'display: grid; grid-template-columns: repeat(5, 1fr); gap: 4px;';
        for (let i = 0; i < 5; i++) {
          const seg = document.createElement('span');
          seg.style.cssText = `height: 3.5px; border-radius: 999px; background: ${i < segCount ? segColor : theme.border};`;
          bar.appendChild(seg);
        }
        pwCard.appendChild(bar);
        banner.appendChild(pwCard);
      }

      banner.appendChild(statusLine);

      const actions = document.createElement('div');
      actions.style.cssText = 'display: flex; gap: 8px;';
      const updateBtn = document.createElement('button');
      updateBtn.type = 'button';
      updateBtn.textContent = isTotpCapture ? nexxpassT('attach2fa') : nexxpassT('update');
      updateBtn.style.cssText = `all: initial; flex: 1; cursor: pointer; padding: 9px 14px; border-radius: 8px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-family: inherit; font-size: 13px; font-weight: 600; text-align: center;`;
      this._onTrustedClick(updateBtn, () => sendSave(matchedCredential.id));

      const saveNewBtn = document.createElement('button');
      saveNewBtn.type = 'button';
      saveNewBtn.textContent = nexxpassT('saveAsNew');
      saveNewBtn.style.cssText = `all: initial; cursor: pointer; padding: 9px 14px; border-radius: 8px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.secondaryText}; font-family: inherit; font-size: 13px; font-weight: 550; text-align: center;`;
      this._onTrustedClick(saveNewBtn, () => sendSave(null));

      actions.appendChild(updateBtn);
      actions.appendChild(saveNewBtn);
      banner.appendChild(actions);

      const notNowLink = document.createElement('button');
      notNowLink.type = 'button';
      notNowLink.textContent = nexxpassT('notNow');
      notNowLink.style.cssText = `all: initial; cursor: pointer; align-self: center; font-family: inherit; font-size: 12px; color: ${theme.muted}; text-decoration: underline; text-underline-offset: 2px;`;
      this._onTrustedClick(notNowLink, dismiss);
      banner.appendChild(notNowLink);
    } else {
      // View 4 · Save new login / card / identity
      const detailsCard = document.createElement('div');
      detailsCard.style.cssText = `display: flex; flex-direction: column; gap: 8px; padding: 11px 12px; border-radius: 10px; background: ${theme.card}; border: 1px solid ${theme.border};`;

      const addRow = (label, valueEl) => {
        const row = document.createElement('div');
        row.style.cssText = 'display: flex; align-items: center; gap: 10px;';
        const lbl = document.createElement('span');
        lbl.textContent = label;
        lbl.style.cssText = `width: 68px; flex: none; font-size: 12px; color: ${theme.muted};`;
        row.appendChild(lbl);
        row.appendChild(valueEl);
        detailsCard.appendChild(row);
      };

      const valStyle = `font-size: 12.5px; font-weight: 500; color: ${theme.text}; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;`;
      const primaryVal = document.createElement('span');
      primaryVal.style.cssText = valStyle;
      primaryVal.textContent = capture.username || capture.cardholderName || capture.fullName || capture.title || domainClean;
      addRow(capture.recordType === 'card' ? nexxpassT('fieldCard') : capture.recordType === 'identity' ? nexxpassT('fieldName') : nexxpassT('fieldUsername'), primaryVal);

      if (capture.password) {
        const pwVal = document.createElement('span');
        pwVal.style.cssText = `${valStyle} letter-spacing: 1.5px;`;
        pwVal.textContent = '•'.repeat(Math.min(10, Math.max(8, capture.password.length)));
        addRow(nexxpassT('fieldPassword'), pwVal);
      }

      const folderPill = document.createElement('span');
      folderPill.textContent = nexxpassT('folderPersonal');
      folderPill.style.cssText = `font-size: 11.5px; font-weight: 600; padding: 2px 10px; border-radius: 6px; background: ${theme.accentSoft}; color: ${theme.accentText};`;
      addRow(nexxpassT('fieldFolder'), folderPill);

      banner.appendChild(detailsCard);
      banner.appendChild(statusLine);

      const actions = document.createElement('div');
      actions.style.cssText = 'display: flex; gap: 8px;';
      const saveBtn = document.createElement('button');
      saveBtn.type = 'button';
      saveBtn.textContent = nexxpassT('save');
      saveBtn.style.cssText = `all: initial; flex: 1; cursor: pointer; padding: 9px 14px; border-radius: 8px; background: ${theme.primaryBg}; color: ${theme.primaryText}; font-family: inherit; font-size: 13px; font-weight: 600; text-align: center;`;
      this._onTrustedClick(saveBtn, () => sendSave(null));

      const notNowBtn = document.createElement('button');
      notNowBtn.type = 'button';
      notNowBtn.textContent = nexxpassT('notNow');
      notNowBtn.style.cssText = `all: initial; cursor: pointer; padding: 9px 16px; border-radius: 8px; background: ${theme.secondaryBg}; border: 1px solid ${theme.border}; color: ${theme.secondaryText}; font-family: inherit; font-size: 13px; font-weight: 550; text-align: center;`;
      this._onTrustedClick(notNowBtn, dismiss);

      actions.appendChild(saveBtn);
      actions.appendChild(notNowBtn);
      banner.appendChild(actions);

      const neverLink = document.createElement('button');
      neverLink.type = 'button';
      neverLink.textContent = nexxpassT('neverForSite');
      neverLink.style.cssText = `all: initial; cursor: pointer; align-self: center; font-family: inherit; font-size: 12px; color: ${theme.muted}; text-decoration: underline; text-underline-offset: 2px;`;
      this._onTrustedClick(neverLink, async () => {
        await this._addNeverSaveDomain(domainClean);
        dismiss();
      });
      banner.appendChild(neverLink);
    }

    this._mountGuarded(banner);
    // Auto-hide after a while. Keep the pending save: a slow unlock must not
    // lose the prompt. Refresh or the next page load can show it again.
    this._bannerDismissTimer = setTimeout(() => {
      this._bannerDismissTimer = null;
      if (banner.isConnected) this._removeSaveBannerDom();
    }, 45000);
    return true;
  }
});
