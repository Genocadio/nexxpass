/**
 * NexxPass Background Service Worker
 *
 * Manages:
 * - Native messaging connection to NexxPass desktop app
 * - Vault state and session management
 * - Content script coordination
 * - Message relaying between popup and content scripts
 */

if (typeof globalThis.nativeMessaging === 'undefined' && typeof importScripts === 'function') {
  try {
    importScripts('../lib/native-messaging.js');
  } catch (err) {
    console.error('[NexxPass Background] Failed to import native-messaging.js:', err);
  }
}

class BackgroundManager {
  constructor() {
    this.nativeMessaging = globalThis.nativeMessaging || null;
    this.vaultState = {
      status: 'unknown', // 'locked', 'unlocked', 'unknown'
      lastUpdate: null,
      sessionExpiry: null
    };
    this.contextTabs = new Map(); // Track form context per tab

    // Register MV3 listeners synchronously at worker startup before any await
    chrome.runtime.onMessage.addListener((request, sender, sendResponse) => {
      this._handleMessage(request, sender, sendResponse);
      return true; // Async response
    });

    chrome.tabs.onActivated.addListener((activeInfo) => {
      this._onTabActivated(activeInfo);
    });

    chrome.tabs.onRemoved.addListener((tabId) => {
      this.contextTabs.delete(tabId);
      this._clearPendingSave(tabId);
    });

    if (chrome.alarms?.onAlarm) {
      chrome.alarms.onAlarm.addListener((alarm) => {
        if (alarm?.name === 'nexxpass-status-poll') {
          this._updateVaultStatus();
        }
      });
    }

    this._initialize();
  }

  /**
   * Initialize background manager
   */
  async _initialize() {
    console.log('[NexxPass Background] Initializing');

    if (typeof globalThis.nativeMessaging !== 'undefined') {
      this.nativeMessaging = globalThis.nativeMessaging;
      console.log('[NexxPass Background] Using globalThis.nativeMessaging');
    } else if (typeof document !== 'undefined') {
      await this._loadNativeMessagingClient();
    }

    // MV3-safe periodic alarm (survives Chrome service worker sleep & Firefox event page suspend)
    try {
      chrome.alarms?.create('nexxpass-status-poll', { periodInMinutes: 1 });
    } catch (_) {}

    // Initial status check
    await this._updateVaultStatus();

    console.log('[NexxPass Background] Initialization complete');
  }

  /**
   * Load native messaging client (non-worker DOM fallback)
   */
  async _loadNativeMessagingClient() {
    if (typeof document === 'undefined') return;
    return new Promise((resolve) => {
      const script = document.createElement('script');
      script.src = chrome.runtime.getURL('src/lib/native-messaging.js');
      script.onload = () => {
        this.nativeMessaging = globalThis.nativeMessaging;
        resolve();
      };
      document.head.appendChild(script);
    });
  }

  async _updateActionBadge(status) {
    if (!chrome.action) return;
    // Clear any legacy text badge
    chrome.action.setBadgeText?.({ text: '' });

    if (status === 'locked') {
      try {
        const imageData = await this._buildLockedActionIcons();
        await chrome.action.setIcon({ imageData });
        return;
      } catch (err) {
        console.warn('[NexxPass Background] Failed to render locked icon:', err);
      }
    }

    await chrome.action.setIcon({
      path: {
        16: chrome.runtime.getURL('assets/icons/icon-16.png'),
        32: chrome.runtime.getURL('assets/icons/icon-32.png'),
        48: chrome.runtime.getURL('assets/icons/icon-48.png'),
        128: chrome.runtime.getURL('assets/icons/icon-128.png')
      }
    });
  }

