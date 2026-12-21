/**
 * NexxPass Browser Extension — Liquid Glass Popup Controller
 *
 * Implements Views 1 (Locked), 2 (Matches this site), 3 (No match / search),
 * plus inline Password Generator and Add Item sheets.
 */

const AVATAR_PALETTE = [
  '#0A63D6', // cobalt blue
  '#7C3AED', // violet
  '#15803D', // green
  '#B45309', // amber-brown
  '#0D9488', // teal
  '#DC2626', // red
];

const RING_RADIUS = 7.5;
const RING_CIRCUMFERENCE = 2 * Math.PI * RING_RADIUS;

class PopupController {
  constructor() {
    this.currentState = 'loading';
    this.vaultStatus = 'unknown';
    this.activeTab = null;
    this.activeDomain = '';
    this.activeOrigin = '';
    this.siteMatches = [];
    this.allCredentials = [];
    this.searchMode = false;
    this.searchQuery = '';
    this.generatedValue = '';
    this.newItemType = 'login';
    this._searchDebounce = null;
    this._totpInterval = null;
    this._toastTimer = null;

    this._cacheElements();
    this._bindEvents();
    this._initialize();
  }

  _cacheElements() {
    // Views
    this.loadingState = document.getElementById('loadingState');
    this.notAvailableState = document.getElementById('notAvailableState');
    this.accessState = document.getElementById('accessState');
    this.lockedState = document.getElementById('lockedState');
    this.unlockedState = document.getElementById('unlockedState');

    // Access Revoked / Approval Required / Disabled
    this.accessSeal = document.getElementById('accessSeal');
    this.accessTitle = document.getElementById('accessTitle');
    this.accessMessage = document.getElementById('accessMessage');
    this.accessError = document.getElementById('accessError');
    this.requestAccessButton = document.getElementById('requestAccessButton');
    this.recheckAccessButton = document.getElementById('recheckAccessButton');
    this.accessUninstallHint = document.getElementById('accessUninstallHint');

    // Offline
    this.retryButton = document.getElementById('retryButton');
    this.offlineSettingsButton = document.getElementById('offlineSettingsButton');

    // Locked (View 1)
    this.unlockForm = document.getElementById('unlockForm');
    this.masterPasswordInput = document.getElementById('masterPasswordInput');
    this.unlockButton = document.getElementById('unlockButton');
    this.unlockTouchIdIcon = document.getElementById('unlockTouchIdIcon');
    this.unlockArrowIcon = document.getElementById('unlockArrowIcon');
    this.unlockError = document.getElementById('unlockError');

    // Unlocked (Views 2 & 3)
    this.siteDomainTitle = document.getElementById('siteDomainTitle');
    this.siteMatchSubtitle = document.getElementById('siteMatchSubtitle');
    this.toggleSearchButton = document.getElementById('toggleSearchButton');
    this.settingsButton = document.getElementById('settingsButton');
    this.lockButton = document.getElementById('lockButton');
    this.searchBarWrap = document.getElementById('searchBarWrap');
    this.searchInput = document.getElementById('searchInput');
    this.clearSearchButton = document.getElementById('clearSearchButton');
    this.itemsList = document.getElementById('itemsList');

    // Footer
    this.primaryFooterAction = document.getElementById('primaryFooterAction');
    this.primaryFooterLabel = document.getElementById('primaryFooterLabel');
    this.footerSparkleIcon = document.getElementById('footerSparkleIcon');
    this.footerPlusIcon = document.getElementById('footerPlusIcon');
    this.secondaryFooterAction = document.getElementById('secondaryFooterAction');

    // Generator Sheet
    this.generateModal = document.getElementById('generateModal');
    this.closeGenerateModal = document.getElementById('closeGenerateModal');
    this.closeGenerateButton = document.getElementById('closeGenerateButton');
    this.generatedPasswordPreview = document.getElementById('generatedPasswordPreview');
    this.genStrengthSegments = document.getElementById('genStrengthSegments');
    this.regenerateButton = document.getElementById('regenerateButton');
    this.copyGeneratedButton = document.getElementById('copyGeneratedButton');
    this.useGeneratedButton = document.getElementById('useGeneratedButton');
    this.lengthRange = document.getElementById('lengthRange');
    this.lengthValue = document.getElementById('lengthValue');
    this.uppercaseChip = document.getElementById('uppercaseChip');
    this.lowercaseChip = document.getElementById('lowercaseChip');
    this.numbersChip = document.getElementById('numbersChip');
    this.symbolsChip = document.getElementById('symbolsChip');

    // New Item Sheet
    this.newItemModal = document.getElementById('newItemModal');
    this.closeNewItemModal = document.getElementById('closeNewItemModal');
    this.cancelNewItemButton = document.getElementById('cancelNewItemButton');
    this.saveNewItemButton = document.getElementById('saveNewItemButton');
    this.newItemTabs = Array.from(document.querySelectorAll('#newItemModal .seg-pill'));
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

    this.toastBanner = document.getElementById('toastBanner');
  }

