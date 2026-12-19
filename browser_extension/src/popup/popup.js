/**
 * NexxPass Popup UI Controller
 * 
 * Manages popup state and interactions:
 * - Vault status display
 * - Credential search and autofill
 * - Password generation
 * - Settings access
 */

class PopupController {
  constructor() {
    this.currentState = 'loading';
    this.vaultStatus = 'unknown';
    this.credentials = [];
    this.currentCredentials = [];
    this.generatedPassword = '';

    this._initializeElements();
    this._attachEventListeners();
    this._initialize();
  }

  /**
   * Initialize DOM elements
   */
  _initializeElements() {
    // States
    this.loadingState = document.getElementById('loadingState');
    this.notAvailableState = document.getElementById('notAvailableState');
    this.lockedState = document.getElementById('lockedState');
    this.unlockedState = document.getElementById('unlockedState');

    // Main menu
    this.mainMenu = document.getElementById('mainMenu');

    // Search
    this.searchInput = document.getElementById('searchInput');
    this.searchButton = document.getElementById('searchButton');
    this.searchResults = document.getElementById('searchResults');
    this.resultsList = document.getElementById('resultsList');
    this.closeSearchButton = document.getElementById('closeSearchButton');
    this.resultsTitle = document.getElementById('resultsTitle');

    // Autofill menu
    this.autofillMenu = document.getElementById('autofillMenu');
    this.credentialsList = document.getElementById('credentialsList');
    this.closeAutofillMenu = document.getElementById('closeAutofillMenu');

    // Action buttons
    this.unlockButton = document.getElementById('unlockButton');
    this.retryButton = document.getElementById('retryButton');
    this.viewAllButton = document.getElementById('viewAllButton');
    this.generateButton = document.getElementById('generateButton');
    this.newItemButton = document.getElementById('newItemButton');
    this.settingsButton = document.getElementById('settingsButton');
    this.lockButton = document.getElementById('lockButton');

    // Generate modal
    this.generateModal = document.getElementById('generateModal');
    this.closeGenerateModal = document.getElementById('closeGenerateModal');
    this.closeGenerateButton = document.getElementById('closeGenerateButton');
    this.generatedPassword = document.getElementById('generatedPassword');
    this.copyGeneratedButton = document.getElementById('copyGeneratedButton');
    this.regenerateButton = document.getElementById('regenerateButton');
    this.useGeneratedButton = document.getElementById('useGeneratedButton');
    this.lengthInput = document.getElementById('lengthInput');
    this.uppercaseCheck = document.getElementById('uppercaseCheck');
    this.lowercaseCheck = document.getElementById('lowercaseCheck');
    this.numbersCheck = document.getElementById('numbersCheck');
    this.symbolsCheck = document.getElementById('symbolsCheck');
    this.ambiguousCheck = document.getElementById('ambiguousCheck');

    // New item modal
    this.newItemModal = document.getElementById('newItemModal');
    this.closeNewItemModal = document.getElementById('closeNewItemModal');
    this.cancelNewItemButton = document.getElementById('cancelNewItemButton');
    this.saveNewItemButton = document.getElementById('saveNewItemButton');
    this.newItemTabs = Array.from(document.querySelectorAll('#newItemModal .seg-tab'));
    this.newItemLoginFields = document.getElementById('newItemLoginFields');
    this.newItemCardFields = document.getElementById('newItemCardFields');
    this.newItemIdentityFields = document.getElementById('newItemIdentityFields');
    this.newItemTitle = document.getElementById('newItemTitle');
    this.newItemUrl = document.getElementById('newItemUrl');
    this.newItemUsername = document.getElementById('newItemUsername');
    this.newItemPassword = document.getElementById('newItemPassword');
    this.newItemTotp = document.getElementById('newItemTotp');
    this.toggleNewPasswordBtn = document.getElementById('toggleNewPasswordBtn');
    this.fillNewPasswordBtn = document.getElementById('fillNewPasswordBtn');
    this.newItemCardHolder = document.getElementById('newItemCardHolder');
    this.newItemCardNumber = document.getElementById('newItemCardNumber');
    this.newItemCardMonth = document.getElementById('newItemCardMonth');
    this.newItemCardYear = document.getElementById('newItemCardYear');
    this.newItemCardCvc = document.getElementById('newItemCardCvc');
    this.newItemFullName = document.getElementById('newItemFullName');
    this.newItemEmail = document.getElementById('newItemEmail');
    this.newItemPhone = document.getElementById('newItemPhone');
    this.newItemAddress = document.getElementById('newItemAddress');
    this.newItemError = document.getElementById('newItemError');
    this.newItemType = 'login';
  }

