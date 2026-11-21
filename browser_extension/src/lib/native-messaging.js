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
   * Send a message to the native host with authentication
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

    const message = {
      version: PROTOCOL_VERSION,
      id: this._generateUUID(),
      action,
      params,
      timestamp: Date.now(),
      nonce: this._generateNonce(),
      signature: ''
    };

    // Add HMAC signature if sessionKey is available and auth is required
    if (this.sessionKey && needsAuth) {
      message.signature = await this._signMessage(message);
    }

    const response = await this._sendAndWait(message, timeout);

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

    return response;
  }

  /**
   * ping - Health check (no auth required)
   */
  async ping() {
    return this.send('ping', {}, { noAuth: true });
  }

  /**
   * lockVault - Lock desktop vault and clear extension session
   */
  async lockVault() {
    await this._persistSessionKey(null);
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
  async unlockVault(reason = 'autofill_request') {
    try {
      const clientPairingKey = await this._getOrCreatePairingKey();
      const pairingNonce = this._generateNonce();
      const response = await this.send('unlockVault', {
        reason,
        clientPairingKey,
        pairingNonce
      });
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
  async fillCredential(credentialId, domain) {
    // Ensure vault is unlocked and sessionKey is established
    if (this.vaultStatus !== 'unlocked' || !this.sessionKey) {
      const unlockResult = await this.unlockVault('autofill_request');
      if (!unlockResult.success) {
        throw new Error(unlockResult.error?.message || 'Vault unlock cancelled');
      }
    }

    const response = await this.send('fillCredential', { credentialId, domain });
    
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
          const handler = this.pendingRequests.get(messageId);
          if (handler) {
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
   * Internal: Generate UUID v4
   */
  _generateUUID() {
    return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => {
      const r = Math.random() * 16 | 0;
      const v = c === 'x' ? r : (r & 0x3 | 0x8);
      return v.toString(16);
    });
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