  async _buildLockedActionIcons() {
    const sizes = [16, 32];
    const result = {};
    for (const size of sizes) {
      const resp = await fetch(chrome.runtime.getURL(`assets/icons/icon-${size}.png`));
      const blob = await resp.blob();
      const bitmap = await createImageBitmap(blob);
      const canvas = typeof OffscreenCanvas !== 'undefined'
        ? new OffscreenCanvas(size, size)
        : (typeof document !== 'undefined' ? Object.assign(document.createElement('canvas'), { width: size, height: size }) : null);
      if (!canvas) continue;
      const ctx = canvas.getContext('2d');

      // Slightly dimmed icon + red dot in top-right corner
      ctx.globalAlpha = 0.72;
      ctx.drawImage(bitmap, 0, 0, size, size);
      ctx.globalAlpha = 1.0;

      const dotRadius = size === 16 ? 3 : 5.5;
      const cx = size - dotRadius - 0.5;
      const cy = dotRadius + 0.5;

      ctx.beginPath();
      ctx.arc(cx, cy, dotRadius + (size === 16 ? 0.8 : 1.4), 0, Math.PI * 2);
      ctx.fillStyle = '#111114';
      ctx.fill();

      ctx.beginPath();
      ctx.arc(cx, cy, dotRadius, 0, Math.PI * 2);
      ctx.fillStyle = '#F44336';
      ctx.fill();

      result[size] = ctx.getImageData(0, 0, size, size);
      bitmap.close?.();
    }
    return result;
  }

  _broadcastVaultStatus(status) {
    // Broadcast status to popup if open
    try {
      Promise.resolve(
        chrome.runtime.sendMessage({
          type: 'vaultStatusUpdate',
          status
        })
      ).catch(() => {});
    } catch (_) {}

    // Broadcast status to all open content script tabs so auto-suggestion icons update their locked dot
    try {
      chrome.tabs?.query({}, (tabs) => {
        if (chrome.runtime?.lastError || !Array.isArray(tabs)) return;
        for (const tab of tabs) {
          if (tab?.id != null) {
            try {
              Promise.resolve(
                chrome.tabs.sendMessage(tab.id, {
                  type: 'vaultStatusUpdate',
                  status
                })
              ).catch(() => {});
            } catch (_) {}
          }
        }
      });
    } catch (_) {}
  }

  /**
   * Update vault status periodically
   */
  async _updateVaultStatus() {
    try {
      const response = await this.nativeMessaging.getVaultStatus();
      const nextStatus =
        response?.success && response.data?.status === 'unlocked'
          ? 'unlocked'
          : 'locked';
      const changed = this.vaultState.status !== nextStatus;
      this.vaultState.status = nextStatus;
      this.vaultState.lastUpdate = Date.now();
      this._updateActionBadge(nextStatus);
      if (changed) {
        this._broadcastVaultStatus(nextStatus);
      }
    } catch (err) {
      console.warn('[NexxPass Background] Failed to update vault status:', err.message);
      const changed = this.vaultState.status !== 'locked';
      this.vaultState.status = 'locked';
      this._updateActionBadge('locked');
      if (changed) {
        this._broadcastVaultStatus('locked');
      }
    }
  }