  _bindEvents() {
    this.retryButton?.addEventListener('click', () => this._initialize());
    this.offlineSettingsButton?.addEventListener('click', () => this._openSettings());
    this.requestAccessButton?.addEventListener('click', () => this._handleRequestAccess());
    this.recheckAccessButton?.addEventListener('click', () => this._initialize());
    this.settingsButton?.addEventListener('click', () => this._openSettings());
    this.lockButton?.addEventListener('click', () => this._handleLock());

    // View 1 Locked
    this.masterPasswordInput?.addEventListener('input', () => {
      const hasText = Boolean(this.masterPasswordInput.value);
      this.unlockTouchIdIcon?.classList.toggle('hidden', hasText);
      this.unlockArrowIcon?.classList.toggle('hidden', !hasText);
      this.unlockError?.classList.add('hidden');
    });
    this.unlockForm?.addEventListener('submit', (e) => {
      e.preventDefault();
      this._handleUnlock();
    });

    // Search toggle & live query
    this.toggleSearchButton?.addEventListener('click', () => {
      this.searchMode = !this.searchMode;
      this.toggleSearchButton.classList.toggle('active', this.searchMode);
      this.searchBarWrap?.classList.toggle('hidden', !this.searchMode && this.siteMatches.length > 0);
      if (this.searchMode) {
        this.searchInput?.focus();
      } else {
        this.searchQuery = '';
        if (this.searchInput) this.searchInput.value = '';
        this.clearSearchButton?.classList.add('hidden');
        this._renderCurrentItems();
      }
    });

    this.searchInput?.addEventListener('input', () => {
      const q = this.searchInput.value.trim();
      this.searchQuery = q;
      this.clearSearchButton?.classList.toggle('hidden', !q);
      clearTimeout(this._searchDebounce);
      this._searchDebounce = setTimeout(() => this._runSearch(q), 140);
    });

    this.clearSearchButton?.addEventListener('click', () => {
      this.searchQuery = '';
      if (this.searchInput) this.searchInput.value = '';
      this.clearSearchButton.classList.add('hidden');
      this._renderCurrentItems();
      this.searchInput?.focus();
    });

    // Footer actions (switches between Generate & Add depending on View 2 vs View 3)
    this.primaryFooterAction?.addEventListener('click', () => {
      if (this._isNoMatchView()) {
        this._openNewItem();
      } else {
        this._openGenerator();
      }
    });
    this.secondaryFooterAction?.addEventListener('click', () => {
      if (this._isNoMatchView()) {
        this._openGenerator();
      } else {
        this._openNewItem();
      }
    });

    // Generator Sheet
    this.closeGenerateModal?.addEventListener('click', () => this._closeGenerator());
    this.closeGenerateButton?.addEventListener('click', () => this._closeGenerator());
    this.regenerateButton?.addEventListener('click', () => this._generatePassword());
    this.copyGeneratedButton?.addEventListener('click', () => this._copyGenerated());
    this.useGeneratedButton?.addEventListener('click', () => this._useGenerated());
    this.lengthRange?.addEventListener('input', () => {
      if (this.lengthValue) this.lengthValue.textContent = this.lengthRange.value;
      this._generatePassword();
    });
    [this.uppercaseChip, this.lowercaseChip, this.numbersChip, this.symbolsChip].forEach((chip) => {
      chip?.addEventListener('click', () => {
        const activeChips = [this.uppercaseChip, this.lowercaseChip, this.numbersChip, this.symbolsChip]
          .filter((c) => c?.dataset.checked === 'true');
        const next = chip.dataset.checked !== 'true';
        if (!next && activeChips.length <= 1) return; // Keep at least 1 charset
        chip.dataset.checked = next ? 'true' : 'false';
        chip.classList.toggle('active', next);
        this._generatePassword();
      });
    });

    // New Item Sheet
    this.closeNewItemModal?.addEventListener('click', () => this._closeNewItem());
    this.cancelNewItemButton?.addEventListener('click', () => this._closeNewItem());
    this.saveNewItemButton?.addEventListener('click', () => this._saveNewItem());
    this.newItemTabs.forEach((tab) => {
      tab.addEventListener('click', () => this._setNewItemType(tab.dataset.type || 'login'));
    });
    this.toggleNewPasswordBtn?.addEventListener('click', () => {
      if (!this.newItemPassword) return;
      this.newItemPassword.type = this.newItemPassword.type === 'password' ? 'text' : 'password';
    });
    this.fillNewPasswordBtn?.addEventListener('click', async () => {
      const pw = await this._generatePasswordValue();
      if (this.newItemPassword) {
        this.newItemPassword.value = pw;
        this.newItemPassword.type = 'text';
      }
    });

    // Live status sync from background
    chrome.runtime.onMessage.addListener((msg) => {
      if (msg?.type === 'vaultStatusUpdate' && msg.status) {
        this.vaultStatus = msg.status;
        if (msg.status === 'locked') {
          this._stopTotpTicker();
          this._showState('locked');
        } else if (msg.status === 'unlocked' && this.currentState === 'locked') {
          this._loadUnlockedData();
        }
      }
    });

    window.addEventListener('unload', () => this._stopTotpTicker());
  }