  /**
   * Attach event listeners
   */
  _attachEventListeners() {
    // Main action buttons
    this.unlockButton?.addEventListener('click', () => this._handleUnlock());
    this.retryButton?.addEventListener('click', () => this._initialize());
    this.viewAllButton?.addEventListener('click', () => this._handleViewAll());
    this.generateButton?.addEventListener('click', () => this._handleGenerateClick());
    this.newItemButton?.addEventListener('click', () => this._handleNewItem());
    this.settingsButton?.addEventListener('click', () => this._handleSettings());
    this.lockButton?.addEventListener('click', () => this._handleLock());

    // Search
    this.searchButton?.addEventListener('click', () => this._handleSearch());
    this.searchInput?.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') this._handleSearch();
    });
    this.closeSearchButton?.addEventListener('click', () => this._closeSearch());

    // Autofill menu
    this.closeAutofillMenu?.addEventListener('click', () => this._closeAutofill());

    // Generate modal
    this.closeGenerateModal?.addEventListener('click', () => this._closeGenerate());
    this.closeGenerateButton?.addEventListener('click', () => this._closeGenerate());
    this.copyGeneratedButton?.addEventListener('click', () => this._copyGenerated());
    this.regenerateButton?.addEventListener('click', () => this._generatePassword());
    this.useGeneratedButton?.addEventListener('click', () => this._useGenerated());
    this.lengthInput?.addEventListener('change', () => this._generatePassword());
    this.uppercaseCheck?.addEventListener('change', () => this._generatePassword());
    this.lowercaseCheck?.addEventListener('change', () => this._generatePassword());
    this.numbersCheck?.addEventListener('change', () => this._generatePassword());
    this.symbolsCheck?.addEventListener('change', () => this._generatePassword());
    this.ambiguousCheck?.addEventListener('change', () => this._generatePassword());

    // New item modal
    this.closeNewItemModal?.addEventListener('click', () => this._closeNewItem());
    this.cancelNewItemButton?.addEventListener('click', () => this._closeNewItem());
    this.saveNewItemButton?.addEventListener('click', () => this._saveNewItem());
    this.newItemTabs.forEach(tab => {
      tab.addEventListener('click', () => this._setNewItemType(tab.dataset.type || 'login'));
    });
    this.toggleNewPasswordBtn?.addEventListener('click', () => {
      if (!this.newItemPassword) return;
      this.newItemPassword.type = this.newItemPassword.type === 'password' ? 'text' : 'password';
    });
    this.fillNewPasswordBtn?.addEventListener('click', async () => {
      const generated = await this._generatePasswordValue();
      if (this.newItemPassword) {
        this.newItemPassword.value = generated;
        this.newItemPassword.type = 'text';
      }
    });

    chrome.runtime.onMessage.addListener((msg) => {
      if (msg?.type === 'vaultStatusUpdate' && msg.status) {
        this.vaultStatus = msg.status;
        if (msg.status === 'locked') {
          this._showState('locked');
        } else if (msg.status === 'unlocked' && this.currentState === 'locked') {
          this._loadVaultMetadata().then(() => this._showState('unlocked'));
        }
      }
    });
  }

  /**
   * Initialize popup
   */
  async _initialize() {
    try {
      this._showState('loading');

      // Get vault status via background script
      const response = await chrome.runtime.sendMessage({
        type: 'getVaultStatus'
      });

      if (!response.success) {
        this.vaultStatus = 'unknown';
        this._showState('notAvailable');
      } else {
        this.vaultStatus = response.data.status;
        this._updateStatusIndicator();

        if (response.data.status === 'locked') {
          this._showState('locked');
        } else {
          this._showState('unlocked');
          // Load vault metadata
          await this._loadVaultMetadata();
        }
      }
    } catch (err) {
      console.error('[NexxPass] Initialization error:', err);
      this.vaultStatus = 'unknown';
      this._showState('notAvailable');
    }
  }

  /**
   * Show specific UI state
   */
  _showState(state) {
    // Hide all states
    this.loadingState?.classList.add('hidden');
    this.notAvailableState?.classList.add('hidden');
    this.lockedState?.classList.add('hidden');
    this.unlockedState?.classList.add('hidden');

    // Show requested state
    switch (state) {
      case 'loading':
        this.loadingState?.classList.remove('hidden');
        break;
      case 'notAvailable':
        this.notAvailableState?.classList.remove('hidden');
        break;
      case 'locked':
        this.lockedState?.classList.remove('hidden');
        break;
      case 'unlocked':
        this.unlockedState?.classList.remove('hidden');
        this._closeSearch();
        this._closeAutofill();
        break;
    }

    this.currentState = state;
  }

  /**
   * Update status indicator (handled on browser toolbar icon)
   */
  _updateStatusIndicator() {}

  /**
   * Load vault metadata (all credentials without passwords)
   */
  async _loadVaultMetadata() {
    try {
      const response = await chrome.runtime.sendMessage({
        type: 'getVaultMetadata',
        includeArchived: false
      });

      if (response.success) {
        this.credentials = response.data.credentials || [];
      }
    } catch (err) {
      console.warn('[NexxPass] Failed to load vault metadata:', err);
    }
  }

  /**
   * Handle unlock button
   */
  async _handleUnlock() {
    try {
      this._showState('loading');

      const response = await chrome.runtime.sendMessage({
        type: 'unlockVault',
        reason: 'user_action'
      });

      if (response.success) {
        this.vaultStatus = 'unlocked';
        this._updateStatusIndicator();
        await this._loadVaultMetadata();
        this._showState('unlocked');
      } else if (response.error?.code === 'VAULT_LOCKED') {
        // Menu Bar popover (or main window) was opened for master password entry.
        // Wait briefly for the user to finish unlocking there, then transition seamlessly.
        const unlocked = await this._waitForExternalUnlock(30000);
        if (unlocked) {
          const sessionResp = await chrome.runtime.sendMessage({
            type: 'unlockVault',
            reason: 'user_action'
          });
          if (sessionResp?.success) {
            this.vaultStatus = 'unlocked';
            this._updateStatusIndicator();
            await this._loadVaultMetadata();
            this._showState('unlocked');
            return;
          }
        }
        this.vaultStatus = 'locked';
        this._updateStatusIndicator();
        this._showState('locked');
      } else if (response.error?.code === 'USER_CANCELLED') {
        this.vaultStatus = 'locked';
        this._updateStatusIndicator();
        this._showState('locked');
      } else {
        throw new Error(response.error?.message || 'Unlock failed');
      }
    } catch (err) {
      console.error('[NexxPass] Unlock error:', err);
      this._initialize();
    }
  }

  async _waitForExternalUnlock(timeoutMs = 30000) {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 800));
      try {
        const statusResp = await chrome.runtime.sendMessage({ type: 'getVaultStatus' });
        if (statusResp?.success && statusResp.data?.status === 'unlocked') {
          return true;
        }
      } catch (_) {
        break;
      }
    }
    return false;
  }

  /**
   * Handle search
   */
  async _handleSearch() {
    const query = this.searchInput?.value.trim();
    if (!query) {
      this._closeSearch();
      return;
    }

    try {
      this.resultsTitle.textContent = `Search: "${query}"`;
      const response = await chrome.runtime.sendMessage({
        type: 'searchCredentials',
        domain: null,
        query: query,
        limit: 20
      });

      if (response.success) {
        this.currentCredentials = response.data.credentials || [];
        this._renderSearchResults();
        this.searchResults?.classList.remove('hidden');
      }
    } catch (err) {
      console.error('[NexxPass] Search error:', err);
    }
  }

  /**
   * Render search results
   */
  _renderSearchResults() {
    const list = this.resultsList;
    if (!list) return;

    list.innerHTML = '';

    if (this.currentCredentials.length === 0) {
      list.innerHTML = '<p class="help-text">No credentials found</p>';
      return;
    }

    this.currentCredentials.forEach(cred => {
      const item = this._createCredentialItem(cred);
      list.appendChild(item);
    });
  }

  /**
   * Create credential list item
   */
  _createCredentialItem(credential) {
    const item = document.createElement('div');
    item.className = 'credential-item';
    item.style.display = 'flex';
    item.style.alignItems = 'center';
    item.style.justifyContent = 'space-between';
    item.style.gap = '8px';

    const subtitle = credential.username || credential.cardBrand || credential.domain || credential.recordType || '';
    const info = document.createElement('div');
    info.style.overflow = 'hidden';
    const titleEl = document.createElement('div');
    titleEl.className = 'credential-title';
    titleEl.textContent = credential.title || '';
    const usernameEl = document.createElement('div');
    usernameEl.className = 'credential-username';
    usernameEl.textContent = subtitle;
    info.appendChild(titleEl);
    info.appendChild(usernameEl);
    item.appendChild(info);

    if (credential.hasTotp) {
      const totpBtn = document.createElement('button');
      totpBtn.type = 'button';
      totpBtn.className = 'btn btn-secondary';
      totpBtn.style.padding = '4px 8px';
      totpBtn.style.fontSize = '11px';
      totpBtn.style.fontFamily = 'ui-monospace, SFMono-Regular, Menlo, monospace';
      totpBtn.style.flex = 'none';
      totpBtn.textContent = credential.totpCode
        ? `${credential.totpCode.slice(0, 3)} ${credential.totpCode.slice(3)}`
        : '2FA';
      totpBtn.title = 'Copy & fill 2FA authenticator code';
      totpBtn.addEventListener('click', async (e) => {
        e.stopPropagation();
        try {
          const resp = await chrome.runtime.sendMessage({
            type: 'getTotpCode',
            credentialId: credential.id,
            domain: credential.domain
          });
          const code = resp?.data?.code || credential.totpCode;
          if (code) {
            await navigator.clipboard.writeText(code);
            totpBtn.textContent = `✓ ${code}`;
            const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
            if (tabs[0]?.id != null) {
              chrome.tabs.sendMessage(tabs[0].id, { type: 'fillTotpCode', code }).catch(() => {});
            }
            setTimeout(() => {
              totpBtn.textContent = `${code.slice(0, 3)} ${code.slice(3)}`;
            }, 1800);
          }
        } catch (_) {}
      });
      item.appendChild(totpBtn);
    }

    item.addEventListener('click', () => {
      this._fillWithCredential(credential.id, credential.domain);
    });

    return item;
  }

  /**
   * Fill with credential
   */
  async _fillWithCredential(credentialId, domain) {
    try {
      // Send fill request to content script
      const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
      if (tabs.length === 0) {
        alert('No active tab found');
        return;
      }

      const response = await chrome.tabs.sendMessage(tabs[0].id, {
        type: 'fillWithCredential',
        credentialId: credentialId,
        domain: domain
      });

      if (response.success) {
        this._closeSearch();
        window.close();
      }
    } catch (err) {
      console.error('[NexxPass] Fill error:', err);
      alert(`Fill failed: ${err.message}`);
    }
  }

  /**
   * Close search
   */
  _closeSearch() {
    this.searchResults?.classList.add('hidden');
    this.searchInput.value = '';
  }

  /**
   * Close autofill
   */
  _closeAutofill() {
    this.autofillMenu?.classList.add('hidden');
  }

  /**
   * Handle view all credentials
   */
  async _handleViewAll() {
    this.currentCredentials = this.credentials;
    this.resultsTitle.textContent = `All Credentials (${this.credentials.length})`;
    this._renderSearchResults();
    this.searchResults?.classList.remove('hidden');
  }

  /**
   * Handle generate password click
   */
  async _handleGenerateClick() {
    this._generatePassword();
    this.generateModal?.classList.remove('hidden');
  }

  /**
   * Generate password
   */
  async _generatePasswordValue() {
    const options = {
      length: Math.max(8, Math.min(128, parseInt(this.lengthInput?.value) || 16)),
      useUppercase: this.uppercaseCheck?.checked ?? true,
      useLowercase: this.lowercaseCheck?.checked ?? true,
      useNumbers: this.numbersCheck?.checked ?? true,
      useSymbols: this.symbolsCheck?.checked ?? true,
      excludeAmbiguous: this.ambiguousCheck?.checked ?? false
    };

    try {
      const response = await chrome.runtime.sendMessage({
        type: 'generatePassword',
        options: options
      });
      if (response?.success && response?.data?.password) {
        return response.data.password;
      }
    } catch (err) {
      console.warn('[NexxPass] Native generate password fallback:', err);
    }

    return this._generateLocalPassword(options);
  }

  async _generatePassword() {
    this.generatedPassword.value = await this._generatePasswordValue();
  }

  _generateLocalPassword(options) {
    let upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    let lower = 'abcdefghijklmnopqrstuvwxyz';
    let digits = '0123456789';
    let symbols = '!@#$%^&*()-_=+[]{};:,.?/';
    if (options.excludeAmbiguous) {
      upper = upper.replace(/[ILOS]/g, '');
      lower = lower.replace(/[ilo]/g, '');
      digits = digits.replace(/[01]/g, '');
    }

    const pools = [];
    if (options.useUppercase) pools.push(upper);
    if (options.useLowercase) pools.push(lower);
    if (options.useNumbers) pools.push(digits);
    if (options.useSymbols) pools.push(symbols);
    if (pools.length === 0) pools.push(lower, upper, digits);

    const all = pools.join('');
    const bytes = new Uint32Array(options.length);
    crypto.getRandomValues(bytes);

    const chars = [];
    for (let i = 0; i < pools.length && i < options.length; i++) {
      chars.push(pools[i][bytes[i] % pools[i].length]);
    }
    for (let i = chars.length; i < options.length; i++) {
      chars.push(all[bytes[i] % all.length]);
    }
    for (let i = chars.length - 1; i > 0; i--) {
      const rand = new Uint32Array(1);
      crypto.getRandomValues(rand);
      const j = rand[0] % (i + 1);
      [chars[i], chars[j]] = [chars[j], chars[i]];
    }
    return chars.join('');
  }

  /**
   * Copy generated password
   */
  async _copyGenerated() {
    try {
      await navigator.clipboard.writeText(this.generatedPassword.value);
      const btn = this.copyGeneratedButton;
      if (!btn || btn.dataset.copied === 'true') return;
      const originalChildren = Array.from(btn.childNodes);
      btn.dataset.copied = 'true';
      btn.textContent = '✓';
      setTimeout(() => {
        btn.replaceChildren(...originalChildren);
        delete btn.dataset.copied;
      }, 1600);
    } catch (err) {
      console.error('[NexxPass] Copy error:', err);
    }
  }

  /**
   * Use generated password
   */
  async _useGenerated() {
    try {
      const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
      if (tabs.length === 0) {
        alert('No active tab found');
        return;
      }

      // Inject password into active password field
      await chrome.tabs.sendMessage(tabs[0].id, {
        type: 'insertPassword',
        password: this.generatedPassword.value
      });

      this._closeGenerate();
    } catch (err) {
      console.error('[NexxPass] Use password error:', err);
    }
  }

  /**
   * Close generate modal
   */
  _closeGenerate() {
    this.generateModal?.classList.add('hidden');
  }

  /**
   * Handle new item
   */
  async _handleNewItem() {
    this._setNewItemType('login');
    this.newItemError?.classList.add('hidden');
    if (this.newItemUsername) this.newItemUsername.value = '';
    if (this.newItemPassword) {
      this.newItemPassword.value = '';
      this.newItemPassword.type = 'password';
    }
    if (this.newItemTotp) this.newItemTotp.value = '';
    if (this.newItemCardHolder) this.newItemCardHolder.value = '';
    if (this.newItemCardNumber) this.newItemCardNumber.value = '';
    if (this.newItemCardMonth) this.newItemCardMonth.value = '';
    if (this.newItemCardYear) this.newItemCardYear.value = '';
    if (this.newItemCardCvc) this.newItemCardCvc.value = '';
    if (this.newItemFullName) this.newItemFullName.value = '';
    if (this.newItemEmail) this.newItemEmail.value = '';
    if (this.newItemPhone) this.newItemPhone.value = '';
    if (this.newItemAddress) this.newItemAddress.value = '';

    try {
      const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
      const rawUrl = tabs[0]?.url || '';
      if (rawUrl.startsWith('http://') || rawUrl.startsWith('https://')) {
        const parsed = new URL(rawUrl);
        if (this.newItemTitle) this.newItemTitle.value = parsed.hostname;
        if (this.newItemUrl) this.newItemUrl.value = parsed.origin;
      } else {
        if (this.newItemTitle) this.newItemTitle.value = '';
        if (this.newItemUrl) this.newItemUrl.value = '';
      }
    } catch (_) {
      // Ignore tab URL read errors
    }

    this.newItemModal?.classList.remove('hidden');
  }

  _setNewItemType(type) {
    this.newItemType = type;
    this.newItemTabs.forEach(tab => {
      tab.classList.toggle('active', tab.dataset.type === type);
    });
    this.newItemLoginFields?.classList.toggle('hidden', type !== 'login');
    this.newItemCardFields?.classList.toggle('hidden', type !== 'card');
    this.newItemIdentityFields?.classList.toggle('hidden', type !== 'identity');
    this.newItemError?.classList.add('hidden');
  }

  _closeNewItem() {
    this.newItemModal?.classList.add('hidden');
  }

  _showNewItemError(message) {
    if (!this.newItemError) return;
    this.newItemError.textContent = message;
    this.newItemError.classList.remove('hidden');
  }

  async _saveNewItem() {
    this.newItemError?.classList.add('hidden');
    const title = this.newItemTitle?.value.trim() || '';
    let credentialData = null;

    if (this.newItemType === 'login') {
      const url = this.newItemUrl?.value.trim() || '';
      const username = this.newItemUsername?.value.trim() || '';
      const password = this.newItemPassword?.value || '';
      const totpSecret = this.newItemTotp?.value.trim() || '';
      if (!username && !password && !totpSecret) {
        this._showNewItemError('Enter a username, password, or 2FA authenticator key.');
        return;
      }
      let domain = '';
      try {
        if (url) {
          domain = new URL(url.includes('://') ? url : `https://${url}`).hostname;
        }
      } catch (_) {}
      credentialData = {
        recordType: (!username && !password && totpSecret) ? 'authenticator' : 'login',
        title: title || domain || username || 'Saved Login',
        url,
        domain,
        username,
        password,
        totpSecret
      };
    } else if (this.newItemType === 'card') {
      const cardNumber = (this.newItemCardNumber?.value || '').replace(/\s+/g, '');
      const cardholderName = this.newItemCardHolder?.value.trim() || '';
      if (!cardNumber && !cardholderName) {
        this._showNewItemError('Enter a card number or cardholder name.');
        return;
      }
      credentialData = {
        recordType: 'card',
        title: title || (cardNumber.length >= 4 ? `Card •••• ${cardNumber.slice(-4)}` : 'Saved Card'),
        cardholderName,
        cardNumber,
        expMonth: parseInt(this.newItemCardMonth?.value, 10) || null,
        expYear: parseInt(this.newItemCardYear?.value, 10) || null,
        cardCode: this.newItemCardCvc?.value.trim() || ''
      };
    } else {
      const fullName = this.newItemFullName?.value.trim() || '';
      const email = this.newItemEmail?.value.trim() || '';
      const phone = this.newItemPhone?.value.trim() || '';
      const streetAddress = this.newItemAddress?.value.trim() || '';
      if (!fullName && !email && !phone && !streetAddress) {
        this._showNewItemError('Enter at least one identity field.');
        return;
      }
      credentialData = {
        recordType: 'identity',
        title: title || fullName || email || 'Saved Identity',
        fullName,
        email,
        phone,
        streetAddress
      };
    }

    if (this.saveNewItemButton) {
      this.saveNewItemButton.disabled = true;
      this.saveNewItemButton.textContent = 'Saving...';
    }

    try {
      const resp = await chrome.runtime.sendMessage({
        type: 'saveCredential',
        credentialData
      });
      if (resp?.success) {
        await this._loadVaultMetadata();
        this._closeNewItem();
      } else {
        this._showNewItemError(resp?.error?.message || 'Failed to save item.');
      }
    } catch (err) {
      this._showNewItemError(err?.message || 'Failed to save item.');
    } finally {
      if (this.saveNewItemButton) {
        this.saveNewItemButton.disabled = false;
        this.saveNewItemButton.textContent = 'Save Item';
      }
    }
  }

  /**
   * Handle settings
   */
  _handleSettings() {
    chrome.runtime.openOptionsPage?.();
  }

  /**
   * Handle lock
   */
  async _handleLock() {
    try {
      // Send lock request to background
      await chrome.runtime.sendMessage({
        type: 'lockVault'
      });

      this.vaultStatus = 'locked';
      this._updateStatusIndicator();
      this._showState('locked');
    } catch (err) {
      console.error('[NexxPass] Lock error:', err);
    }
  }

  /**
   * Escape HTML to prevent XSS
   */
  _escapeHtml(text) {
    const div = document.createElement('div');
    div.textContent = text;
    return div.innerHTML;
  }
}

// Initialize popup controller on load
document.addEventListener('DOMContentLoaded', () => {
  new PopupController();
});