  /**
   * Handle messages from popup and content scripts
   */
  async _handleMessage(request, sender, sendResponse) {
    console.log('[NexxPass Background] Message from', sender.url?.split('/').pop(), ':', request.type);

    try {
      switch (request.type) {
        case 'contentScriptReady':
          await this._onContentScriptReady(sender.tab?.id, request, sendResponse);
          break;

        case 'capturePendingSave':
          await this._handleCapturePendingSave(sender.tab?.id, request, sendResponse);
          break;

        case 'clearPendingSave':
          await this._clearPendingSave(sender.tab?.id);
          sendResponse({ success: true });
          break;

        case 'ping':
          await this._handlePing(sendResponse);
          break;

        case 'getVaultStatus':
          await this._handleGetVaultStatus(sendResponse);
          break;

        case 'requestAccess':
          try {
            const accessResp = await this.nativeMessaging.requestAccess();
            if (accessResp?.success) {
              await this._updateVaultStatus();
            }
            sendResponse(accessResp);
          } catch (err) {
            sendResponse({
              success: false,
              error: { code: 'NATIVE_ERROR', message: err.message }
            });
          }
          break;

        case 'unlockVault':
          await this._handleUnlockVault(request, sendResponse);
          break;

        case 'lockVault':
          await this.nativeMessaging.lockVault();
          this.vaultState.status = 'locked';
          this.vaultState.lastUpdate = Date.now();
          this._updateActionBadge('locked');
          this._broadcastVaultStatus('locked');
          sendResponse({ success: true, data: { status: 'locked' } });
          break;

        case 'searchCredentials':
          await this._handleSearchCredentials(request, sendResponse);
          break;

        case 'getTotpCode':
          try {
            sendResponse(await this.nativeMessaging.getTotpCode(request.credentialId, request.domain));
          } catch (err) {
            sendResponse({ success: false, error: { code: 'NATIVE_ERROR', message: err.message } });
          }
          break;

        case 'getCredentialForFill':
          await this._handleGetCredentialForFill(request, sendResponse);
          break;

        case 'saveCredential':
          await this._handleSaveCredential(request, sendResponse);
          break;

        case 'generatePassword':
          await this._handleGeneratePassword(request, sendResponse);
          break;

        case 'getVaultMetadata':
          await this._handleGetVaultMetadata(request, sendResponse);
          break;

        case 'showAutofillMenu':
          await this._handleShowAutofillMenu(request, sender, sendResponse);
          break;

        case 'discoverPasskeys': {
          const ctx = this._resolveTrustedPasskeyContext(sender, request.rpId, null);
          if (!ctx.ok) {
            sendResponse({ success: false, error: ctx.error });
            break;
          }
          sendResponse(
            await this.nativeMessaging.send(
              'discoverPasskeys',
              { rpId: ctx.rpId, origin: ctx.origin },
              { promptUnlock: request.promptUnlock !== false }
            )
          );
          break;
        }

        case 'registerPasskey': {
          const ctx = this._resolveTrustedPasskeyContext(sender, null, request.requestJson);
          if (!ctx.ok) {
            sendResponse({ success: false, error: ctx.error });
            break;
          }
          sendResponse(await this.nativeMessaging.send('registerPasskey', {
            origin: ctx.origin,
            requestJson: request.requestJson
          }));
          break;
        }

        case 'authenticatePasskey': {
          const ctx = this._resolveTrustedPasskeyContext(sender, null, request.requestJson);
          if (!ctx.ok) {
            sendResponse({ success: false, error: ctx.error });
            break;
          }
          sendResponse(await this.nativeMessaging.send('authenticatePasskey', {
            origin: ctx.origin,
            requestJson: request.requestJson,
            credentialId: request.credentialId
          }));
          break;
        }

        default:
          sendResponse({ error: `Unknown message type: ${request.type}` });
      }
    } catch (err) {
      console.error('[NexxPass Background] Error handling message:', err);
      sendResponse({
        success: false,
        error: {
          code: 'INTERNAL_ERROR',
          message: err.message
        }
      });
    }
  }

