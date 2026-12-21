const NEVER_SAVE_STORAGE_KEY = 'nxpNeverSaveDomains';

document.addEventListener('DOMContentLoaded', () => {
  const toggle = document.getElementById('defaultManagerToggle');
  const statusEl = document.getElementById('defaultManagerStatus');
  const openBrowserBtn = document.getElementById('openBrowserPasswordSettings');
  const connText = document.getElementById('connectionStatusText');
  const connPill = document.getElementById('connectionPill');
  const testConnBtn = document.getElementById('testConnectionBtn');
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

  async function renderNeverSaveDomains() {
    if (!neverSaveList) return;
    neverSaveList.innerHTML = '';
    try {
      const res = await chrome.storage.local.get(NEVER_SAVE_STORAGE_KEY);
      const domains = Array.isArray(res?.[NEVER_SAVE_STORAGE_KEY]) ? res[NEVER_SAVE_STORAGE_KEY] : [];
      if (domains.length === 0) {
        const empty = document.createElement('p');
        empty.className = 'domain-empty';
        empty.textContent = 'No excluded sites yet.';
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
        removeBtn.textContent = 'Remove';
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
  renderNeverSaveDomains();
});
