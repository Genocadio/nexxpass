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
    });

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

    // Check vault status periodically
    setInterval(() => this._updateVaultStatus(), 30000);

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
      const canvas = new OffscreenCanvas(size, size);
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

  /**
   * Update vault status periodically
   */
  async _updateVaultStatus() {
    try {
      const response = await this.nativeMessaging.getVaultStatus();
      if (response.success) {
        this.vaultState.status = response.data.status;
        this.vaultState.lastUpdate = Date.now();
        this._updateActionBadge(response.data.status);
        
        // Broadcast status to popup if open
        chrome.runtime.sendMessage({
          type: 'vaultStatusUpdate',
          status: response.data.status
        }).catch(() => {
          // Popup not open, ignore
        });
      }
    } catch (err) {
      console.warn('[NexxPass Background] Failed to update vault status:', err.message);
      this.vaultState.status = 'unknown';
      this._updateActionBadge('unknown');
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

        case 'unlockVault':
          await this._handleUnlockVault(request, sendResponse);
          break;

        case 'lockVault':
          await this.nativeMessaging._persistSessionKey?.(null);
          this.nativeMessaging.vaultStatus = 'locked';
          this.vaultState.status = 'locked';
          this._updateActionBadge('locked');
          sendResponse({ success: true });
          break;

        case 'searchCredentials':
          await this._handleSearchCredentials(request, sendResponse);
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

        case 'discoverPasskeys':
          sendResponse(await this.nativeMessaging.send('discoverPasskeys', { rpId: request.rpId }));
          break;

        case 'registerPasskey':
          sendResponse(await this.nativeMessaging.send('registerPasskey', {
            origin: request.origin,
            requestJson: request.requestJson
          }));
          break;

        case 'authenticatePasskey':
          sendResponse(await this.nativeMessaging.send('authenticatePasskey', {
            origin: request.origin,
            requestJson: request.requestJson,
            credentialId: request.credentialId
          }));
          break;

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

    console.log('[NexxPass Background] Content script ready for tab', tabId, 'domain:', request.domain);
    sendResponse({ received: true, pendingSave });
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
      if (
        capture.recordType === 'login' &&
        capture.domain &&
        this.nativeMessaging.vaultStatus === 'unlocked' &&
        this.nativeMessaging.sessionKey
      ) {
        const searchResp = await this.nativeMessaging.searchCredentials(capture.domain, null, 10);
        const creds = searchResp?.success ? (searchResp.data?.credentials || []) : [];
        if (creds.length > 0) {
          const submittedUser = (capture.username || '').trim().toLowerCase();
          matchedCredential =
            creds.find(c => (c.username || '').trim().toLowerCase() === submittedUser) ||
            creds[0];

          if (matchedCredential) {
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
   * Handle: unlockVault
   */
  async _handleUnlockVault(request, sendResponse) {
    try {
      const response = await this.nativeMessaging.unlockVault(request.reason || 'user_action');
      if (response.success) {
        this.vaultState.status = 'unlocked';
        this.vaultState.lastUpdate = Date.now();
        this._updateActionBadge('unlocked');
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
   * Handle: searchCredentials
   */
  async _handleSearchCredentials(request, sendResponse) {
    try {
      const { domain, query, limit } = request;
      const response = await this.nativeMessaging.searchCredentials(domain, query, limit);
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
    console.log('[NexxPass Background] Showing autofill menu for domain:', request.domain);

    try {
      // Search for credentials matching the domain
      const searchResponse = await this.nativeMessaging.searchCredentials(request.domain);

      if (!searchResponse.success) {
        sendResponse({
          success: false,
          error: searchResponse.error
        });
        return;
      }

      const credentials = searchResponse.data?.credentials || [];

      // Open popup with autofill menu
      const popupUrl = new URL('popup/popup.html', chrome.runtime.getURL('/'));
      popupUrl.searchParams.set('mode', 'autofill-menu');
      popupUrl.searchParams.set('domain', request.domain);
      popupUrl.searchParams.set('credentials', JSON.stringify(credentials));

      // For now, send credentials to popup via message
      // In production, you'd use a dedicated popup window or popover
      sendResponse({
        success: true,
        credentials: credentials,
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