  /**
   * Resolves and validates the browser-trusted sender origin and WebAuthn RP ID.
   * Ignores any origin claimed by the web page in postMessage / request payloads.
   */
  _resolveTrustedPasskeyContext(sender, requestedRpId, requestJson) {
    const rawSenderUrl = sender?.origin || sender?.url || sender?.tab?.url;
    if (!rawSenderUrl) {
      return {
        ok: false,
        error: { code: 'INVALID_ORIGIN', message: 'Missing trusted browser sender origin.' }
      };
    }

    let parsedUrl;
    try {
      parsedUrl = new URL(rawSenderUrl);
    } catch (_) {
      return {
        ok: false,
        error: { code: 'INVALID_ORIGIN', message: 'Malformed sender origin.' }
      };
    }

    const origin = parsedUrl.origin;
    const host = (parsedUrl.hostname || '').toLowerCase().replace(/\.+$/, '');
    const isLocalhost = host === 'localhost' || host === '127.0.0.1' || host === '[::1]';
    if (!host || (parsedUrl.protocol !== 'https:' && !isLocalhost)) {
      return {
        ok: false,
        error: { code: 'INSECURE_ORIGIN', message: 'WebAuthn passkeys require an HTTPS or localhost origin.' }
      };
    }

    // Reject cross-origin subframes (if frameId > 0 and tab origin differs from frame origin)
    if (typeof sender?.frameId === 'number' && sender.frameId > 0 && sender?.tab?.url) {
      try {
        const topOrigin = new URL(sender.tab.url).origin;
        if (topOrigin !== origin) {
          return {
            ok: false,
            error: { code: 'CROSS_ORIGIN_FRAME', message: 'Passkey ceremony rejected in cross-origin subframe.' }
          };
        }
      } catch (_) {
        return {
          ok: false,
          error: { code: 'INVALID_ORIGIN', message: 'Unable to verify top-level tab origin.' }
        };
      }
    }

    let effectiveRpId = requestedRpId ? String(requestedRpId).trim().toLowerCase().replace(/\.+$/, '') : '';
    if (requestJson) {
      try {
        const parsedReq = typeof requestJson === 'string' ? JSON.parse(requestJson) : requestJson;
        const pk = parsedReq?.publicKey || parsedReq;
        const jsonRpId = pk?.rp?.id || pk?.rpId;
        if (jsonRpId) {
          const cleanJsonRpId = String(jsonRpId).trim().toLowerCase().replace(/\.+$/, '');
          if (effectiveRpId && effectiveRpId !== cleanJsonRpId) {
            return {
              ok: false,
              error: { code: 'RPID_MISMATCH', message: 'Mismatched RP ID in passkey request.' }
            };
          }
          effectiveRpId = cleanJsonRpId;
        }
      } catch (_) {
        return {
          ok: false,
          error: { code: 'INVALID_PARAMS', message: 'Malformed WebAuthn requestJson.' }
        };
      }
    }

    if (!effectiveRpId) {
      effectiveRpId = host;
    }

    if (!this._isValidRpIdForHost(effectiveRpId, host)) {
      return {
        ok: false,
        error: {
          code: 'RPID_MISMATCH',
          message: `RP ID '${effectiveRpId}' is not permitted for origin '${origin}'.`
        }
      };
    }

    return { ok: true, origin, rpId: effectiveRpId };
  }

  _isValidRpIdForHost(rpId, host) {
    if (!rpId || !host) return false;
    if (rpId === 'localhost' && host === 'localhost') return true;
    if (rpId !== host && !host.endsWith('.' + rpId)) {
      return false;
    }
    const labels = rpId.split('.');
    if (labels.length < 2) return false;
    const multiPartPublicSuffixes = new Set([
      'co.uk', 'org.uk', 'ac.uk', 'gov.uk', 'me.uk', 'net.uk',
      'com.au', 'net.au', 'org.au', 'edu.au', 'gov.au',
      'co.jp', 'ne.jp', 'or.jp', 'ac.jp', 'go.jp',
      'co.nz', 'org.nz', 'net.nz', 'govt.nz',
      'co.za', 'org.za', 'gov.za',
      'com.br', 'org.br', 'gov.br',
      'com.sg', 'edu.sg', 'gov.sg',
      'co.rw', 'gov.rw', 'ac.rw', 'org.rw',
      'co.ke', 'or.ke', 'go.ke',
      'co.in', 'net.in', 'org.in', 'gov.in',
      'com.mx', 'org.mx', 'gob.mx',
      'com.cn', 'net.cn', 'org.cn', 'gov.cn',
      'com.hk', 'org.hk', 'edu.hk', 'gov.hk',
      'com.tw', 'org.tw', 'edu.tw', 'gov.tw'
    ]);
    if (labels.length === 2 && multiPartPublicSuffixes.has(rpId)) {
      return false;
    }
    return true;
  }

