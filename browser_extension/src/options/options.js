document.addEventListener('DOMContentLoaded', () => {
  const toggle = document.getElementById('defaultManagerToggle');
  const statusEl = document.getElementById('defaultManagerStatus');
  const openBrowserBtn = document.getElementById('openBrowserPasswordSettings');
  const connText = document.getElementById('connectionStatusText');
  const testConnBtn = document.getElementById('testConnectionBtn');

  async function refreshDefaultManagerState() {
    if (!chrome.privacy?.services?.passwordSavingEnabled) {
      statusEl.textContent = 'Browser privacy API unavailable in this browser. Use Browser Password Settings below.';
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
    connText.textContent = 'Checking connection to NexxPass desktop app...';
    try {
      const resp = await chrome.runtime.sendMessage({ type: 'getVaultStatus' });
      if (resp?.success) {
        connText.textContent = `Connected to NexxPass (vault is ${resp.data?.status || 'unknown'}).`;
      } else {
        connText.textContent = resp?.error?.message || 'NexxPass desktop app is not reachable.';
      }
    } catch (err) {
      connText.textContent = `Connection error: ${err.message}`;
    }
  }

  toggle?.addEventListener('change', () => setAsDefault(toggle.checked));
  openBrowserBtn?.addEventListener('click', () => {
    chrome.tabs.create({ url: 'chrome://password-manager/settings' });
  });
  testConnBtn?.addEventListener('click', checkConnection);

  refreshDefaultManagerState();
  checkConnection();
});
