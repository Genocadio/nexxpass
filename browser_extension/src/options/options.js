const NEVER_SAVE_STORAGE_KEY = 'nxpNeverSaveDomains';
const PAUSED_DOMAINS_KEY = 'nxpPausedDomains';
const MENU_TRIGGER_KEY = 'nexxpassMenuTrigger';
const CLIPBOARD_CLEAR_KEY = 'nexxpassClipboardClearSec';
const EMAIL_ALIAS_KEY = 'nexxpassEmailAliasConfig';

/** Applies data-i18n text from _locales (the rest of this page is English for now). */
function localizeOptions() {
  for (const el of document.querySelectorAll('[data-i18n]')) {
    const text = chrome.i18n?.getMessage(el.dataset.i18n);
    if (text) el.textContent = text;
  }
}

async function setupMenuTrigger() {
  const radios = [...document.querySelectorAll('input[name="menuTrigger"]')];
  let current = 'click';
  try {
    const res = await chrome.storage.local.get(MENU_TRIGGER_KEY);
    if (['click', 'icon', 'off'].includes(res?.[MENU_TRIGGER_KEY])) current = res[MENU_TRIGGER_KEY];
  } catch (_) {}
  for (const radio of radios) {
    radio.checked = radio.value === current;
    radio.addEventListener('change', () => {
      if (radio.checked) chrome.storage.local.set({ [MENU_TRIGGER_KEY]: radio.value });
    });
  }
}

/** "Also suggest" switches: cards, addresses and contact info (on unless switched off). */
async function setupSuggestKinds() {
  const boxes = { suggestCards: 'nexxpassSuggestCards', suggestIdentities: 'nexxpassSuggestIdentities' };
  let stored = {};
  try {
    stored = await chrome.storage.local.get(Object.values(boxes));
  } catch (_) {}
  for (const [id, key] of Object.entries(boxes)) {
    const box = document.getElementById(id);
    if (!box) continue;
    box.checked = stored?.[key] !== false;
    box.addEventListener('change', () => chrome.storage.local.set({ [key]: box.checked }));
  }
}

async function setupClipboardClear() {
  const radios = [...document.querySelectorAll('input[name="clipboardClearSec"]')];
  let current = '30';
  try {
    const res = await chrome.storage.local.get(CLIPBOARD_CLEAR_KEY);
    const val = res?.[CLIPBOARD_CLEAR_KEY];
    if ([0, 30, 60].includes(val)) current = String(val);
  } catch (_) {}
  for (const radio of radios) {
    radio.checked = radio.value === current;
    radio.addEventListener('change', () => {
      if (radio.checked) chrome.storage.local.set({ [CLIPBOARD_CLEAR_KEY]: Number(radio.value) });
    });
  }
}

async function setupEmailAlias() {
  const providerEl = document.getElementById('aliasProvider');
  const domainRow = document.getElementById('aliasDomainRow');
  const domainEl = document.getElementById('aliasCustomDomain');
  const keyRow = document.getElementById('aliasApiKeyRow');
  const keyEl = document.getElementById('aliasApiKey');
  const savedNote = document.getElementById('aliasSavedNote');
  if (!providerEl) return;

  let cfg = { provider: 'off', customDomain: '', apiKey: '' };
  try {
    const res = await chrome.storage.local.get(EMAIL_ALIAS_KEY);
    if (res?.[EMAIL_ALIAS_KEY] && typeof res[EMAIL_ALIAS_KEY] === 'object') {
      cfg = { ...cfg, ...res[EMAIL_ALIAS_KEY] };
    }
  } catch (_) {}

  providerEl.value = cfg.provider || 'off';
  if (domainEl) domainEl.value = cfg.customDomain || '';
  if (keyEl) keyEl.value = cfg.apiKey || '';

  const syncVisibility = () => {
    const p = providerEl.value;
    domainRow?.classList.toggle('hidden', p !== 'custom' && p !== 'addy');
    keyRow?.classList.toggle('hidden', !['simplelogin', 'addy', 'fastmail', 'duckduckgo'].includes(p));
  };
  syncVisibility();

  let noteTimer = null;
  const persist = async () => {
    const next = {
      provider: providerEl.value,
      customDomain: (domainEl?.value || '').trim().toLowerCase().replace(/^@+/, ''),
      apiKey: (keyEl?.value || '').trim()
    };
    try {
      await chrome.storage.local.set({ [EMAIL_ALIAS_KEY]: next });
      if (savedNote) {
        savedNote.classList.remove('hidden');
        clearTimeout(noteTimer);
        noteTimer = setTimeout(() => savedNote.classList.add('hidden'), 1500);
      }
    } catch (_) {}
  };

  providerEl.addEventListener('change', () => { syncVisibility(); persist(); });
  domainEl?.addEventListener('change', persist);
  keyEl?.addEventListener('change', persist);
}

