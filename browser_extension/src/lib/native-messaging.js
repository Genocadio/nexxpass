/**
 * NexxPass Native Messaging Client
 * 
 * Handles communication with the NexxPass desktop application via
 * Chrome/Firefox native messaging API. Includes HMAC-SHA256 authentication,
 * request tracking, and error handling.
 */

const NATIVE_HOST = 'com.nexxserve.nexxpass';
const PROTOCOL_VERSION = '1.0';
const MESSAGE_TIMEOUT = 30000; // 30 seconds
const SIGNATURE_ALGORITHM = 'HMAC-SHA256';

/**
 * Manages native messaging connection and request lifecycle
 */
class NativeMessagingClient {
  constructor() {
    this.sessionKey = null;
    this._ipcAesKey = null; // Non-extractable ephemeral AES-256-GCM CryptoKey (RAM only)
    this._handshakePromise = null;
    this.vaultStatus = 'unknown'; // 'locked', 'unlocked', 'unknown'
    this.lastUnlockTime = null;
    this.isAvailable = false;
    this.pendingRequests = new Map();
    
    // Attempt initial health check
    this._checkAvailability();
  }

  /**
   * Check if NexxPass is available and responding
   */
  async _checkAvailability() {
    try {
      const response = await this.ping();
      this.isAvailable = response.success;
      this.vaultStatus = response.data?.vaultStatus || 'unknown';
    } catch (err) {
      console.warn('[NexxPass] Native host not available:', err.message);
      this.isAvailable = false;
      this.vaultStatus = 'unknown';
    }
  }

  /**
   * Check availability periodically
   */
  startHealthCheck(intervalMs = 30000) {
    setInterval(() => this._checkAvailability(), intervalMs);
  }

  async _persistSessionKey(key) {
    this.sessionKey = key || null;
    try {
      if (typeof chrome !== 'undefined' && chrome.storage?.session) {
        if (this.sessionKey) {
          await chrome.storage.session.set({ nxpSessionKey: this.sessionKey });
        } else {
          await chrome.storage.session.remove('nxpSessionKey');
        }
      }
    } catch (_) {
      // Ignore storage errors in non-extension contexts
    }
  }

  async _restoreSessionKey() {
    if (this.sessionKey) return this.sessionKey;
    try {
      if (typeof chrome !== 'undefined' && chrome.storage?.session) {
        const res = await chrome.storage.session.get('nxpSessionKey');
        if (res?.nxpSessionKey) {
          this.sessionKey = res.nxpSessionKey;
        }
      }
    } catch (_) {
      // Ignore
    }
    return this.sessionKey;
  }

  async _getOrCreatePairingKey() {
    if (this.clientPairingKey) return this.clientPairingKey;
    try {
      if (typeof chrome !== 'undefined' && chrome.storage?.local) {
        const res = await chrome.storage.local.get('nxpClientPairingKey');
        if (res?.nxpClientPairingKey) {
          this.clientPairingKey = res.nxpClientPairingKey;
          return this.clientPairingKey;
        }
      }
    } catch (_) {}

    const raw = new Uint8Array(32);
    crypto.getRandomValues(raw);
    let binary = '';
    for (let i = 0; i < raw.length; i++) {
      binary += String.fromCharCode(raw[i]);
    }
    this.clientPairingKey = btoa(binary);
    try {
      if (typeof chrome !== 'undefined' && chrome.storage?.local) {
        await chrome.storage.local.set({ nxpClientPairingKey: this.clientPairingKey });
      }
    } catch (_) {}
    return this.clientPairingKey;
  }

  async _unwrapEncryptedSessionKey(encryptedB64, pairingKeyB64, pairingNonce) {
    const encBytes = this._base64ToBytes(encryptedB64);
    const keyBytes = this._base64ToBytes(pairingKeyB64);
    const nonceBytes = new TextEncoder().encode(String(pairingNonce || ''));
    const combined = new Uint8Array(keyBytes.length + nonceBytes.length);
    combined.set(keyBytes, 0);
    combined.set(nonceBytes, keyBytes.length);
    const maskBuffer = await crypto.subtle.digest('SHA-256', combined);
    const mask = new Uint8Array(maskBuffer);
    const plain = new Uint8Array(encBytes.length);
    for (let i = 0; i < encBytes.length; i++) {
      plain[i] = encBytes[i] ^ mask[i % mask.length];
    }
    let binary = '';
    for (let i = 0; i < plain.length; i++) {
      binary += String.fromCharCode(plain[i]);
    }
    return btoa(binary);
  }