  /**
   * Content script ready notification
   */
  async _onContentScriptReady(tabId, request, sendResponse) {
    if (tabId != null) {
      this.contextTabs.set(tabId, {
        url: request.url,
        domain: request.domain,
        ready: true,
        timestamp: Date.now()
      });
    }

    let pendingSave = null;
    if (tabId != null) {
      pendingSave = await this._getPendingSave(tabId);
      if (pendingSave && Date.now() - pendingSave.createdAt > 120000) {
        await this._clearPendingSave(tabId);
        pendingSave = null;
      }
    }

    // Refresh live vault status so the content script knows immediately whether to render the locked dot
    try {
      const statusResp = await this.nativeMessaging.getVaultStatus();
      if (statusResp?.success && statusResp.data?.status) {
        this.vaultState.status = statusResp.data.status;
        this._updateActionBadge(this.vaultState.status);
      }
    } catch (_) {
      this.vaultState.status = 'locked';
    }

    const effectiveVaultStatus = this.vaultState.status === 'unlocked' ? 'unlocked' : 'locked';

    console.log('[NexxPass Background] Content script ready for tab', tabId, 'domain:', request.domain, 'vaultStatus:', effectiveVaultStatus);
    sendResponse({
      received: true,
      pendingSave,
      vaultStatus: effectiveVaultStatus
    });
  }

  async _getPendingSaveMap() {
    try {
      const res = await chrome.storage.session?.get('pendingSaveByTab');
      return res?.pendingSaveByTab || {};
    } catch (_) {
      return {};
    }
  }

  async _getPendingSave(tabId) {
    if (tabId == null) return null;
    const map = await this._getPendingSaveMap();
    return map[String(tabId)] || null;
  }

  async _clearPendingSave(tabId) {
    if (tabId == null) return;
    try {
      const map = await this._getPendingSaveMap();
      delete map[String(tabId)];
      await chrome.storage.session?.set({ pendingSaveByTab: map });
    } catch (_) {
      // Ignore
    }
  }

  async _handleCapturePendingSave(tabId, request, sendResponse) {
    const capture = request.capture || {};
    let matchedCredential = null;
    let alreadySaved = false;

    try {
      const statusResp = await this.nativeMessaging.getVaultStatus();
      const isUnlocked = statusResp?.success && statusResp.data?.status === 'unlocked';

      if (
        (capture.recordType === 'login' || capture.recordType === 'authenticator') &&
        capture.domain &&
        isUnlocked
      ) {
        const searchResp = await this.nativeMessaging.searchCredentials(
          capture.domain,
          null,
          10,
          'login',
          { promptUnlock: false }
        );
        const creds = searchResp?.success ? (searchResp.data?.credentials || []) : [];
        if (creds.length > 0) {
          const submittedUser = (capture.username || '').trim().toLowerCase();
          matchedCredential =
            (submittedUser && creds.find(c => (c.username || '').trim().toLowerCase() === submittedUser)) ||
            creds[0];

          if (matchedCredential && capture.recordType === 'login' && !capture.totpSecret) {
            const fillResp = await this.nativeMessaging.fillCredential(
              matchedCredential.id,
              capture.domain
            );
            const existingUser = (fillResp?.data?.username || '').trim().toLowerCase();
            const existingPass = fillResp?.data?.password || '';
            if (
              fillResp?.success &&
              existingPass === (capture.password || '') &&
              (!submittedUser || existingUser === submittedUser)
            ) {
              alreadySaved = true;
            }
          }
        }
      }
    } catch (err) {
      console.warn('[NexxPass Background] Match lookup during capture failed:', err);
    }

    if (alreadySaved) {
      await this._clearPendingSave(tabId);
      sendResponse({ success: true, alreadySaved: true, matchedCredential: null });
      return;
    }

    const entry = {
      capture,
      matchedCredential,
      createdAt: Date.now()
    };

    if (tabId != null) {
      try {
        const map = await this._getPendingSaveMap();
        map[String(tabId)] = entry;
        await chrome.storage.session?.set({ pendingSaveByTab: map });
      } catch (_) {
        // Ignore
      }
    }

    sendResponse({ success: true, alreadySaved: false, matchedCredential });
  }

  /**
   * Handle: ping
   */
  async _handlePing(sendResponse) {
    try {
      const response = await this.nativeMessaging.ping();
      sendResponse(response);
    } catch (err) {
      sendResponse({
        success: false,
        error: {
          code: 'NEXXPASS_NOT_RUNNING',
          message: 'NexxPass is not running or not accessible'
        }
      });
    }
  }