document.addEventListener('DOMContentLoaded', () => {
  localizeOptions();
  setupMenuTrigger();
  setupSuggestKinds();
  setupEmailAlias();
  setupClipboardClear();
  const toggle = document.getElementById('defaultManagerToggle');
  const statusEl = document.getElementById('defaultManagerStatus');
  const openBrowserBtn = document.getElementById('openBrowserPasswordSettings');
  const connText = document.getElementById('connectionStatusText');
  const connPill = document.getElementById('connectionPill');
  const testConnBtn = document.getElementById('testConnectionBtn');
  const pausedSitesList = document.getElementById('pausedSitesList');
  const neverSaveList = document.getElementById('neverSaveList');

  const isFirefox = /\bFirefox\//i.test(navigator.userAgent || '');

  async function refreshDefaultManagerState() {
    if (!chrome.privacy?.services?.passwordSavingEnabled) {
      statusEl.textContent = isFirefox
        ? 'Manage built-in password prompts in Firefox Settings → Privacy & Security.'
        : 'Browser privacy API unavailable in this browser. Use Browser Password Settings below.';
      toggle.disabled = true;
      return;
    }

    try {
      const details = await chrome.privacy.services.passwordSavingEnabled.get({});
      const isNexxPassDefault = details.value === false;
      toggle.checked = isNexxPassDefault;
      statusEl.textContent = isNexxPassDefault
        ? 'NexxPass is set as your default browser password manager (built-in prompt disabled).'
        : 'Browser built-in password saving is currently enabled.';
    } catch (err) {
      statusEl.textContent = `Could not read browser setting: ${err.message}`;
    }
  }

  async function setAsDefault(enabled) {
    if (!chrome.privacy?.services?.passwordSavingEnabled) return;
    try {
      await chrome.privacy.services.passwordSavingEnabled.set({ value: !enabled });
      await refreshDefaultManagerState();
    } catch (err) {
      statusEl.textContent = `Could not update setting: ${err.message}`;
    }
  }

  async function checkConnection() {
    connText.textContent = 'Checking connection to NexxPass desktop app…';
    if (connPill) {
      connPill.textContent = 'Checking';
      connPill.className = 'status-pill';
    }
    try {
      const resp = await chrome.runtime.sendMessage({ type: 'getVaultStatus' });
      if (resp?.success) {
        const status = resp.data?.status || 'unknown';
        connText.textContent = `Connected to NexxPass desktop app (vault is ${status}).`;
        if (connPill) {
          connPill.textContent = status === 'unlocked' ? 'Unlocked' : 'Locked';
          connPill.className = `status-pill ${status === 'unlocked' ? 'ok' : 'warn'}`;
        }
      } else {
        const code = resp?.error?.code || '';
        if (code === 'EXTENSION_REVOKED' || code === 'BROWSER_NOT_ALLOWED') {
          connText.textContent = 'Access for this browser was revoked in NexxPass settings. Re-request access from the extension popup or uninstall it.';
          if (connPill) {
            connPill.textContent = 'Revoked';
            connPill.className = 'status-pill warn';
          }
        } else if (code === 'APPROVAL_REQUIRED') {
          connText.textContent = 'This browser needs approval in NexxPass. Click the extension icon to request access.';
          if (connPill) {
            connPill.textContent = 'Approval Needed';
            connPill.className = 'status-pill warn';
          }
        } else if (code === 'EXTENSION_DISABLED') {
          connText.textContent = 'Browser extension support is turned off in NexxPass Settings → Browsers.';
          if (connPill) {
            connPill.textContent = 'Disabled';
            connPill.className = 'status-pill warn';
          }
        } else {
          connText.textContent = resp?.error?.message || 'NexxPass desktop app is not reachable.';
          if (connPill) {
            connPill.textContent = 'Offline';
            connPill.className = 'status-pill warn';
          }
        }
      }
    } catch (err) {
      connText.textContent = `Connection error: ${err.message}`;
      if (connPill) {
        connPill.textContent = 'Offline';
        connPill.className = 'status-pill warn';
      }
    }
  }

  async function renderPausedDomains() {
    if (!pausedSitesList) return;
    pausedSitesList.textContent = '';
    try {
      const res = await chrome.storage.local.get(PAUSED_DOMAINS_KEY);
      const domains = Array.isArray(res?.[PAUSED_DOMAINS_KEY]) ? res[PAUSED_DOMAINS_KEY] : [];
      if (domains.length === 0) {
        const empty = document.createElement('p');
        empty.className = 'domain-empty';
        empty.textContent = chrome.i18n?.getMessage('optNoPausedSites') || 'No paused sites yet.';
        pausedSitesList.appendChild(empty);
        return;
      }
      domains.forEach((domain) => {
        const row = document.createElement('div');
        row.className = 'domain-row';
        const label = document.createElement('span');
        label.textContent = domain;
        const removeBtn = document.createElement('button');
        removeBtn.type = 'button';
        removeBtn.className = 'btn btn-glass btn-sm';
        removeBtn.textContent = chrome.i18n?.getMessage('optResumeSite') || 'Resume';
        removeBtn.addEventListener('click', async () => {
          const next = domains.filter((d) => d !== domain);
          await chrome.storage.local.set({ [PAUSED_DOMAINS_KEY]: next });
          renderPausedDomains();
        });
        row.appendChild(label);
        row.appendChild(removeBtn);
        pausedSitesList.appendChild(row);
      });
    } catch (_) {
      const empty = document.createElement('p');
      empty.className = 'domain-empty';
      empty.textContent = chrome.i18n?.getMessage('optNoPausedSites') || 'No paused sites yet.';
      pausedSitesList.appendChild(empty);
    }
  }

  async function renderNeverSaveDomains() {
    if (!neverSaveList) return;
    neverSaveList.textContent = '';
    try {
      const res = await chrome.storage.local.get(NEVER_SAVE_STORAGE_KEY);
      const domains = Array.isArray(res?.[NEVER_SAVE_STORAGE_KEY]) ? res[NEVER_SAVE_STORAGE_KEY] : [];
      if (domains.length === 0) {
        const empty = document.createElement('p');
        empty.className = 'domain-empty';
        empty.textContent = chrome.i18n?.getMessage('optNoNeverSaveSites') || 'No sites yet.';
        neverSaveList.appendChild(empty);
        return;
      }
      domains.forEach((domain) => {
        const row = document.createElement('div');
        row.className = 'domain-row';
        const label = document.createElement('span');
        label.textContent = domain;
        const removeBtn = document.createElement('button');
        removeBtn.type = 'button';
        removeBtn.className = 'btn btn-glass btn-sm';
        removeBtn.textContent = chrome.i18n?.getMessage('optRemoveSite') || 'Remove';
        removeBtn.addEventListener('click', async () => {
          const next = domains.filter((d) => d !== domain);
          await chrome.storage.local.set({ [NEVER_SAVE_STORAGE_KEY]: next });
          renderNeverSaveDomains();
        });
        row.appendChild(label);
        row.appendChild(removeBtn);
        neverSaveList.appendChild(row);
      });
    } catch (_) {
      const empty = document.createElement('p');
      empty.className = 'domain-empty';
      empty.textContent = 'Unable to load excluded sites.';
      neverSaveList.appendChild(empty);
    }
  }

  toggle?.addEventListener('change', () => setAsDefault(toggle.checked));
  openBrowserBtn?.addEventListener('click', async () => {
    if (isFirefox) {
      statusEl.textContent = 'In Firefox, open about:preferences#privacy in the address bar to manage built-in logins.';
      return;
    }
    try {
      await chrome.tabs.create({ url: 'chrome://password-manager/settings' });
    } catch (_) {
      statusEl.textContent = 'Open your browser Settings → Passwords to manage built-in prompts.';
    }
  });
  testConnBtn?.addEventListener('click', checkConnection);

  if (isFirefox && openBrowserBtn) {
    openBrowserBtn.textContent = 'How to open Firefox Password Settings';
  }

  refreshDefaultManagerState();
  checkConnection();
  renderPausedDomains();
  renderNeverSaveDomains();
  chrome.storage.onChanged?.addListener((changes, area) => {
    if (area !== 'local') return;
    if (changes[PAUSED_DOMAINS_KEY]) renderPausedDomains();
    if (changes[NEVER_SAVE_STORAGE_KEY]) renderNeverSaveDomains();
  });
});
