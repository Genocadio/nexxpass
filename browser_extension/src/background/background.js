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
if (typeof globalThis.NexxPassSenderTrust === 'undefined' && typeof importScripts === 'function') {
  try {
    importScripts('../lib/sender-trust.js');
  } catch (err) {
    console.error('[NexxPass Background] Failed to import sender-trust.js:', err);
  }
}
const Trust = globalThis.NexxPassSenderTrust;

class BackgroundManager {
  constructor() {
    this.nativeMessaging = globalThis.nativeMessaging || null;
    this.vaultState = {
      status: 'unknown', // 'locked', 'unlocked', 'unknown'
      lastUpdate: null,
      sessionExpiry: null
    };
    this.contextTabs = new Map(); // Track form context per tab
    this._memoryTabFrames = {}; // Fallback map of tabId -> { frameId: { url } }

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
      this._clearTabFrames(tabId);
      this._updateFillGrants((map) => Trust.clearTabGrants(map, tabId));
      this._updateInlineSearchGrants((map) => Trust.clearTabGrants(map, tabId));
      this._updatePasskeyAttachGrants((map) => Trust.clearTabGrants(map, tabId));
    });

    // A top-level navigation ends every grant the old page held.
    chrome.tabs.onUpdated?.addListener((tabId, changeInfo) => {
      if (changeInfo?.url) {
        this._clearTabFrames(tabId);
        this._updateFillGrants((map) => Trust.clearTabGrants(map, tabId));
        this._updateInlineSearchGrants((map) => Trust.clearTabGrants(map, tabId));
        this._updatePasskeyAttachGrants((map) => Trust.clearTabGrants(map, tabId));
      }
    });

    if (chrome.alarms?.onAlarm) {
      chrome.alarms.onAlarm.addListener((alarm) => {
        if (alarm?.name === 'nexxpass-status-poll') {
          this._updateVaultStatus();
        } else if (alarm?.name === 'nexxpass-clipboard-clear') {
          this._executeClipboardClear();
        }
      });
    }

    // Manual fallback: right-click a field, or the keyboard shortcut.
    if (chrome.contextMenus?.onClicked) {
      chrome.runtime.onInstalled?.addListener(() => this._createContextMenus());
      chrome.runtime.onStartup?.addListener(() => this._createContextMenus());
      chrome.contextMenus.onClicked.addListener((info, tab) => this._onContextMenuClick(info, tab));
    }
    chrome.commands?.onCommand?.addListener((command, tab) => this._onCommand(command, tab));

    this._initialize();
  }

  _createContextMenus() {
    const editable = { contexts: ['editable'], documentUrlPatterns: ['http://*/*', 'https://*/*'] };
    chrome.contextMenus.removeAll(() => {
      chrome.contextMenus.create({ id: 'nexxpass', title: chrome.i18n.getMessage('extName'), ...editable });
      const item = (id, key) => chrome.contextMenus.create({
        id, parentId: 'nexxpass', title: chrome.i18n.getMessage(key), ...editable
      });
      item('nexxpass:fill', 'ctxShowSuggestions');
      chrome.contextMenus.create({ id: 'nexxpass:sep', parentId: 'nexxpass', type: 'separator', ...editable });
      item('nexxpass:use-username', 'ctxUseAsUsername');
      item('nexxpass:use-password', 'ctxUseAsPassword');
      item('nexxpass:forget-fields', 'ctxForgetFields');
    });
  }

  /** Sends the clicked menu item to the frame the user right-clicked in. */
  _onContextMenuClick(info, tab) {
    const action = String(info?.menuItemId || '').replace(/^nexxpass:/, '');
    if (!tab?.id || !['fill', 'use-username', 'use-password', 'forget-fields'].includes(action)) return;
    chrome.tabs.sendMessage(tab.id, { type: 'manualAction', action }, { frameId: info.frameId ?? 0 })
      .catch(() => {});
  }

  /** The shortcut goes to every frame; only the one with focus acts on it. */
  _onCommand(command, tab) {
    if (command !== 'fill-focused-field') return;
    const send = (tabId) => chrome.tabs.sendMessage(tabId, { type: 'manualAction', action: 'fill-focused' })
      .catch(() => {});
    if (tab?.id) {
      send(tab.id);
    } else {
      chrome.tabs.query({ active: true, currentWindow: true }).then(([t]) => t?.id && send(t.id));
    }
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
      ctx.fillStyle = '#DC2626';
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
    const fromExtensionPage = Trust.isExtensionPageSender(sender, chrome.runtime.getURL(''));
    console.log('[NexxPass Background] Message:', request?.type, fromExtensionPage ? '(extension page)' : '(content)');

    if (!fromExtensionPage && Trust.EXTENSION_PAGE_ONLY.has(request?.type)) {
      sendResponse({
        success: false,
        error: { code: 'FORBIDDEN_SENDER', message: 'This request is only accepted from the NexxPass popup.' }
      });
      return;
    }

    // Content scripts never choose the site they act for: the browser says.
    // Preserves non-default ports (e.g. localhost:3000) so local dev apps stay isolated.
    if (!fromExtensionPage && request && typeof request === 'object') {
      request.domain = Trust.senderHostWithPort(sender);
    }

    try {
      switch (request.type) {
        case 'contentScriptReady':
          await this._onContentScriptReady(sender.tab?.id, request, sendResponse, sender);
          break;

        case 'capturePendingSave':
          if (!request.domain) {
            sendResponse({ success: false, error: { code: 'INVALID_ORIGIN', message: 'Unknown page origin.' } });
            break;
          }
          if (request.capture && typeof request.capture === 'object') {
            request.capture.domain = request.domain;
            request.capture.url = Trust.senderPageUrl(sender)?.href || request.capture.url;
          }
          await this._handleCapturePendingSave(sender.tab?.id, request, sendResponse);
          break;

        case 'openPopup':
          // From the in-page menu's "Search vault…". Needs a browser that lets
          // an extension open its popup (Chrome 127+); otherwise the menu
          // tells the user to click the toolbar icon.
          try {
            await chrome.action.openPopup();
            sendResponse({ success: true });
          } catch (err) {
            sendResponse({ success: false, error: { code: 'UNSUPPORTED', message: err?.message || 'Cannot open the popup.' } });
          }
          break;

        case 'authorizeFill':
          await this._updateFillGrants((map) =>
            Trust.addGrants(map, request.tabId, Trust.ANY_FRAME, [request.credentialId], Date.now(), Trust.POPUP_GRANT_TTL_MS)
          );
          sendResponse({ success: true });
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

        case 'searchInlineVault':
          await this._handleInlineVaultSearch(request, sender, sendResponse);
          break;

        case 'fillCardAcrossFrames':
          await this._handleFillCardAcrossFrames(request, sender, sendResponse);
          break;

        case 'getTotpCode':
          try {
            sendResponse(await this.nativeMessaging.getTotpCode(request.credentialId, request.domain));
          } catch (err) {
            sendResponse({ success: false, error: { code: 'NATIVE_ERROR', message: err.message } });
          }
          break;

        case 'getCredentialForFill':
          if (fromExtensionPage) {
            await this._handleGetCredentialForFill(request, sendResponse);
          } else {
            await this._handleContentFill(request, sender, sendResponse);
          }
          break;

        case 'saveCredential':
          if (fromExtensionPage) {
            await this._handleSaveCredential(request, sendResponse);
          } else {
            await this._handleContentSave(request, sender, sendResponse);
          }
          break;

        case 'blockSite':
          // Only a page's own save banner blocks a site, and only its own:
          // `request.domain` was set from the sender above.
          if (fromExtensionPage || !request.domain) {
            sendResponse({ success: false, error: { code: 'FORBIDDEN_SENDER', message: 'Only a page can block its own site.' } });
          } else {
            await this._handleBlockSite(request, sendResponse);
          }
          break;

        case 'generatePassword':
          await this._handleGeneratePassword(request, sendResponse);
          break;

        case 'getVaultMetadata':
          await this._handleGetVaultMetadata(request, sendResponse);
          break;

        case 'showAutofillMenu':
          if (!request.domain) {
            sendResponse({ success: false, error: { code: 'INVALID_ORIGIN', message: 'Unknown page origin.' } });
            break;
          }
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
              {
                rpId: ctx.rpId,
                origin: ctx.origin,
                includeParentDomains: request.includeParentDomains === true
              },
              { promptUnlock: request.promptUnlock !== false }
            )
          );
          break;
        }

        case 'getPasskeyAttachTargets':
          await this._handleGetPasskeyAttachTargets(request, sender, sendResponse);
          break;

        case 'registerPasskey': {
          const ctx = this._resolveTrustedPasskeyContext(sender, null, request.requestJson);
          if (!ctx.ok) {
            sendResponse({ success: false, error: ctx.error });
            break;
          }
          let recordUuid;
          if (typeof request.recordUuid === 'string' && request.recordUuid.trim()) {
            const candidate = request.recordUuid.trim();
            await this._passkeyGrantQueue;
            const granted = Trust.findGrant(
              await this._getPasskeyAttachGrants(),
              sender?.tab?.id,
              sender?.frameId,
              candidate,
              Date.now()
            );
            if (granted !== 'frame') {
              sendResponse({
                success: false,
                error: { code: 'INVALID_PARAMS', message: 'Cannot attach passkey to that login from this page.' }
              });
              break;
            }
            recordUuid = candidate;
          }
          const normalizedReq = this._ensurePasskeyRequestRpId(request.requestJson, ctx.rpId, 'create');
          const regParams = {
            origin: ctx.origin,
            requestJson: normalizedReq
          };
          if (recordUuid) regParams.recordUuid = recordUuid;
          sendResponse(await this.nativeMessaging.send('registerPasskey', regParams));
          break;
        }

        case 'scheduleClipboardClear':
          await this._handleScheduleClipboardClear(request, sender, sendResponse);
          break;

        case 'getEmailAliasConfig':
          await this._handleGetEmailAliasConfig(sendResponse);
          break;

        case 'generateEmailAlias':
          await this._handleGenerateEmailAlias(request, sender, sendResponse);
          break;

        case 'authenticatePasskey': {
          const ctx = this._resolveTrustedPasskeyContext(sender, null, request.requestJson);
          if (!ctx.ok) {
            sendResponse({ success: false, error: ctx.error });
            break;
          }
          const normalizedReq = this._ensurePasskeyRequestRpId(request.requestJson, ctx.rpId, 'get');
          sendResponse(await this.nativeMessaging.send('authenticatePasskey', {
            origin: ctx.origin,
            requestJson: normalizedReq,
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

  _ensurePasskeyRequestRpId(requestJson, rpId, kind) {
    if (!requestJson || !rpId) return requestJson;
    try {
      const parsed = typeof requestJson === 'string' ? JSON.parse(requestJson) : requestJson;
      if (parsed && typeof parsed === 'object') {
        const pk = parsed.publicKey && typeof parsed.publicKey === 'object' ? parsed.publicKey : parsed;
        if (kind === 'create') {
          if (!pk.rp || typeof pk.rp !== 'object') pk.rp = {};
          if (!pk.rp.id) pk.rp.id = rpId;
        } else if (!pk.rpId) {
          pk.rpId = rpId;
        }
        return JSON.stringify(parsed);
      }
    } catch (_) {}
    return requestJson;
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
  async _onContentScriptReady(tabId, request, sendResponse, sender = null) {
    if (tabId != null) {
      this.contextTabs.set(tabId, {
        url: request.url,
        domain: request.domain,
        ready: true,
        timestamp: Date.now()
      });
      const frameUrl = Trust.senderPageUrl(sender)?.href;
      if (frameUrl) {
        const frameId = typeof sender?.frameId === 'number' ? sender.frameId : 0;
        await this._recordTabFrame(tabId, frameId, frameUrl);
      }
    }

    let pendingSave = null;
    if (tabId != null) {
      pendingSave = await this._getPendingSave(tabId);
      if (pendingSave && Date.now() - pendingSave.createdAt > 120000) {
        await this._clearPendingSave(tabId);
        pendingSave = null;
      }
      // Only offer it again on the site it was captured on.
      if (pendingSave && pendingSave.capture?.domain !== request.domain) {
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

  async _getTabFramesMap() {
    try {
      const res = await chrome.storage.session?.get('tabFramesByTab');
      return res?.tabFramesByTab || this._memoryTabFrames || {};
    } catch (_) {
      return this._memoryTabFrames || {};
    }
  }

  async _recordTabFrame(tabId, frameId, url) {
    if (tabId == null || !url) return;
    try {
      const map = await this._getTabFramesMap();
      const key = String(tabId);
      const frames = { ...(map[key] || {}) };
      frames[String(frameId)] = { url, at: Date.now() };
      map[key] = frames;
      this._memoryTabFrames = map;
      await chrome.storage.session?.set({ tabFramesByTab: map });
    } catch (_) {}
  }

  async _clearTabFrames(tabId) {
    if (tabId == null) return;
    try {
      const map = await this._getTabFramesMap();
      delete map[String(tabId)];
      this._memoryTabFrames = map;
      await chrome.storage.session?.set({ tabFramesByTab: map });
    } catch (_) {}
  }

  async _handleCapturePendingSave(tabId, request, sendResponse) {
    const capture = request.capture || {};
    let matchedCredential = null;
    let siteCredentials = [];
    let folders = [];
    let alreadySaved = false;

    try {
      const statusResp = await this.nativeMessaging.getVaultStatus();
      const isUnlocked = statusResp?.success && statusResp.data?.status === 'unlocked';

      if (isUnlocked) {
        try {
          const metaResp = await this.nativeMessaging.getVaultMetadata(false);
          if (metaResp?.success && Array.isArray(metaResp.data?.folders)) {
            folders = metaResp.data.folders
              .filter((f) => f?.uuid && f?.name)
              .map((f) => ({ uuid: String(f.uuid), name: String(f.name) }));
          }
        } catch (_) {}
      }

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
        siteCredentials = creds
          .filter((c) => c?.id)
          .map((c) => ({
            id: c.id,
            title: c.title || c.domain || capture.domain,
            username: c.username || ''
          }));
        if (creds.length > 0) {
          const submittedUser = (capture.username || '').trim().toLowerCase();
          if (submittedUser) {
            // A different username is a different account: offer "Save" (plus optional "Update").
            matchedCredential = creds.find(c => (c.username || '').trim().toLowerCase() === submittedUser) || null;
          } else if (creds.length === 1 || (!capture.generated && !capture.isPasswordChange)) {
            // No username on the page (second step of a sign-in, password reset,
            // or change form): when one login exists for this site, match it so
            // Update is offered immediately. With multiple logins on a reset/change
            // form, let the user pick which one to update or save as new.
            matchedCredential = creds[0];
          }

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
      sendResponse({ success: true, alreadySaved: true, matchedCredential: null, siteCredentials: [], folders: [] });
      return;
    }

    const updatableIds = matchedCredential?.id
      ? [matchedCredential.id]
      : siteCredentials.map((c) => c.id);

    const entry = {
      capture,
      matchedCredential,
      siteCredentials,
      folders,
      updatableIds,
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

    sendResponse({ success: true, alreadySaved: false, matchedCredential, siteCredentials, folders });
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
      // Extension pages only (the popup): it may copy an entry on a page with no site.
      const { credentialId, domain } = request;
      const response = await this.nativeMessaging.fillCredential(credentialId, domain, {
        unboundDomain: !domain
      });
      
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

  async _getFillGrants() {
    try {
      const res = await chrome.storage.session?.get('fillGrants');
      return res?.fillGrants || {};
    } catch (_) {
      return this._memoryFillGrants || {};
    }
  }

  /** Serialised read-modify-write of the grant map (kept in session storage so it survives worker sleep). */
  _updateFillGrants(mutate) {
    this._grantQueue = (this._grantQueue || Promise.resolve()).then(async () => {
      const next = mutate(await this._getFillGrants());
      this._memoryFillGrants = next;
      try {
        await chrome.storage.session?.set({ fillGrants: next });
      } catch (_) {
        // memory copy above is the fallback
      }
    }).catch((err) => console.warn('[NexxPass Background] Fill grant update failed:', err?.message));
    return this._grantQueue;
  }

  async _getInlineSearchGrants() {
    try {
      const res = await chrome.storage.session?.get('inlineSearchGrants');
      return res?.inlineSearchGrants || this._memoryInlineSearchGrants || {};
    } catch (_) {
      return this._memoryInlineSearchGrants || {};
    }
  }

  _updateInlineSearchGrants(mutate) {
    this._inlineGrantQueue = (this._inlineGrantQueue || Promise.resolve()).then(async () => {
      const next = mutate(await this._getInlineSearchGrants());
      this._memoryInlineSearchGrants = next;
      try {
        await chrome.storage.session?.set({ inlineSearchGrants: next });
      } catch (_) {}
    }).catch((err) => console.warn('[NexxPass Background] Inline grant update failed:', err?.message));
    return this._inlineGrantQueue;
  }

  async _getPasskeyAttachGrants() {
    try {
      const res = await chrome.storage.session?.get('passkeyAttachGrants');
      return res?.passkeyAttachGrants || this._memoryPasskeyAttachGrants || {};
    } catch (_) {
      return this._memoryPasskeyAttachGrants || {};
    }
  }

  _updatePasskeyAttachGrants(mutate) {
    this._passkeyGrantQueue = (this._passkeyGrantQueue || Promise.resolve()).then(async () => {
      const next = mutate(await this._getPasskeyAttachGrants());
      this._memoryPasskeyAttachGrants = next;
      try {
        await chrome.storage.session?.set({ passkeyAttachGrants: next });
      } catch (_) {}
    }).catch((err) => console.warn('[NexxPass Background] Passkey attach grant update failed:', err?.message));
    return this._passkeyGrantQueue;
  }

  /**
   * Lists existing site logins eligible to have a newly registered passkey
   * attached to them, and grants short-lived attach rights scoped to this frame.
   */
  async _handleGetPasskeyAttachTargets(request, sender, sendResponse) {
    const ctx = this._resolveTrustedPasskeyContext(sender, request.rpId, null);
    if (!ctx.ok) {
      sendResponse({ success: false, error: ctx.error });
      return;
    }
    try {
      const statusResp = await this.nativeMessaging.getVaultStatus();
      const isUnlocked = statusResp?.success && statusResp.data?.status === 'unlocked';
      if (!isUnlocked) {
        sendResponse({ success: true, locked: true, logins: [] });
        return;
      }
      const [searchResp, pkResp] = await Promise.all([
        this.nativeMessaging.searchCredentials(ctx.rpId, null, 10, 'login', { promptUnlock: false }),
        this.nativeMessaging.send(
          'discoverPasskeys',
          { rpId: ctx.rpId, origin: ctx.origin, includeParentDomains: true },
          { promptUnlock: false }
        ).catch(() => null)
      ]);
      const existingPkRecordIds = new Set(
        (pkResp?.success && Array.isArray(pkResp.data?.passkeys) ? pkResp.data.passkeys : [])
          .map((p) => p?.recordUuid)
          .filter(Boolean)
      );
      const creds = searchResp?.success && Array.isArray(searchResp.data?.credentials)
        ? searchResp.data.credentials
        : [];
      const logins = creds
        .filter((c) => c?.id && !c.hasPasskey && !existingPkRecordIds.has(c.id))
        .map((c) => ({
          id: c.id,
          title: c.title || c.domain || ctx.rpId,
          username: c.username || ''
        }));
      const ids = logins.map((l) => l.id);
      if (ids.length && sender?.tab?.id != null) {
        await this._updatePasskeyAttachGrants((map) =>
          Trust.addGrants(map, sender.tab.id, sender.frameId, ids, Date.now(), Trust.MENU_GRANT_TTL_MS)
        );
      }
      sendResponse({ success: true, logins });
    } catch (err) {
      sendResponse({ success: false, error: { code: 'NATIVE_ERROR', message: err.message } });
    }
  }

  /**
   * Schedules automatic clearing of a secret copied by the extension (popup or
   * content script). Uses both an MV3 alarm (survives worker sleep) and a
   * short unref'd timer for accurate 30s clearing while the worker is awake.
   */
  async _handleScheduleClipboardClear(request, sender, sendResponse) {
    let delaySec = 30;
    try {
      const res = await chrome.storage.local?.get?.('nexxpassClipboardClearSec');
      const stored = res?.nexxpassClipboardClearSec;
      if (typeof stored === 'number' && Number.isFinite(stored) && stored >= 0) {
        delaySec = stored;
      }
    } catch (_) {}
    if (typeof request.delaySec === 'number' && Number.isFinite(request.delaySec) && request.delaySec >= 0) {
      delaySec = Math.min(300, request.delaySec);
    }

    if (this._clipboardClearTimer) {
      clearTimeout(this._clipboardClearTimer);
      this._clipboardClearTimer = null;
    }
    try {
      chrome.alarms?.clear?.('nexxpass-clipboard-clear');
    } catch (_) {}

    if (delaySec <= 0) {
      sendResponse({ success: true, scheduled: false, delaySec: 0 });
      return;
    }

    try {
      chrome.alarms?.create?.('nexxpass-clipboard-clear', {
        delayInMinutes: Math.max(0.5, delaySec / 60)
      });
    } catch (_) {}

    const timer = setTimeout(() => {
      this._executeClipboardClear();
    }, delaySec * 1000);
    timer?.unref?.();
    this._clipboardClearTimer = timer;

    sendResponse({ success: true, scheduled: true, delaySec });
  }

  async _executeClipboardClear() {
    if (this._clipboardClearTimer) {
      clearTimeout(this._clipboardClearTimer);
      this._clipboardClearTimer = null;
    }
    try {
      chrome.alarms?.clear?.('nexxpass-clipboard-clear');
    } catch (_) {}
    try {
      const tabs = await chrome.tabs?.query?.({ active: true, lastFocusedWindow: true });
      const active = Array.isArray(tabs) ? tabs[0] : null;
      if (active?.id != null) {
        chrome.tabs?.sendMessage?.(active.id, { type: 'clearClipboard' })?.catch?.(() => {});
      }
    } catch (_) {}
  }

  /**
   * Returns only whether masked-email alias generation is configured and which
   * provider is active — never exposes API tokens to content scripts.
   */
  async _handleGetEmailAliasConfig(sendResponse) {
    try {
      const res = await chrome.storage.local?.get?.('nexxpassEmailAliasConfig');
      const cfg = res?.nexxpassEmailAliasConfig || {};
      const provider = typeof cfg.provider === 'string' ? cfg.provider : 'off';
      const customDomain = String(cfg.customDomain || '').trim().toLowerCase();
      const apiKey = String(cfg.apiKey || '').trim();
      const enabled =
        (provider === 'custom' && /^[a-z0-9.-]+\.[a-z]{2,}$/.test(customDomain)) ||
        (['simplelogin', 'addy', 'fastmail', 'duckduckgo'].includes(provider) && apiKey.length > 0);
      sendResponse({ success: true, enabled, provider: enabled ? provider : 'off' });
    } catch (_) {
      sendResponse({ success: true, enabled: false, provider: 'off' });
    }
  }

  /**
   * Creates a one-click masked / alias email for the browser-trusted host
   * using the configured provider (Custom catch-all, SimpleLogin, Addy.io,
   * Fastmail Masked Email, or DuckDuckGo Email Protection).
   */
  async _handleGenerateEmailAlias(request, sender, sendResponse) {
    const rawHost = Trust.senderHost(sender);
    if (!rawHost) {
      sendResponse({ success: false, error: { code: 'INVALID_ORIGIN', message: 'Unknown page origin.' } });
      return;
    }
    const cleanHost = rawHost.replace(/^www\./i, '');
    try {
      const res = await chrome.storage.local?.get?.('nexxpassEmailAliasConfig');
      const cfg = res?.nexxpassEmailAliasConfig || {};
      const provider = String(cfg.provider || 'off');
      const apiKey = String(cfg.apiKey || '').trim();
      const customDomain = String(cfg.customDomain || '').trim().toLowerCase().replace(/^@+/, '');

      if (provider === 'custom') {
        if (!/^[a-z0-9.-]+\.[a-z]{2,}$/.test(customDomain)) {
          sendResponse({ success: false, error: { code: 'ALIAS_CONFIG', message: 'Configure a valid custom alias domain in Settings.' } });
          return;
        }
        const slug = cleanHost.split('.')[0].replace(/[^a-z0-9]/g, '').slice(0, 14) || 'site';
        const bytes = new Uint8Array(3);
        if (typeof crypto !== 'undefined' && typeof crypto.getRandomValues === 'function') {
          crypto.getRandomValues(bytes);
        } else {
          for (let i = 0; i < bytes.length; i++) bytes[i] = Math.floor(Math.random() * 256);
        }
        const suffix = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
        sendResponse({ success: true, email: `${slug}-${suffix}@${customDomain}`, provider });
        return;
      }

      if (!apiKey) {
        sendResponse({ success: false, error: { code: 'ALIAS_CONFIG', message: 'Add an API token for your alias provider in Settings.' } });
        return;
      }

      let email = '';
      if (provider === 'simplelogin') {
        const resp = await fetch(
          `https://app.simplelogin.io/api/alias/random/new?hostname=${encodeURIComponent(cleanHost)}`,
          {
            method: 'POST',
            headers: { Authentication: apiKey, 'Content-Type': 'application/json' },
            body: JSON.stringify({ note: `Created by NexxPass for ${cleanHost}` })
          }
        );
        const data = await resp.json().catch(() => ({}));
        if (!resp.ok || !data?.alias) {
          throw new Error(data?.error || `SimpleLogin error (${resp.status})`);
        }
        email = String(data.alias);
      } else if (provider === 'addy') {
        const domain = customDomain || 'anonaddy.me';
        const resp = await fetch('https://app.addy.io/api/v1/aliases', {
          method: 'POST',
          headers: {
            Authorization: `Bearer ${apiKey}`,
            'Content-Type': 'application/json',
            'X-Requested-With': 'XMLHttpRequest'
          },
          body: JSON.stringify({ domain, description: cleanHost })
        });
        const data = await resp.json().catch(() => ({}));
        if (!resp.ok || !data?.data?.email) {
          throw new Error(data?.message || `Addy.io error (${resp.status})`);
        }
        email = String(data.data.email);
      } else if (provider === 'fastmail') {
        const sessResp = await fetch('https://api.fastmail.com/jmap/session', {
          headers: { Authorization: `Bearer ${apiKey}` }
        });
        const sess = await sessResp.json().catch(() => ({}));
        const accountId = sess?.primaryAccounts?.['https://www.fastmail.com/dev/maskedemail'];
        if (!sessResp.ok || !sess?.apiUrl || !accountId) {
          throw new Error('Fastmail masked email session failed.');
        }
        const createResp = await fetch(sess.apiUrl, {
          method: 'POST',
          headers: {
            Authorization: `Bearer ${apiKey}`,
            'Content-Type': 'application/json'
          },
          body: JSON.stringify({
            using: ['urn:ietf:params:jmap:core', 'https://www.fastmail.com/dev/maskedemail'],
            methodCalls: [[
              'MaskedEmail/set',
              {
                accountId,
                create: {
                  a1: {
                    state: 'enabled',
                    forDomain: `https://${cleanHost}`,
                    description: `Created by NexxPass for ${cleanHost}`
                  }
                }
              },
              '0'
            ]]
          })
        });
        const jmap = await createResp.json().catch(() => ({}));
        const created = jmap?.methodResponses?.[0]?.[1]?.created?.a1;
        if (!createResp.ok || !created?.email) {
          throw new Error('Fastmail could not create a masked email.');
        }
        email = String(created.email);
      } else if (provider === 'duckduckgo') {
        const resp = await fetch('https://quack.duckduckgo.com/api/email/addresses', {
          method: 'POST',
          headers: { Authorization: `Bearer ${apiKey}` }
        });
        const data = await resp.json().catch(() => ({}));
        if (!resp.ok || !data?.address) {
          throw new Error(data?.error || `DuckDuckGo error (${resp.status})`);
        }
        email = `${data.address}@duck.com`;
      } else {
        sendResponse({ success: false, error: { code: 'ALIAS_DISABLED', message: 'Email alias provider is turned off.' } });
        return;
      }

      sendResponse({ success: true, email, provider });
    } catch (err) {
      sendResponse({
        success: false,
        error: { code: 'ALIAS_ERROR', message: err?.message || 'Could not create masked email.' }
      });
    }
  }

  /**
   * Bounded inline cross-vault search invoked from the in-page popover after
   * the user clicks "Search vault…". Requires a non-empty query, returns at
   * most 8 metadata-only rows (never secrets), and grants short-lived fills
   * scoped to this exact tab + frame.
   */
  async _handleInlineVaultSearch(request, sender, sendResponse) {
    const tabId = sender?.tab?.id;
    const query = typeof request.query === 'string' ? request.query.trim() : '';
    if (!request.domain || tabId == null) {
      sendResponse({ success: false, error: { code: 'INVALID_ORIGIN', message: 'Unknown page origin.' } });
      return;
    }
    if (!query || query.length > 64) {
      sendResponse({ success: true, credentials: [] });
      return;
    }
    try {
      const statusResp = await this.nativeMessaging.getVaultStatus();
      const isUnlocked = statusResp?.success && statusResp.data?.status === 'unlocked';
      if (!isUnlocked) {
        sendResponse({ success: false, locked: true, error: { code: 'VAULT_LOCKED', message: 'Vault is locked.' } });
        return;
      }
      const searchResp = await this.nativeMessaging.searchCredentials(
        null,
        query,
        8,
        'any',
        { promptUnlock: false }
      );
      if (!searchResp?.success) {
        sendResponse(searchResp || { success: false, error: { code: 'NATIVE_ERROR', message: 'Search failed.' } });
        return;
      }
      const raw = Array.isArray(searchResp.data?.credentials) ? searchResp.data.credentials.slice(0, 8) : [];
      const credentials = raw.map((c) => ({
        id: c.id,
        recordType: c.recordType || 'login',
        title: c.title || c.domain || '',
        username: c.username || '',
        email: c.email || '',
        fullName: c.fullName || '',
        domain: c.domain || '',
        folderName: c.folderName || '',
        cardBrand: c.cardBrand || '',
        cardLast4: c.cardLast4 || c.last4 || '',
        hasTotp: Boolean(c.hasTotp || c.totpCode),
        scheme: c.scheme || ''
      }));
      const ids = credentials.map((c) => c.id).filter(Boolean);
      const now = Date.now();
      await this._updateFillGrants((map) =>
        Trust.addGrants(map, tabId, sender.frameId, ids, now, Trust.MENU_GRANT_TTL_MS)
      );
      await this._updateInlineSearchGrants((map) =>
        Trust.addGrants(map, tabId, sender.frameId, ids, now, Trust.MENU_GRANT_TTL_MS)
      );
      sendResponse({ success: true, credentials });
    } catch (err) {
      sendResponse({ success: false, error: { code: 'NATIVE_ERROR', message: err.message } });
    }
  }

  /**
   * Coordinates cross-iframe payment card autofill (Stripe Elements, Braintree
   * Hosted Fields, Adyen, Shopify, etc.) after a trusted card pick in one frame.
   * Only frames same-origin with the top page, same-origin with the clicked
   * payment frame, or hosted on a verified HTTPS payment gateway receive fields.
   */
  async _handleFillCardAcrossFrames(request, sender, sendResponse) {
    const tabId = sender?.tab?.id;
    const sourceFrameId = typeof sender?.frameId === 'number' ? sender.frameId : 0;
    const credentialId = typeof request.credentialId === 'string' ? request.credentialId : '';
    if (!request.domain || tabId == null || !credentialId) {
      sendResponse({ success: false, error: { code: 'INVALID_ORIGIN', message: 'Unknown page origin.' } });
      return;
    }
    await this._grantQueue;
    const grant = Trust.findGrant(await this._getFillGrants(), tabId, sourceFrameId, credentialId, Date.now());
    if (!grant) {
      sendResponse({ success: false, error: { code: 'FILL_NOT_OFFERED', message: 'Pick this card from NexxPass to fill it.' } });
      return;
    }
    try {
      const response = await this.nativeMessaging.fillCredential(credentialId, request.domain);
      if (!response?.success || response.data?.recordType !== 'card') {
        sendResponse({ success: false, error: response?.error || { code: 'NOT_A_CARD', message: 'Selected item is not a payment card.' } });
        return;
      }
      const d = response.data;
      const cardPayload = {
        recordType: 'card',
        cardholderName: d.cardholderName || '',
        cardNumber: d.cardNumber || '',
        expMonth: d.expMonth ?? null,
        expYear: d.expYear ?? null,
        cardCode: d.cardCode || '',
        cardBrand: d.cardBrand || ''
      };
      const topUrl = sender?.tab?.url || '';
      const sourceUrl = Trust.senderPageUrl(sender)?.href || '';
      const framesMap = (await this._getTabFramesMap())[String(tabId)] || {};
      const sentFrames = [];
      for (const [fidStr, info] of Object.entries(framesMap)) {
        const fid = Number(fidStr);
        if (!Number.isInteger(fid) || fid === sourceFrameId) continue;
        if (!Trust.isCardFrameTargetAllowed(info?.url, topUrl, sourceUrl)) continue;
        sentFrames.push(fid);
        chrome.tabs?.sendMessage?.(tabId, { type: 'fillCardFrame', card: cardPayload }, { frameId: fid })
          ?.catch?.(() => {});
      }
      sendResponse({ success: true, filledFrames: sentFrames.length });
    } catch (err) {
      sendResponse({ success: false, error: { code: 'NATIVE_ERROR', message: err.message } });
    }
  }

  /**
   * Handle: getCredentialForFill from a content script.
   * Served only for an entry the extension just offered to this tab: the
   * frame's own menu, or the user's pick in the popup.
   */
  async _handleContentFill(request, sender, sendResponse) {
    const tabId = sender?.tab?.id;
    const credentialId = typeof request.credentialId === 'string' ? request.credentialId : '';
    if (!request.domain || tabId == null || !credentialId) {
      sendResponse({ success: false, error: { code: 'INVALID_ORIGIN', message: 'Unknown page origin.' } });
      return;
    }
    await this._grantQueue;
    await this._inlineGrantQueue;
    const now = Date.now();
    const grant = Trust.findGrant(await this._getFillGrants(), tabId, sender.frameId, credentialId, now);
    if (!grant) {
      sendResponse({ success: false, error: { code: 'FILL_NOT_OFFERED', message: 'Pick this item from NexxPass to fill it.' } });
      return;
    }
    const fromInlineSearch =
      grant === 'frame' &&
      Boolean(Trust.findGrant(await this._getInlineSearchGrants(), tabId, sender.frameId, credentialId, now));
    try {
      const response = fromInlineSearch
        ? await this.nativeMessaging.fillCredential(credentialId, '', { unboundDomain: true })
        : await this.nativeMessaging.fillCredential(credentialId, request.domain);
      const recordType = response?.data?.recordType;
      // Cards and identities have no site binding, so a popup pick only fills
      // them into frames of the page the user is looking at, not into a
      // third-party frame embedded in it.
      if (
        response?.success &&
        grant === 'tab' &&
        (recordType === 'card' || recordType === 'identity') &&
        !Trust.isSameOriginAsTop(sender)
      ) {
        sendResponse({ success: false, error: { code: 'CROSS_ORIGIN_FRAME', message: 'Not filled into an embedded frame.' } });
        return;
      }
      if (response?.success) this._noteLastUsed(request.domain, credentialId);
      sendResponse(response);
    } catch (err) {
      sendResponse({ success: false, error: { code: 'NATIVE_ERROR', message: err.message } });
    }
  }

  /** Remembers the entry last filled on a site (this browser session only). */
  async _noteLastUsed(host, credentialId) {
    try {
      const res = await chrome.storage.session?.get('lastUsedByHost');
      const map = res?.lastUsedByHost || {};
      map[host] = credentialId;
      await chrome.storage.session?.set({ lastUsedByHost: map });
    } catch (_) {
      // ordering hint only
    }
  }

  async _lastUsedFor(host) {
    try {
      const res = await chrome.storage.session?.get('lastUsedByHost');
      return res?.lastUsedByHost?.[host] || null;
    } catch (_) {
      return null;
    }
  }

  /**
   * Handle: saveCredential from a content script's save banner.
   * Saves what the background captured for this tab, for the sender's own
   * site; the only existing entry it may update is the one it matched.
   */
  async _handleContentSave(request, sender, sendResponse) {
    const tabId = sender?.tab?.id;
    const pending = await this._getPendingSave(tabId);
    if (!pending?.capture || !request.domain) {
      sendResponse({ success: false, error: { code: 'NO_PENDING_SAVE', message: 'Nothing to save on this page.' } });
      return;
    }
    if ((pending.capture.domain || '') !== request.domain) {
      sendResponse({ success: false, error: { code: 'DOMAIN_MISMATCH', message: 'Save request does not match this page.' } });
      return;
    }
    const payload = { ...pending.capture };
    const reqData = request.credentialData || {};
    const requestedExisting = reqData.existingId;
    if (requestedExisting) {
      const allowedIds = Array.isArray(pending.updatableIds)
        ? pending.updatableIds
        : (pending.matchedCredential?.id ? [pending.matchedCredential.id] : []);
      if (!allowedIds.includes(requestedExisting)) {
        sendResponse({ success: false, error: { code: 'INVALID_PARAMS', message: 'Cannot update that item from this page.' } });
        return;
      }
      payload.existingId = requestedExisting;
    }
    // Safe inline edits from the save/update banner (password, domain and URL
    // always remain strictly bound to pending.capture).
    if (typeof reqData.editedTitle === 'string') {
      const cleanTitle = reqData.editedTitle.trim().slice(0, 120);
      if (cleanTitle) {
        payload.title = cleanTitle;
        payload.editedTitle = true;
      }
    }
    if (typeof reqData.editedUsername === 'string' && (!requestedExisting || !payload.username)) {
      payload.username = reqData.editedUsername.trim().slice(0, 256);
    }
    if (typeof reqData.folderUuid === 'string' && reqData.folderUuid.trim()) {
      const allowedFolders = Array.isArray(pending.folders) ? pending.folders.map((f) => f.uuid) : [];
      if (allowedFolders.includes(reqData.folderUuid.trim())) {
        payload.folderUuid = reqData.folderUuid.trim();
      }
    }
    await this._handleSaveCredential({ credentialData: payload }, sendResponse);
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
   * Handle: blockSite from a content script's save banner.
   */
  async _handleBlockSite(request, sendResponse) {
    try {
      sendResponse(await this.nativeMessaging.blockSite(request.domain));
    } catch (err) {
      sendResponse({ success: false, error: { code: 'NATIVE_ERROR', message: err.message } });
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

      const credentials = (searchResponse.data?.credentials || []).map((c) => (c ? { ...c } : c));
      // The app ranks the entry last used on this site first and tags it
      // lastUsed. An older app does not: this browser session's memory then
      // does the same.
      const lastUsed = credentials.some((c) => c?.lastUsed) ? null : await this._lastUsedFor(request.domain);
      const lastIdx = lastUsed ? credentials.findIndex((c) => c?.id === lastUsed) : -1;
      if (lastIdx >= 0) {
        const [picked] = credentials.splice(lastIdx, 1);
        picked.lastUsed = true;
        credentials.unshift(picked);
      }
      await this._updateFillGrants((map) =>
        Trust.addGrants(
          map,
          sender?.tab?.id,
          sender?.frameId,
          credentials.map((c) => c?.id),
          Date.now(),
          Trust.MENU_GRANT_TTL_MS
        )
      );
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