  /**
   * Handle: getVaultStatus
   */
  async _handleGetVaultStatus(sendResponse) {
    try {
      const response = await this.nativeMessaging.getVaultStatus();
      const nextStatus =
        response?.success && response.data?.status === 'unlocked'
          ? 'unlocked'
          : 'locked';
      const changed = this.vaultState.status !== nextStatus;
      this.vaultState.status = nextStatus;
      this._updateActionBadge(nextStatus);
      if (changed) {
        this._broadcastVaultStatus(nextStatus);
      }
      sendResponse(response);
    } catch (err) {
      this.vaultState.status = 'locked';
      this._updateActionBadge('locked');
      this._broadcastVaultStatus('locked');
      sendResponse({
        success: false,
        error: {
          code: 'NATIVE_ERROR',
          message: err.message
        }
      });
    }
  }

  /**
   * Handle: unlockVault
   */
  async _handleUnlockVault(request, sendResponse) {
    try {
      const response = await this.nativeMessaging.unlockVault(
        request.reason || 'user_action',
        request.masterPassword || null
      );
      if (response.success) {
        this.vaultState.status = 'unlocked';
        this.vaultState.lastUpdate = Date.now();
        this._updateActionBadge('unlocked');
        this._broadcastVaultStatus('unlocked');
      } else {
        this.vaultState.status = 'locked';
        this._updateActionBadge('locked');
        this._broadcastVaultStatus('locked');
      }
      sendResponse(response);
    } catch (err) {
      this.vaultState.status = 'locked';
      this._updateActionBadge('locked');
      this._broadcastVaultStatus('locked');
      sendResponse({
        success: false,
        error: {
          code: 'NATIVE_ERROR',
          message: err.message
        }
      });
    }
  }

  /**
   * Handle: searchCredentials
   */
  async _handleSearchCredentials(request, sendResponse) {
    try {
      const { domain, query, limit, formKind, promptUnlock } = request;
      const response = await this.nativeMessaging.searchCredentials(
        domain,
        query,
        limit || 10,
        formKind || 'login',
        { promptUnlock: promptUnlock !== false }
      );
      sendResponse(response);
    } catch (err) {
      sendResponse({
        success: false,
        error: {
          code: 'NATIVE_ERROR',
          message: err.message
        }
      });
    }
  }

  /**
   * Handle: getCredentialForFill
   */
  async _handleGetCredentialForFill(request, sendResponse) {
    try {
      const { credentialId, domain } = request;
      const response = await this.nativeMessaging.fillCredential(credentialId, domain);
      
      // Clear password from memory after short delay
      if (response.success && response.data?.password) {
        setTimeout(() => {
          response.data.password = '';
        }, 100);
      }

      sendResponse(response);
    } catch (err) {
      sendResponse({
        success: false,
        error: {
          code: 'NATIVE_ERROR',
          message: err.message
        }
      });
    }
  }

  /**
   * Handle: saveCredential
   */
  async _handleSaveCredential(request, sendResponse) {
    try {
      const response = await this.nativeMessaging.saveCredential(request.credentialData);
      sendResponse(response);
    } catch (err) {
      sendResponse({
        success: false,
        error: {
          code: 'NATIVE_ERROR',
          message: err.message
        }
      });
    }
  }

  /**
   * Handle: generatePassword
   */
  async _handleGeneratePassword(request, sendResponse) {
    try {
      const response = await this.nativeMessaging.generatePassword(request.options);
      sendResponse(response);
    } catch (err) {
      sendResponse({
        success: false,
        error: {
          code: 'NATIVE_ERROR',
          message: err.message
        }
      });
    }
  }

  /**
   * Handle: getVaultMetadata
   */
  async _handleGetVaultMetadata(request, sendResponse) {
    try {
      const response = await this.nativeMessaging.getVaultMetadata(request.includeArchived);
      sendResponse(response);
    } catch (err) {
      sendResponse({
        success: false,
        error: {
          code: 'NATIVE_ERROR',
          message: err.message
        }
      });
    }
  }

