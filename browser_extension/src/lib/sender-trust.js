/**
 * Sender trust for background message handling.
 *
 * The background never takes a page's word for which site it is on. A content
 * script's site comes from the browser's own `sender` record, and a fill is only
 * served for an entry the extension itself just offered to that tab and frame
 * (a "fill grant"), so a compromised or confused frame cannot ask for an
 * arbitrary credential by id.
 *
 * Pure functions over plain data so they can be unit-tested outside a browser.
 */
// @ts-check
(function (root) {
  'use strict';

  /** Grant lifetime for entries shown in an in-page menu. */
  const MENU_GRANT_TTL_MS = 5 * 60 * 1000;
  /** Grant lifetime for an entry the user picked in the popup. */
  const POPUP_GRANT_TTL_MS = 30 * 1000;
  /** Key used for a grant that covers every frame of a tab (popup picks). */
  const ANY_FRAME = '*';

  /** Messages only the extension's own pages (popup, options) may send. */
  const EXTENSION_PAGE_ONLY = new Set([
    'searchCredentials',
    'getVaultMetadata',
    'getTotpCode',
    'lockVault',
    'authorizeFill'
  ]);

  /**
   * @param {MessageSenderLike | null | undefined} sender
   * @param {string} extensionBaseUrl chrome.runtime.getURL('')
   * @returns {boolean}
   */
  function isExtensionPageSender(sender, extensionBaseUrl) {
    if (!sender || !extensionBaseUrl) return false;
    const url = String(sender.url || '');
    if (!url.startsWith(extensionBaseUrl)) return false;
    // A content script's sender.url is the page's URL, so this only matches
    // extension pages. A tab showing an extension page is still ours.
    return true;
  }

  /**
   * The URL of the frame that sent the message, as the browser reports it.
   * about:blank / srcdoc frames inherit their creator's origin, which the
   * browser gives as `sender.origin`.
   * @param {MessageSenderLike | null | undefined} sender
   * @returns {URL | null} an http(s) URL, or null
   */
  function senderPageUrl(sender) {
    if (!sender) return null;
    const candidates = [sender.url, sender.origin];
    for (const raw of candidates) {
      if (!raw || raw === 'null') continue;
      try {
        const parsed = new URL(raw);
        if (parsed.protocol === 'http:' || parsed.protocol === 'https:') return parsed;
      } catch (_) {
        // try the next one
      }
    }
    return null;
  }

  /**
   * @param {MessageSenderLike | null | undefined} sender
   * @returns {string} lower-case host without a trailing dot, or ''
   */
  function senderHost(sender) {
    const url = senderPageUrl(sender);
    return url ? url.hostname.toLowerCase().replace(/\.+$/, '') : '';
  }

  /**
   * True when the sending frame has the same origin as its tab's top page.
   * @param {MessageSenderLike | null | undefined} sender
   * @returns {boolean}
   */
  function isSameOriginAsTop(sender) {
    if (!sender) return false;
    if (sender.frameId === 0 || sender.frameId == null) return true;
    const frameUrl = senderPageUrl(sender);
    if (!frameUrl || !sender.tab?.url) return false;
    try {
      return new URL(sender.tab.url).origin === frameUrl.origin;
    } catch (_) {
      return false;
    }
  }

  /**
   * @param {number | string} tabId
   * @param {number | string} frameId
   */
  function grantKey(tabId, frameId) {
    return `${tabId}:${frameId}`;
  }

  /**
   * Drops expired grants. Returns a new map.
   * @param {GrantMap | null | undefined} map
   * @param {number} now
   * @returns {GrantMap}
   */
  function pruneGrants(map, now) {
    /** @type {GrantMap} */
    const out = {};
    for (const [key, ids] of Object.entries(map || {})) {
      /** @type {Record<string, number>} */
      const kept = {};
      for (const [id, expiresAt] of Object.entries(ids || {})) {
        if (expiresAt > now) kept[id] = expiresAt;
      }
      if (Object.keys(kept).length) out[key] = kept;
    }
    return out;
  }

  /**
   * Grants fills of `credentialIds` to one frame of a tab (or every frame, with
   * ANY_FRAME). Returns a new map.
   * @param {GrantMap | null | undefined} map
   * @param {number | null | undefined} tabId
   * @param {number | string | null | undefined} frameId
   * @param {ReadonlyArray<unknown> | null | undefined} credentialIds
   * @param {number} now
   * @param {number} ttlMs
   * @returns {GrantMap}
   */
  function addGrants(map, tabId, frameId, credentialIds, now, ttlMs) {
    if (tabId == null) return pruneGrants(map, now);
    const out = pruneGrants(map, now);
    const key = grantKey(tabId, frameId == null ? 0 : frameId);
    /** @type {Record<string, number>} */
    const ids = { ...(out[key] || {}) };
    for (const id of credentialIds || []) {
      if (typeof id === 'string' && id) ids[id] = now + ttlMs;
    }
    if (Object.keys(ids).length) out[key] = ids;
    return out;
  }

  /**
   * How `credentialId` may be filled into this frame: 'frame' when that frame's
   * own menu offered it, 'tab' when the popup picked it for the tab, or null.
   * @param {GrantMap | null | undefined} map
   * @param {number | null | undefined} tabId
   * @param {number | null | undefined} frameId
   * @param {string | null | undefined} credentialId
   * @param {number} now
   * @returns {'frame' | 'tab' | null}
   */
  function findGrant(map, tabId, frameId, credentialId, now) {
    if (tabId == null || !credentialId) return null;
    const frameIds = map?.[grantKey(tabId, frameId == null ? 0 : frameId)];
    if (frameIds && frameIds[credentialId] > now) return 'frame';
    const tabIds = map?.[grantKey(tabId, ANY_FRAME)];
    if (tabIds && tabIds[credentialId] > now) return 'tab';
    return null;
  }

  /**
   * Drops every grant for a tab (closed or navigated). Returns a new map.
   * @param {GrantMap | null | undefined} map
   * @param {number} tabId
   * @returns {GrantMap}
   */
  function clearTabGrants(map, tabId) {
    /** @type {GrantMap} */
    const out = {};
    const prefix = `${tabId}:`;
    for (const [key, ids] of Object.entries(map || {})) {
      if (!key.startsWith(prefix)) out[key] = ids;
    }
    return out;
  }

  const api = {
    MENU_GRANT_TTL_MS,
    POPUP_GRANT_TTL_MS,
    ANY_FRAME,
    EXTENSION_PAGE_ONLY,
    isExtensionPageSender,
    senderPageUrl,
    senderHost,
    isSameOriginAsTop,
    pruneGrants,
    addGrants,
    findGrant,
    clearTabGrants
  };

  root.NexxPassSenderTrust = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(/** @type {any} */ (globalThis));