  async _initialize() {
    this._showState('loading');
    await this._resolveActiveTab();

    try {
      const resp = await chrome.runtime.sendMessage({ type: 'getVaultStatus' });
      if (!resp?.success) {
        const code = resp?.error?.code || '';
        if (
          code === 'EXTENSION_REVOKED' ||
          code === 'BROWSER_NOT_ALLOWED' ||
          code === 'APPROVAL_REQUIRED' ||
          code === 'EXTENSION_DISABLED'
        ) {
          this.vaultStatus = 'unknown';
          this._showAccessState(code, resp?.error?.message);
          return;
        }
        this.vaultStatus = 'unknown';
        this._showState('notAvailable');
        return;
      }

      this.vaultStatus = resp.data?.status || 'locked';
      if (this.vaultStatus !== 'unlocked') {
        this._showState('locked');
        setTimeout(() => this.masterPasswordInput?.focus(), 40);
      } else {
        await this._loadUnlockedData();
      }
    } catch (err) {
      console.error('[NexxPass Popup] Init failed:', err);
      this._showState('notAvailable');
    }
  }

  async _resolveActiveTab() {
    try {
      const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
      this.activeTab = tabs[0] || null;
      const rawUrl = this.activeTab?.url || '';
      if (rawUrl.startsWith('http://') || rawUrl.startsWith('https://')) {
        const parsed = new URL(rawUrl);
        this.activeDomain = parsed.hostname.replace(/^www\./i, '');
        this.activeOrigin = parsed.origin;
      } else {
        this.activeDomain = '';
        this.activeOrigin = '';
      }
    } catch (_) {
      this.activeTab = null;
      this.activeDomain = '';
      this.activeOrigin = '';
    }
  }

  _showState(state) {
    this.loadingState?.classList.toggle('hidden', state !== 'loading');
    this.notAvailableState?.classList.toggle('hidden', state !== 'notAvailable');
    this.accessState?.classList.toggle('hidden', state !== 'access');
    this.lockedState?.classList.toggle('hidden', state !== 'locked');
    this.unlockedState?.classList.toggle('hidden', state !== 'unlocked');
    this.currentState = state;
  }

  _showAccessState(code, serverMessage) {
    this._stopTotpTicker();
    this.accessError?.classList.add('hidden');
    if (this.requestAccessButton) {
      this.requestAccessButton.disabled = false;
      this.requestAccessButton.textContent = 'Request Access';
    }

    if (code === 'EXTENSION_DISABLED') {
      if (this.accessSeal) this.accessSeal.className = 'circle-seal circle-seal-amber';
      if (this.accessTitle) this.accessTitle.textContent = 'Extension Support Off';
      if (this.accessMessage) {
        this.accessMessage.textContent =
          'Browser extension support is turned off in NexxPass Settings → Browsers.';
      }
      this.requestAccessButton?.classList.add('hidden');
      this.accessUninstallHint?.classList.remove('hidden');
    } else if (code === 'APPROVAL_REQUIRED') {
      if (this.accessSeal) this.accessSeal.className = 'circle-seal circle-seal-blue';
      if (this.accessTitle) this.accessTitle.textContent = 'Approval Required';
      if (this.accessMessage) {
        this.accessMessage.textContent =
          'NexxPass is set to ask before allowing new browsers. Request access to connect.';
      }
      this.requestAccessButton?.classList.remove('hidden');
      this.accessUninstallHint?.classList.add('hidden');
    } else {
      // EXTENSION_REVOKED or BROWSER_NOT_ALLOWED
      if (this.accessSeal) this.accessSeal.className = 'circle-seal circle-seal-red';
      if (this.accessTitle) this.accessTitle.textContent = 'Access Revoked';
      if (this.accessMessage) {
        this.accessMessage.textContent =
          serverMessage ||
          "This browser's access was removed in NexxPass settings.";
      }
      this.requestAccessButton?.classList.remove('hidden');
      this.accessUninstallHint?.classList.remove('hidden');
    }

    this._showState('access');
  }