  /**
   * Handle: showAutofillMenu
   */
  async _handleShowAutofillMenu(request, sender, sendResponse) {
    const formKind = request.formKind || 'login';
    console.log('[NexxPass Background] Showing autofill menu for domain:', request.domain, 'kind:', formKind);

    try {
      // Check live access & lock state first
      const statusResp = await this.nativeMessaging.getVaultStatus();
      const accessCode = statusResp?.error?.code || '';
      if (
        !statusResp?.success &&
        (accessCode === 'EXTENSION_REVOKED' ||
          accessCode === 'BROWSER_NOT_ALLOWED' ||
          accessCode === 'APPROVAL_REQUIRED' ||
          accessCode === 'EXTENSION_DISABLED')
      ) {
        this.vaultState.status = 'locked';
        this._updateActionBadge('locked');
        sendResponse({
          success: false,
          locked: false,
          accessBlocked: true,
          vaultStatus: 'locked',
          error: statusResp.error
        });
        return;
      }
      const isUnlocked = statusResp?.success && statusResp.data?.status === 'unlocked';
      if (!isUnlocked) {
        this.vaultState.status = 'locked';
        this._updateActionBadge('locked');
        this._broadcastVaultStatus('locked');
        sendResponse({
          success: false,
          locked: true,
          vaultStatus: 'locked',
          error: {
            code: 'VAULT_LOCKED',
            message: 'Vault is locked. Unlock NexxPass to access suggestions.'
          }
        });
        return;
      }

      if (this.vaultState.status !== 'unlocked') {
        this.vaultState.status = 'unlocked';
        this._updateActionBadge('unlocked');
        this._broadcastVaultStatus('unlocked');
      }

      // Search for credentials matching the domain and formKind
      const searchResponse = await this.nativeMessaging.searchCredentials(
        request.domain,
        null,
        15,
        formKind,
        { promptUnlock: false }
      );

      if (!searchResponse.success) {
        if (searchResponse.error?.code === 'VAULT_LOCKED') {
          this.vaultState.status = 'locked';
          this._updateActionBadge('locked');
          this._broadcastVaultStatus('locked');
        }
        sendResponse({
          success: false,
          locked: searchResponse.error?.code === 'VAULT_LOCKED',
          vaultStatus: this.vaultState.status,
          error: searchResponse.error
        });
        return;
      }

      const credentials = searchResponse.data?.credentials || [];
      let passkeys = [];

      if (formKind === 'login' || request.includePasskeys) {
        try {
          const tabUrl = sender?.url || sender?.tab?.url || '';
          let tabOrigin = '';
          let tabHost = '';
          if (tabUrl) {
            try {
              const parsed = new URL(tabUrl);
              tabOrigin = parsed.origin;
              tabHost = parsed.hostname;
            } catch (_) {}
          }
          const effectiveRpId = request.rpId || tabHost || request.domain;
          if (effectiveRpId && tabOrigin) {
            const pkResp = await this.nativeMessaging.send(
              'discoverPasskeys',
              {
                rpId: effectiveRpId,
                origin: tabOrigin,
                includeParentDomains: true,
              },
              { promptUnlock: false }
            );
            if (pkResp?.success && Array.isArray(pkResp.data?.passkeys)) {
              passkeys = pkResp.data.passkeys;
            }
          }
        } catch (_) {}
      }

      sendResponse({
        success: true,
        vaultStatus: 'unlocked',
        credentials,
        passkeys,
        formKind,
        mode: 'autofill-menu'
      });

    } catch (err) {
      sendResponse({
        success: false,
        error: {
          code: 'NATIVE_ERROR',
          message: err.message
        }
      });
    }
  }

  /**
   * Handle tab activation
   */
  _onTabActivated(activeInfo) {
    this._updateVaultStatus();
    const context = this.contextTabs.get(activeInfo.tabId);
    if (context) {
      console.log('[NexxPass Background] Tab activated:', context.domain);
    }
  }
}

// Initialize on service worker startup
const backgroundManager = new BackgroundManager();

// Keep service worker alive (prevent unload)
// Note: Chrome will keep it alive while extension is in use
if (chrome.alarms) {
  chrome.alarms.create('keepAlive', { periodInMinutes: 1 });
  chrome.alarms.onAlarm.addListener((alarm) => {
    if (alarm.name === 'keepAlive') {
      backgroundManager._updateVaultStatus();
    }
  });
}