  /**
   * Establish an ephemeral X25519 ECDH + HKDF-SHA256 + AES-256-GCM encrypted IPC channel.
   * Private X25519 and derived AES keys stay non-extractable in Web Crypto memory (forward secrecy).
   */
  async _ensureEncryptedChannel() {
    if (this._ipcAesKey) return this._ipcAesKey;
    if (this._handshakePromise) return this._handshakePromise;

    this._handshakePromise = (async () => {
      const keyPair = await crypto.subtle.generateKey(
        { name: 'X25519' },
        false,
        ['deriveBits']
      );
      const rawClientPub = new Uint8Array(
        await crypto.subtle.exportKey('raw', keyPair.publicKey)
      );
      const handshakeMsg = {
        version: PROTOCOL_VERSION,
        id: this._generateUUID(),
        action: 'handshake',
        params: {
          clientPublicKey: this._bytesToBase64(rawClientPub)
        },
        timestamp: Date.now(),
        nonce: this._generateNonce(),
        signature: ''
      };
      const resp = await this._sendAndWait(handshakeMsg, MESSAGE_TIMEOUT);
      if (!resp?.success || !resp.data?.serverPublicKey || !resp.data?.hkdfSalt) {
        const err = new Error(resp?.error?.message || 'IPC encryption handshake failed');
        err.code = resp?.error?.code || 'HANDSHAKE_FAILED';
        err.response = resp;
        throw err;
      }

      const serverPubBytes = this._base64ToBytes(resp.data.serverPublicKey);
      const serverPubKey = await crypto.subtle.importKey(
        'raw',
        serverPubBytes,
        { name: 'X25519' },
        false,
        []
      );
      const sharedBits = await crypto.subtle.deriveBits(
        { name: 'X25519', public: serverPubKey },
        keyPair.privateKey,
        256
      );
      const hkdfKey = await crypto.subtle.importKey(
        'raw',
        sharedBits,
        'HKDF',
        false,
        ['deriveKey']
      );
      const aesKey = await crypto.subtle.deriveKey(
        {
          name: 'HKDF',
          hash: 'SHA-256',
          salt: this._base64ToBytes(resp.data.hkdfSalt),
          info: new TextEncoder().encode('nexxpass-ipc-v2')
        },
        hkdfKey,
        { name: 'AES-GCM', length: 256 },
        false,
        ['encrypt', 'decrypt']
      );
      this._ipcAesKey = aesKey;
      return aesKey;
    })();

    try {
      return await this._handshakePromise;
    } finally {
      this._handshakePromise = null;
    }
  }

  async _encryptIpcPayload(aesKey, obj, aadString) {
    const iv = new Uint8Array(12);
    crypto.getRandomValues(iv);
    const plaintext = new TextEncoder().encode(JSON.stringify(obj || {}));
    const aad = new TextEncoder().encode(aadString);
    const sealed = new Uint8Array(
      await crypto.subtle.encrypt(
        { name: 'AES-GCM', iv, additionalData: aad, tagLength: 128 },
        aesKey,
        plaintext
      )
    );
    const ct = sealed.slice(0, sealed.length - 16);
    const tag = sealed.slice(sealed.length - 16);
    return {
      iv: this._bytesToBase64(iv),
      ct: this._bytesToBase64(ct),
      tag: this._bytesToBase64(tag)
    };
  }