  async _handleRequestAccess() {
    if (!this.requestAccessButton) return;
    this.requestAccessButton.disabled = true;
    this.requestAccessButton.textContent = 'Waiting for approval…';
    this.accessError?.classList.add('hidden');

    try {
      const resp = await chrome.runtime.sendMessage({ type: 'requestAccess' });
      if (resp?.success) {
        await this._initialize();
        return;
      }
      const code = resp?.error?.code || '';
      if (code === 'EXTENSION_DISABLED') {
        this._showAccessState('EXTENSION_DISABLED', resp?.error?.message);
        return;
      }
      if (this.accessError) {
        this.accessError.textContent =
          resp?.error?.message || 'Access request was not approved.';
        this.accessError.classList.remove('hidden');
      }
    } catch (err) {
      if (this.accessError) {
        this.accessError.textContent = err?.message || 'Could not reach NexxPass desktop app.';
        this.accessError.classList.remove('hidden');
      }
    } finally {
      if (this.requestAccessButton) {
        this.requestAccessButton.disabled = false;
        this.requestAccessButton.textContent = 'Request Access';
      }
    }
  }

  async _handleUnlock() {
    const masterPassword = this.masterPasswordInput?.value || '';
    if (this.unlockButton) this.unlockButton.disabled = true;
    this.unlockError?.classList.add('hidden');

    try {
      const resp = await chrome.runtime.sendMessage({
        type: 'unlockVault',
        reason: 'popup_unlock',
        masterPassword: masterPassword || undefined
      });

      if (resp?.success) {
        if (this.masterPasswordInput) this.masterPasswordInput.value = '';
        this.unlockTouchIdIcon?.classList.remove('hidden');
        this.unlockArrowIcon?.classList.add('hidden');
        this.vaultStatus = 'unlocked';
        await this._loadUnlockedData();
        return;
      }

      if (resp?.error?.code === 'INVALID_PASSWORD') {
        this._showUnlockError('Incorrect master password. Please try again.');
        this.masterPasswordInput?.select();
        return;
      }

      if (resp?.error?.code === 'VAULT_LOCKED') {
        // Desktop unlock prompt was opened (e.g. Touch ID unavailable); poll briefly
        this._showUnlockError(resp.error.message || 'Finish unlocking in NexxPass…');
        const unlocked = await this._waitForExternalUnlock(25000);
        if (unlocked) {
          await chrome.runtime.sendMessage({ type: 'unlockVault', reason: 'popup_unlock' });
          this.vaultStatus = 'unlocked';
          await this._loadUnlockedData();
          return;
        }
        this._showUnlockError('Vault is still locked.');
        return;
      }

      if (resp?.error?.code !== 'USER_CANCELLED') {
        this._showUnlockError(resp?.error?.message || 'Unable to unlock vault.');
      }
    } catch (err) {
      this._showUnlockError(err?.message || 'Connection to NexxPass failed.');
    } finally {
      if (this.unlockButton) this.unlockButton.disabled = false;
    }
  }

  _showUnlockError(message) {
    if (!this.unlockError) return;
    this.unlockError.textContent = message;
    this.unlockError.classList.remove('hidden');
  }