  async _decryptIpcPayload(aesKey, encrypted, aadString) {
    const iv = this._base64ToBytes(encrypted.iv);
    const ct = this._base64ToBytes(encrypted.ct);
    const tag = this._base64ToBytes(encrypted.tag);
    const combined = new Uint8Array(ct.length + tag.length);
    combined.set(ct, 0);
    combined.set(tag, ct.length);
    const aad = new TextEncoder().encode(aadString);
    const plainBuf = await crypto.subtle.decrypt(
      { name: 'AES-GCM', iv, additionalData: aad, tagLength: 128 },
      aesKey,
      combined
    );
    return JSON.parse(new TextDecoder().decode(plainBuf));
  }

  /**
   * Send a message to the native host with E2E AES-256-GCM encryption + HMAC-SHA256 authentication
   * @param {string} action - Action name (e.g., 'searchCredentials')
   * @param {object} params - Action parameters
   * @param {object} options - Request options (timeout, noAuth, etc.)
   * @returns {Promise<object>} Response data
   */
  async send(action, params = {}, options = {}, _retried = false) {
    const {
      timeout = MESSAGE_TIMEOUT,
      noAuth = false,  // Skip HMAC for ping/health checks
      promptUnlock = true,
    } = options;

    const needsAuth = !noAuth && action !== 'unlockVault' && action !== 'lockVault';
    if (needsAuth) {
      await this._restoreSessionKey();
      if (!this.sessionKey) {
        if (!promptUnlock) {
          const statusResp = await this.getVaultStatus();
          if (!statusResp?.success || statusResp.data?.status !== 'unlocked') {
            return {
              success: false,
              error: {
                code: 'VAULT_LOCKED',
                message: 'NexxPass vault is locked. Click Unlock to access credentials.'
              }
            };
          }
        }
        const unlockResult = await this.unlockVault('auth_request');
        if (!unlockResult.success || !this.sessionKey) {
          return unlockResult;
        }
      }
    }

    const encryptBody = !['ping', 'handshake', 'getVaultStatus', 'lockVault', 'requestAccess'].includes(action);
    let aesKey = null;
    if (encryptBody) {
      try {
        aesKey = await this._ensureEncryptedChannel();
      } catch (err) {
        if (err?.response) return err.response;
        throw err;
      }
    }

    const id = this._generateUUID();
    const timestamp = Date.now();
    const nonce = this._generateNonce();

    const message = {
      version: PROTOCOL_VERSION,
      id,
      action,
      params: encryptBody ? {} : params,
      timestamp,
      nonce,
      signature: ''
    };

    if (encryptBody && aesKey) {
      message.encryptedParams = await this._encryptIpcPayload(
        aesKey,
        params,
        `${id}|${action}|${timestamp}|${nonce}`
      );
    }

    // Add HMAC signature if sessionKey is available and auth is required
    if (this.sessionKey && needsAuth) {
      message.signature = await this._signMessage(message);
    }

    const response = await this._sendAndWait(message, timeout);

    if (
      !_retried &&
      encryptBody &&
      response?.success === false &&
      response.error?.code === 'HANDSHAKE_REQUIRED'
    ) {
      this._ipcAesKey = null;
      return this.send(action, params, options, true);
    }

    if (
      !_retried &&
      needsAuth &&
      response?.success === false &&
      ['SESSION_REQUIRED', 'MISSING_SIGNATURE', 'INVALID_SIGNATURE'].includes(response.error?.code)
    ) {
      await this._persistSessionKey(null);
      if (!promptUnlock) {
        const statusResp = await this.getVaultStatus();
        if (!statusResp?.success || statusResp.data?.status !== 'unlocked') {
          return {
            success: false,
            error: {
              code: 'VAULT_LOCKED',
              message: 'NexxPass vault is locked. Click Unlock to access credentials.'
            }
          };
        }
      }
      const unlockResult = await this.unlockVault('reauth_request');
      if (unlockResult.success && this.sessionKey) {
        return this.send(action, params, options, true);
      }
      return unlockResult;
    }

    if (response?.success && response.encryptedData && aesKey) {
      try {
        response.data = await this._decryptIpcPayload(
          aesKey,
          response.encryptedData,
          `${id}|${action}`
        );
        delete response.encryptedData;
      } catch (err) {
        this._ipcAesKey = null;
        return {
          success: false,
          error: {
            code: 'DECRYPT_FAILED',
            message: 'Failed to decrypt native host response.'
          }
        };
      }
    }

    return response;
  }

  /**
   * ping - Health check (no auth required)
   */
  async ping() {
    return this.send('ping', {}, { noAuth: true });
  }

  /**
   * requestAccess - Explicitly ask NexxPass desktop app to approve/re-enable this browser
   */
  async requestAccess() {
    const clientPairingKey = await this._getOrCreatePairingKey();
    const pairingNonce = this._generateNonce();
    return this.send(
      'requestAccess',
      { clientPairingKey, pairingNonce },
      { noAuth: true, timeout: 60000 }
    );
  }

  /**
   * lockVault - Lock desktop vault and clear extension session & ephemeral IPC key
   */
  async lockVault() {
    await this._persistSessionKey(null);
    this._ipcAesKey = null;
    this.vaultStatus = 'locked';
    clearTimeout(this._autoLockTimer);
    try {
      await this.send('lockVault', {}, { noAuth: true });
    } catch (_) {
      // Ignore if native host is unreachable
    }
    return { success: true, data: { status: 'locked' } };
  }

  /**
   * unlockVault - Request vault unlock and paired encrypted session key
   */
  async unlockVault(reason = 'autofill_request', masterPassword = null) {
    try {
      const clientPairingKey = await this._getOrCreatePairingKey();
      const pairingNonce = this._generateNonce();
      const params = {
        reason,
        clientPairingKey,
        pairingNonce
      };
      if (typeof masterPassword === 'string' && masterPassword.length > 0) {
        params.masterPassword = masterPassword;
      }
      const response = await this.send('unlockVault', params);
      if (response.success) {
        this.vaultStatus = 'unlocked';
        this.lastUnlockTime = Date.now();
        let resolvedKey = null;
        if (response.data?.encryptedSessionKey) {
          resolvedKey = await this._unwrapEncryptedSessionKey(
            response.data.encryptedSessionKey,
            clientPairingKey,
            response.data.pairingNonce || pairingNonce
          );
        } else if (response.data?.sessionKey) {
          resolvedKey = response.data.sessionKey;
        }
        if (resolvedKey) {
          await this._persistSessionKey(resolvedKey);
          // Schedule auto-lock in 15 minutes
          this._scheduleAutoLock(15 * 60 * 1000);
        }
      } else {
        this.vaultStatus = 'locked';
        await this._persistSessionKey(null);
      }
      return response;
    } catch (err) {
      this.vaultStatus = 'locked';
      await this._persistSessionKey(null);
      throw err;
    }
  }

  /**
   * getVaultStatus - Check lock status without prompting
   */
  async getVaultStatus() {
    const response = await this.send('getVaultStatus', {}, { noAuth: true });
    if (response?.success && response.data?.status === 'unlocked') {
      this.vaultStatus = 'unlocked';
    } else {
      this.vaultStatus = 'locked';
      await this._persistSessionKey(null);
    }
    return response;
  }

  /**
   * searchCredentials - Find credentials by domain, query, or formKind
   */
  async searchCredentials(domain = null, query = null, limit = 10, formKind = 'login', options = {}) {
    const { promptUnlock = true } = options;
    const statusResp = await this.getVaultStatus();
    const isDesktopUnlocked = statusResp?.success && statusResp.data?.status === 'unlocked';

    if (!isDesktopUnlocked) {
      if (!promptUnlock) {
        return {
          success: false,
          error: {
            code: 'VAULT_LOCKED',
            message: 'Vault is locked. Unlock NexxPass to view suggestions.'
          }
        };
      }
      const unlockResult = await this.unlockVault('search_request');
      if (!unlockResult.success) {
        return unlockResult;
      }
    } else if (!this.sessionKey) {
      const unlockResult = await this.unlockVault('session_sync');
      if (!unlockResult.success) {
        return unlockResult;
      }
    }

    return this.send('searchCredentials', { domain, query, limit, formKind }, { promptUnlock });
  }

  /**
   * getTotpCode - Generate live 6-digit authenticator code for a credential
   */
  async getTotpCode(credentialId, domain = null) {
    return this.send('getTotpCode', { credentialId, domain });
  }