  async _waitForExternalUnlock(timeoutMs = 25000) {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 750));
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

  async _loadUnlockedData() {
    this._showState('unlocked');
    if (this.siteDomainTitle) {
      this.siteDomainTitle.textContent = this.activeDomain || 'NexxPass Vault';
    }
    if (this.siteMatchSubtitle) {
      this.siteMatchSubtitle.textContent = this.activeDomain ? 'Checking matches…' : 'All saved items';
    }

    const [matchResp, metaResp] = await Promise.all([
      this.activeDomain
        ? chrome.runtime.sendMessage({
            type: 'searchCredentials',
            domain: this.activeDomain,
            query: null,
            limit: 20,
            formKind: 'login',
            promptUnlock: false
          }).catch(() => null)
        : Promise.resolve(null),
      chrome.runtime.sendMessage({
        type: 'getVaultMetadata',
        includeArchived: false
      }).catch(() => null)
    ]);

    this.siteMatches = matchResp?.success ? (matchResp.data?.credentials || []) : [];
    this.allCredentials = metaResp?.success ? (metaResp.data?.credentials || []) : [];

    this._syncUnlockedChrome();
    this._renderCurrentItems();
    this._startTotpTicker();
  }

  _isNoMatchView() {
    return this.siteMatches.length === 0;
  }

  _syncUnlockedChrome() {
    const count = this.siteMatches.length;
    if (this.siteMatchSubtitle) {
      if (!this.activeDomain) {
        this.siteMatchSubtitle.textContent = `${this.allCredentials.length} saved items`;
      } else if (count === 0) {
        this.siteMatchSubtitle.textContent = 'No logins for this site';
      } else {
        this.siteMatchSubtitle.textContent = count === 1 ? '1 login matches' : `${count} logins match`;
      }
    }

    const showSearch = this._isNoMatchView() || this.searchMode || !this.activeDomain;
    this.searchBarWrap?.classList.toggle('hidden', !showSearch);
    this.toggleSearchButton?.classList.toggle('hidden', this._isNoMatchView() || !this.activeDomain);

    // Match Views 2 & 3 footer CTAs
    if (this._isNoMatchView()) {
      this.footerSparkleIcon?.classList.add('hidden');
      this.footerPlusIcon?.classList.remove('hidden');
      if (this.primaryFooterLabel) {
        this.primaryFooterLabel.textContent = this.activeDomain
          ? 'Add login for this site'
          : 'Add new item';
      }
      if (this.secondaryFooterAction) {
        this.secondaryFooterAction.title = 'Generate password';
        this.secondaryFooterAction.setAttribute('aria-label', 'Generate password');
        this.secondaryFooterAction.innerHTML =
          '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9L12 3z"/></svg>';
      }
    } else {
      this.footerSparkleIcon?.classList.remove('hidden');
      this.footerPlusIcon?.classList.add('hidden');
      if (this.primaryFooterLabel) this.primaryFooterLabel.textContent = 'Generate password';
      if (this.secondaryFooterAction) {
        this.secondaryFooterAction.title = 'Add login for this site';
        this.secondaryFooterAction.setAttribute('aria-label', 'Add login for this site');
        this.secondaryFooterAction.innerHTML =
          '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 5v14M5 12h14"/></svg>';
      }
    }
  }

  async _runSearch(query) {
    if (!query) {
      this._renderCurrentItems();
      return;
    }
    try {
      const resp = await chrome.runtime.sendMessage({
        type: 'searchCredentials',
        domain: null,
        query,
        limit: 25,
        promptUnlock: false
      });
      if (resp?.success) {
        this._renderList(resp.data?.credentials || []);
        return;
      }
    } catch (_) {}

    // Local metadata filter fallback
    const lower = query.toLowerCase();
    const filtered = this.allCredentials.filter((c) => {
      const hay = `${c.title || ''} ${c.username || ''} ${c.domain || ''} ${c.folderName || ''}`.toLowerCase();
      return hay.includes(lower);
    });
    this._renderList(filtered);
  }

  _renderCurrentItems() {
    if (this.searchQuery) {
      this._runSearch(this.searchQuery);
      return;
    }
    if (this.siteMatches.length > 0) {
      this._renderList(this.siteMatches);
    } else if (!this.activeDomain) {
      this._renderList(this.allCredentials.slice(0, 20));
    } else {
      // View 3: show recent vault items when no site match so the user can still 1-click search or pick
      this._renderList(this.allCredentials.slice(0, 6));
    }
  }

  _renderList(items) {
    const list = this.itemsList;
    if (!list) return;
    list.innerHTML = '';

    if (!items || items.length === 0) {
      const empty = document.createElement('p');
      empty.className = 'empty-list-note';
      empty.textContent = this.searchQuery
        ? `No items matching "${this.searchQuery}"`
        : 'No saved items yet.';
      list.appendChild(empty);
      return;
    }

    items.forEach((cred, idx) => {
      list.appendChild(this._buildCredentialCard(cred, idx));
    });
  }

  _pickColor(cred, idx) {
    if (cred.recordType === 'card') return '#B45309';
    if (cred.recordType === 'identity') return '#0D9488';
    const seed = (cred.title || cred.domain || '').split('').reduce((a, ch) => a + ch.charCodeAt(0), idx);
    return AVATAR_PALETTE[seed % AVATAR_PALETTE.length];
  }

  _avatarSvg(recordType) {
    if (recordType === 'card') {
      return '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="5" width="20" height="14" rx="2.5"/><line x1="2" y1="10" x2="22" y2="10"/></svg>';
    }
    if (recordType === 'identity') {
      return '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="8" r="4"/><path d="M5 20a7 7 0 0 1 14 0"/></svg>';
    }
    return '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"><circle cx="8.5" cy="12" r="3.5"/><path d="M12 12h9M18 12v3M21 12v2"/></svg>';
  }

  _buildCredentialCard(cred, idx) {
    const card = document.createElement('div');
    card.className = 'cred-card';
    card.setAttribute('role', 'listitem');
    card.tabIndex = 0;

    const avatar = document.createElement('span');
    avatar.className = 'cred-avatar';
    avatar.style.background = this._pickColor(cred, idx);
    avatar.innerHTML = this._avatarSvg(cred.recordType);
    card.appendChild(avatar);

    const info = document.createElement('div');
    info.className = 'cred-info';
    const titleEl = document.createElement('div');
    titleEl.className = 'cred-title';
    titleEl.textContent = cred.title || cred.domain || 'Untitled';
    const subEl = document.createElement('div');
    subEl.className = 'cred-sub';
    subEl.textContent =
      cred.username ||
      cred.folderName ||
      cred.cardBrand ||
      cred.domain ||
      (cred.recordType === 'card' ? 'Payment Card' : 'Login');
    info.appendChild(titleEl);
    info.appendChild(subEl);
    card.appendChild(info);

    if (cred.hasTotp || cred.totpCode) {
      const totpBtn = document.createElement('button');
      totpBtn.type = 'button';
      totpBtn.className = 'totp-trigger';
      totpBtn.title = 'Copy & fill 2FA code';
      totpBtn.dataset.credId = cred.id;
      totpBtn.dataset.domain = cred.domain || this.activeDomain || '';

      const remaining = this._totpSecondsRemaining();
      const offset = RING_CIRCUMFERENCE * (1 - remaining / 30);
      const formatted = cred.totpCode
        ? this._formatTotp(cred.totpCode)
        : '2FA';

      totpBtn.innerHTML = `
        <svg class="totp-ring" viewBox="0 0 20 20" aria-hidden="true">
          <circle class="totp-ring-track" cx="10" cy="10" r="${RING_RADIUS}"/>
          <circle class="totp-ring-progress" cx="10" cy="10" r="${RING_RADIUS}"
            stroke-dasharray="${RING_CIRCUMFERENCE.toFixed(2)}"
            stroke-dashoffset="${offset.toFixed(2)}"/>
        </svg>
        <span class="totp-code-text">${formatted}</span>
      `;

      totpBtn.addEventListener('click', async (e) => {
        e.stopPropagation();
        await this._copyAndFillTotp(cred, totpBtn);
      });
      card.appendChild(totpBtn);
    }

    const activate = () => this._fillOrCopyCredential(cred);
    card.addEventListener('click', activate);
    card.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault();
        activate();
      }
    });

    return card;
  }

  _formatTotp(code) {
    const clean = String(code || '').replace(/\s+/g, '');
    return clean.length === 6 ? `${clean.slice(0, 3)} ${clean.slice(3)}` : clean;
  }

  _totpSecondsRemaining() {
    return 30 - (Math.floor(Date.now() / 1000) % 30);
  }

  _startTotpTicker() {
    this._stopTotpTicker();
    this._totpInterval = setInterval(() => {
      const remaining = this._totpSecondsRemaining();
      const offset = RING_CIRCUMFERENCE * (1 - remaining / 30);
      document.querySelectorAll('.totp-ring-progress').forEach((circle) => {
        circle.style.strokeDashoffset = offset.toFixed(2);
      });
      if (remaining === 30 && this.currentState === 'unlocked' && !this.searchQuery && this.siteMatches.length > 0) {
        this._refreshSiteMatchesQuietly();
      }
    }, 1000);
  }

  _stopTotpTicker() {
    if (this._totpInterval) {
      clearInterval(this._totpInterval);
      this._totpInterval = null;
    }
  }

  async _refreshSiteMatchesQuietly() {
    if (!this.activeDomain) return;
    try {
      const resp = await chrome.runtime.sendMessage({
        type: 'searchCredentials',
        domain: this.activeDomain,
        query: null,
        limit: 20,
        formKind: 'login',
        promptUnlock: false
      });
      if (resp?.success) {
        this.siteMatches = resp.data?.credentials || [];
        if (!this.searchQuery) this._renderCurrentItems();
      }
    } catch (_) {}
  }

  async _copyAndFillTotp(cred, totpBtn) {
    try {
      const resp = await chrome.runtime.sendMessage({
        type: 'getTotpCode',
        credentialId: cred.id,
        domain: cred.domain || this.activeDomain || null
      });
      const code = resp?.data?.code || cred.totpCode;
      if (!code) {
        this._showToast('Could not generate 2FA code');
        return;
      }
      await navigator.clipboard.writeText(code);
      if (this.activeTab?.id != null) {
        chrome.tabs.sendMessage(this.activeTab.id, { type: 'fillTotpCode', code }).catch(() => {});
      }
      const label = totpBtn.querySelector('.totp-code-text');
      totpBtn.classList.add('copied');
      if (label) label.textContent = '✓ Copied';
      setTimeout(() => {
        totpBtn.classList.remove('copied');
        if (label) label.textContent = this._formatTotp(code);
      }, 1500);
    } catch (_) {
      this._showToast('Could not copy 2FA code');
    }
  }

  async _fillOrCopyCredential(cred) {
    if (this.activeTab?.id != null && this.activeDomain) {
      try {
        const resp = await chrome.tabs.sendMessage(this.activeTab.id, {
          type: 'fillWithCredential',
          credentialId: cred.id,
          domain: cred.domain || this.activeDomain
        });
        if (resp?.success) {
          window.close();
          return;
        }
      } catch (_) {
        // Tab has no content script (e.g. restricted page); fall back to clipboard copy
      }
    }

    try {
      const fillResp = await chrome.runtime.sendMessage({
        type: 'getCredentialForFill',
        credentialId: cred.id,
        domain: cred.domain || this.activeDomain || ''
      });
      const secret = fillResp?.data?.password || fillResp?.data?.cardNumber || fillResp?.data?.username;
      if (fillResp?.success && secret) {
        await navigator.clipboard.writeText(secret);
        this._showToast(`✓ Copied ${cred.recordType === 'card' ? 'card number' : 'password'}`);
      } else {
        this._showToast(fillResp?.error?.message || 'Unable to access item');
      }
    } catch (_) {
      this._showToast('Unable to fill on this page');
    }
  }

  /* ── Password Generator Sheet ───────────────────────────────────────── */

  _openGenerator() {
    this._generatePassword();
    this.generateModal?.classList.remove('hidden');
  }

  _closeGenerator() {
    this.generateModal?.classList.add('hidden');
  }

  async _generatePasswordValue() {
    const options = {
      length: Math.max(8, Math.min(64, parseInt(this.lengthRange?.value, 10) || 20)),
      useUppercase: this.uppercaseChip?.dataset.checked !== 'false',
      useLowercase: this.lowercaseChip?.dataset.checked !== 'false',
      useNumbers: this.numbersChip?.dataset.checked !== 'false',
      useSymbols: this.symbolsChip?.dataset.checked !== 'false',
      excludeAmbiguous: false
    };

    try {
      const resp = await chrome.runtime.sendMessage({ type: 'generatePassword', options });
      if (resp?.success && resp.data?.password) {
        return resp.data.password;
      }
    } catch (_) {}

    return this._generateLocalPassword(options);
  }

  async _generatePassword() {
    const pw = await this._generatePasswordValue();
    this.generatedValue = pw;
    this._renderGeneratedPreview(pw);
    this._renderStrength(pw);
  }

  _renderGeneratedPreview(pw) {
    if (!this.generatedPasswordPreview) return;
    this.generatedPasswordPreview.innerHTML = '';
    for (const ch of pw) {
      const span = document.createElement('span');
      span.textContent = ch;
      if (/[0-9]/.test(ch)) span.className = 'gen-char-digit';
      else if (/[^A-Za-z0-9]/.test(ch)) span.className = 'gen-char-symbol';
      this.generatedPasswordPreview.appendChild(span);
    }
  }

  _renderStrength(pw) {
    if (!this.genStrengthSegments) return;
    this.genStrengthSegments.className = 'strength-segments';
    let score = 0;
    if (pw.length >= 12) score++;
    if (pw.length >= 16) score++;
    if (/[a-z]/.test(pw) && /[A-Z]/.test(pw)) score++;
    if (/[0-9]/.test(pw)) score++;
    if (/[^A-Za-z0-9]/.test(pw)) score++;
    const level = score >= 5 ? 'level-strong' : score >= 4 ? 'level-good' : score >= 3 ? 'level-fair' : 'level-weak';
    this.genStrengthSegments.classList.add(level);
  }

  _generateLocalPassword(options) {
    const upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    const lower = 'abcdefghijklmnopqrstuvwxyz';
    const digits = '0123456789';
    const symbols = '!@#$%^&*()-_=+[]{};:,.?/';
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

  async _copyGenerated() {
    if (!this.generatedValue) return;
    try {
      await navigator.clipboard.writeText(this.generatedValue);
      this._showToast('✓ Password copied');
    } catch (_) {
      this._showToast('Copy failed');
    }
  }

  async _useGenerated() {
    if (!this.generatedValue) return;
    try {
      await navigator.clipboard.writeText(this.generatedValue);
    } catch (_) {}

    if (this.activeTab?.id != null) {
      try {
        await chrome.tabs.sendMessage(this.activeTab.id, {
          type: 'insertPassword',
          password: this.generatedValue
        });
      } catch (_) {}
    }
    this._closeGenerator();
    this._showToast('✓ Password copied & ready');
  }

  /* ── Add Item Sheet ─────────────────────────────────────────────────── */

  _openNewItem() {
    this._setNewItemType('login');
    this.newItemError?.classList.add('hidden');
    [
      this.newItemUsername, this.newItemPassword, this.newItemTotp,
      this.newItemCardHolder, this.newItemCardNumber, this.newItemCardMonth,
      this.newItemCardYear, this.newItemCardCvc,
      this.newItemFullName, this.newItemEmail, this.newItemPhone, this.newItemAddress
    ].forEach((el) => { if (el) el.value = ''; });
    if (this.newItemPassword) this.newItemPassword.type = 'password';

    if (this.newItemTitle) this.newItemTitle.value = this.activeDomain || '';
    if (this.newItemUrl) this.newItemUrl.value = this.activeOrigin || '';
    this.newItemModal?.classList.remove('hidden');
    setTimeout(() => (this.activeDomain ? this.newItemUsername : this.newItemTitle)?.focus(), 40);
  }

  _setNewItemType(type) {
    this.newItemType = type;
    this.newItemTabs.forEach((tab) => tab.classList.toggle('active', tab.dataset.type === type));
    this.newItemLoginFields?.classList.toggle('hidden', type !== 'login');
    this.newItemCardFields?.classList.toggle('hidden', type !== 'card');
    this.newItemIdentityFields?.classList.toggle('hidden', type !== 'identity');
    this.newItemError?.classList.add('hidden');
  }

  _closeNewItem() {
    this.newItemModal?.classList.add('hidden');
  }

  _showNewItemError(msg) {
    if (!this.newItemError) return;
    this.newItemError.textContent = msg;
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
        this._showNewItemError('Enter a username, password, or 2FA secret.');
        return;
      }
      let domain = this.activeDomain || '';
      try {
        if (url) domain = new URL(url.includes('://') ? url : `https://${url}`).hostname;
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
      this.saveNewItemButton.textContent = 'Saving…';
    }

    try {
      const resp = await chrome.runtime.sendMessage({ type: 'saveCredential', credentialData });
      if (resp?.success) {
        this._closeNewItem();
        await this._loadUnlockedData();
        this._showToast('✓ Saved to NexxPass');
      } else {
        this._showNewItemError(resp?.error?.message || 'Failed to save item.');
      }
    } catch (err) {
      this._showNewItemError(err?.message || 'Failed to save item.');
    } finally {
      if (this.saveNewItemButton) {
        this.saveNewItemButton.disabled = false;
        this.saveNewItemButton.textContent = 'Save';
      }
    }
  }

  _openSettings() {
    chrome.runtime.openOptionsPage?.();
  }

  async _handleLock() {
    try {
      await chrome.runtime.sendMessage({ type: 'lockVault' });
      this.vaultStatus = 'locked';
      this._stopTotpTicker();
      this._showState('locked');
      setTimeout(() => this.masterPasswordInput?.focus(), 40);
    } catch (err) {
      console.error('[NexxPass Popup] Lock error:', err);
    }
  }

  _showToast(message) {
    if (!this.toastBanner) return;
    this.toastBanner.textContent = message;
    this.toastBanner.classList.remove('hidden');
    clearTimeout(this._toastTimer);
    this._toastTimer = setTimeout(() => {
      this.toastBanner?.classList.add('hidden');
    }, 2000);
  }
}

document.addEventListener('DOMContentLoaded', () => {
  window.popupController = new PopupController();
});