  /**
   * fillCredential - Get credential for autofill
   */
  async fillCredential(credentialId, domain, { unboundDomain = false } = {}) {
    // Ensure vault is unlocked and sessionKey is established
    if (this.vaultStatus !== 'unlocked' || !this.sessionKey) {
      const unlockResult = await this.unlockVault('autofill_request');
      if (!unlockResult.success) {
        throw new Error(unlockResult.error?.message || 'Vault unlock cancelled');
      }
    }

    const response = await this.send('fillCredential', {
      credentialId,
      domain,
      ...(unboundDomain ? { unboundDomain: true } : {})
    });
    
    // Warn on domain mismatch
    if (!response.success && response.error?.code === 'DOMAIN_MISMATCH') {
      console.warn('[NexxPass] Domain mismatch detected:', response.error);
    }

    return response;
  }

  /**
   * saveCredential - Save new or update existing credential
   */
  async saveCredential(credentialData) {
    // Ensure vault is unlocked and sessionKey is established
    if (this.vaultStatus !== 'unlocked' || !this.sessionKey) {
      const unlockResult = await this.unlockVault('save_request');
      if (!unlockResult.success) {
        throw new Error(unlockResult.error?.message || 'Vault unlock cancelled');
      }
    }

    return this.send('saveCredential', credentialData);
  }

  /**
   * blockSite - Add the tab's site to the app's blocklist (no saving or
   * filling there). The background passes the browser-reported site.
   */
  async blockSite(domain) {
    if (this.vaultStatus !== 'unlocked' || !this.sessionKey) {
      const unlockResult = await this.unlockVault('save_request');
      if (!unlockResult.success) {
        throw new Error(unlockResult.error?.message || 'Vault unlock cancelled');
      }
    }
    return this.send('blockSite', { domain });
  }

  /**
   * generatePassword - Request password generation
   */
  async generatePassword(options = {}) {
    const {
      length = 16,
      useUppercase = true,
      useLowercase = true,
      useNumbers = true,
      useSymbols = true,
      excludeAmbiguous = false
    } = options;

    return this.send('generatePassword', {
      length,
      useUppercase,
      useLowercase,
      useNumbers,
      useSymbols,
      excludeAmbiguous
    });
  }

  /**
   * getVaultMetadata - List all credentials (metadata only)
   */
  async getVaultMetadata(includeArchived = false) {
    // Ensure vault is unlocked and sessionKey is established
    if (this.vaultStatus !== 'unlocked' || !this.sessionKey) {
      const unlockResult = await this.unlockVault('metadata_request');
      if (!unlockResult.success) {
        throw new Error(unlockResult.error?.message || 'Vault unlock cancelled');
      }
    }

    return this.send('getVaultMetadata', { includeArchived });
  }

  /**
   * Internal: Send message and wait for response
   */
  async _sendAndWait(message, timeout) {
    return new Promise((resolve, reject) => {
      const messageId = message.id;
      const timeoutId = setTimeout(() => {
        this.pendingRequests.delete(messageId);
        reject(new Error(`Message timeout after ${timeout}ms`));
      }, timeout);

      this.pendingRequests.set(messageId, (response) => {
        clearTimeout(timeoutId);
        this.pendingRequests.delete(messageId);
        
        if (response.success === false && response.error?.code === 'VAULT_LOCKED') {
          this.vaultStatus = 'locked';
          this._persistSessionKey(null);
        }

        resolve(response);
      });

      try {
        chrome.runtime.sendNativeMessage(NATIVE_HOST, message, (response) => {
          const lastError = chrome.runtime?.lastError;
          const handler = this.pendingRequests.get(messageId);
          if (handler) {
            if (lastError) {
              this.isAvailable = false;
              handler({
                success: false,
                error: {
                  code: 'NATIVE_HOST_UNAVAILABLE',
                  message: lastError.message || 'NexxPass desktop app is not reachable.'
                }
              });
              return;
            }
            if (response) {
              this.isAvailable = true;
            }
            handler(response || { success: false, error: { code: 'NO_RESPONSE', message: 'No response from native host' } });
          } else {
            console.warn('[NexxPass] Received response for unknown message:', messageId);
          }
        });
      } catch (err) {
        this.pendingRequests.delete(messageId);
        clearTimeout(timeoutId);
        this.isAvailable = false;
        reject(new Error(`Failed to send native message: ${err.message}`));
      }
    });
  }

  /**
   * Internal: Deterministic canonical JSON (sorted object keys, no whitespace)
   */
  _canonicalJson(value) {
    if (Array.isArray(value)) {
      return '[' + value.map(v => this._canonicalJson(v === undefined ? null : v)).join(',') + ']';
    }
    if (value !== null && typeof value === 'object') {
      const keys = Object.keys(value)
        .filter(k => value[k] !== undefined)
        .sort();
      return '{' + keys
        .map(k => JSON.stringify(k) + ':' + this._canonicalJson(value[k]))
        .join(',') + '}';
    }
    return JSON.stringify(value);
  }

  /**
   * Internal: Compute HMAC-SHA256 signature
   */
  async _signMessage(message) {
    // Make a copy without signature
    const { signature, ...messageBody } = message;

    // Canonical JSON (sorted keys, no spaces)
    const canonical = this._canonicalJson(messageBody);
    
    // Convert to bytes
    const encoder = new TextEncoder();
    const messageBytes = encoder.encode(canonical);
    const keyBytes = this._base64ToBytes(this.sessionKey);

    // Compute HMAC-SHA256
    const hmacKey = await crypto.subtle.importKey(
      'raw',
      keyBytes,
      { name: 'HMAC', hash: 'SHA-256' },
      false,
      ['sign']
    );

    const signatureBytes = await crypto.subtle.sign('HMAC', hmacKey, messageBytes);
    return this._bytesToHex(signatureBytes);
  }

  /**
   * Internal: Generate cryptographically strong UUID v4
   */
  _generateUUID() {
    if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
      return crypto.randomUUID();
    }
    const bytes = new Uint8Array(16);
    crypto.getRandomValues(bytes);
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    const hex = this._bytesToHex(bytes);
    return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
  }

  /**
   * Internal: Generate random nonce (16 hex chars = 8 bytes)
   */
  _generateNonce() {
    const bytes = new Uint8Array(8);
    crypto.getRandomValues(bytes);
    return this._bytesToHex(bytes);
  }

  /**
   * Internal: Convert bytes to hex string
   */
  _bytesToHex(bytes) {
    const arr = bytes instanceof ArrayBuffer ? new Uint8Array(bytes) : bytes;
    return Array.from(arr)
      .map(b => b.toString(16).padStart(2, '0'))
      .join('');
  }

  /**
   * Internal: Convert bytes to base64
   */
  _bytesToBase64(bytes) {
    const arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
    let binary = '';
    for (let i = 0; i < arr.length; i++) {
      binary += String.fromCharCode(arr[i]);
    }
    return btoa(binary);
  }

  /**
   * Internal: Convert base64 to bytes
   */
  _base64ToBytes(base64) {
    const binary = atob(base64);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) {
      bytes[i] = binary.charCodeAt(i);
    }
    return bytes;
  }

  /**
   * Internal: Schedule automatic lock after 15 minutes
   */
  _scheduleAutoLock(duration) {
    clearTimeout(this._autoLockTimer);
    this._autoLockTimer = setTimeout(() => {
      this._persistSessionKey(null);
      this.vaultStatus = 'locked';
      console.log('[NexxPass] Session auto-locked after inactivity');
    }, duration);
  }

  /**
   * Internal: Reset auto-lock timer on every message
   */
  _resetAutoLockTimer() {
    if (this.sessionKey) {
      this._scheduleAutoLock(15 * 60 * 1000);
    }
  }
}

// Export singleton instance
const nativeMessaging = new NativeMessagingClient();

// Make available globally (supports Service Workers, Firefox background scripts, and window)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = { NativeMessagingClient, nativeMessaging };
} else {
  const root = typeof globalThis !== 'undefined' ? globalThis : self;
  root.nativeMessaging = nativeMessaging;
  root.NativeMessagingClient = NativeMessagingClient;
}
