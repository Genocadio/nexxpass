// The background script in a node sandbox: a fake chrome.* API and a fake
// native-messaging client stand in for the browser and the desktop app.
// Covers who may ask for what, which site a request acts for, fill grants,
// saves from a page, the save prompt handed to the next page, and the
// right-click menu / shortcut routing.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.join(__dirname, '..');
const EXT = 'chrome-extension://nexxpass-test/';

function event() {
  const fns = [];
  return { fns, addListener: (fn) => fns.push(fn), fire: (...a) => fns.map((fn) => fn(...a)) };
}

function makeChrome() {
  const session = {};
  const sent = [];
  const menus = [];
  return {
    sent,
    menus,
    session,
    runtime: {
      id: 'nexxpass-test',
      getURL: (p) => EXT + p,
      onMessage: event(),
      onInstalled: event(),
      onStartup: event(),
      sendMessage: async () => ({})
    },
    tabs: {
      onActivated: event(),
      onRemoved: event(),
      onUpdated: event(),
      query: async () => [{ id: 7 }],
      sendMessage: (tabId, message, options) => { sent.push({ tabId, message, options }); return Promise.resolve({}); }
    },
    alarms: { create() {}, onAlarm: event() },
    action: { setIcon: async () => {}, setBadgeText() {}, openPopup: async () => {} },
    storage: {
      session: {
        get: async (key) => (key in session ? { [key]: structuredClone(session[key]) } : {}),
        set: async (obj) => { Object.assign(session, structuredClone(obj)); }
      },
      local: { get: async () => ({}), set: async () => {} }
    },
    contextMenus: {
      removeAll: (cb) => { menus.length = 0; cb?.(); },
      create: (item) => menus.push(item),
      onClicked: event()
    },
    commands: { onCommand: event() },
    i18n: { getMessage: (k) => `msg:${k}` }
  };
}

// The desktop app: two logins for bank.example, a card, and a log of calls.
function makeNative() {
  const calls = [];
  const logins = {
    c1: { id: 'c1', username: 'alice', password: 'pw-c1' },
    c2: { id: 'c2', username: 'bob', password: 'pw-c2' }
  };
  const rec = (name, fn) => (...args) => { calls.push({ name, args }); return Promise.resolve(fn(...args)); };
  return {
    calls,
    called: (name) => calls.filter((c) => c.name === name),
    getVaultStatus: rec('getVaultStatus', () => ({ success: true, data: { status: 'unlocked' } })),
    searchCredentials: rec('searchCredentials', (domain) => ({
      success: true,
      data: { credentials: domain === 'bank.example' ? Object.values(logins).map(({ password, ...c }) => ({ ...c })) : [] }
    })),
    fillCredential: rec('fillCredential', (id) => {
      if (id === 'card1') return { success: true, data: { recordType: 'card', number: '4242' } };
      const l = logins[id];
      return l ? { success: true, data: { recordType: 'login', username: l.username, password: l.password } } : { success: false };
    }),
    saveCredential: rec('saveCredential', () => ({ success: true, data: { id: 'saved' } })),
    getTotpCode: rec('getTotpCode', () => ({ success: true, data: { code: '123456' } })),
    lockVault: rec('lockVault', () => ({ success: true })),
    getVaultMetadata: rec('getVaultMetadata', () => ({ success: true, data: {} })),
    generatePassword: rec('generatePassword', () => ({ success: true, data: { password: 'x' } })),
    ping: rec('ping', () => ({ success: true })),
    requestAccess: rec('requestAccess', () => ({ success: true })),
    unlockVault: rec('unlockVault', () => ({ success: true })),
    send: rec('send', () => ({ success: true }))
  };
}

const chrome = makeChrome();
const native = makeNative();
const quiet = { log() {}, warn() {}, error() {}, info() {}, debug() {} };
const context = vm.createContext({
  chrome, console: quiet, nativeMessaging: native, setTimeout, clearTimeout, setInterval, clearInterval,
  URL, structuredClone, Promise, Date, Math, JSON
});
context.globalThis = context;
for (const file of ['src/lib/sender-trust.js', 'src/background/background.js']) {
  vm.runInContext(fs.readFileSync(path.join(root, file), 'utf8'), context, { filename: file });
}

const popup = { id: 'nexxpass-test', url: `${EXT}src/popup/popup.html` };
const page = (tabId, url, frameId = 0, topUrl = url) => ({ id: 'nexxpass-test', tab: { id: tabId, url: topUrl }, frameId, url });
const bank = page(7, 'https://bank.example/login');
const plain = (v) => JSON.parse(JSON.stringify(v ?? null));
const send = (request, sender) => new Promise((resolve) => chrome.runtime.onMessage.fns[0](request, sender, resolve));

(async () => {
  await new Promise((r) => setTimeout(r, 10)); // _initialize

  // --- Popup-only requests are refused from pages
  for (const type of ['searchCredentials', 'getVaultMetadata', 'getTotpCode', 'lockVault', 'authorizeFill']) {
    const r = await send({ type, credentialId: 'c1', tabId: 7, query: '' }, bank);
    assert.equal(r.error?.code, 'FORBIDDEN_SENDER', `${type} from a page`);
  }
  assert.equal(native.called('lockVault').length, 0, 'vault not locked by a page');
  assert.equal(native.called('getTotpCode').length, 0);
  await send({ type: 'searchCredentials', query: 'bank' }, popup);
  assert.equal(native.called('searchCredentials').length, 1, 'popup may search');

  // --- The site comes from the browser, not the request
  native.calls.length = 0;
  const menu = await send({ type: 'showAutofillMenu', domain: 'evil.example', formKind: 'login' }, bank);
  assert.equal(native.called('searchCredentials')[0].args[0], 'bank.example', 'searched for the sender\'s site');
  assert.deepEqual(menu.credentials.map((c) => c.id), ['c1', 'c2']);
  const noSite = await send({ type: 'showAutofillMenu', domain: 'bank.example' }, page(7, 'about:blank'));
  assert.equal(noSite.error?.code, 'INVALID_ORIGIN', 'a frame with no web origin gets nothing');

  // --- Fill grants: only what the menu offered to this tab and frame
  native.calls.length = 0;
  const filled = await send({ type: 'getCredentialForFill', credentialId: 'c2', domain: 'evil.example' }, bank);
  assert.equal(filled.data?.password, 'pw-c2', 'offered entry fills');
  assert.deepEqual(native.called('fillCredential')[0].args.slice(0, 2), ['c2', 'bank.example']);
  assert.equal((await send({ type: 'getCredentialForFill', credentialId: 'c9' }, bank)).error?.code, 'FILL_NOT_OFFERED', 'entry not offered');
  assert.equal((await send({ type: 'getCredentialForFill', credentialId: 'c1' }, page(7, 'https://bank.example/frame', 3))).error?.code,
    'FILL_NOT_OFFERED', 'other frame of the same tab');
  assert.equal((await send({ type: 'getCredentialForFill', credentialId: 'c1' }, page(8, 'https://bank.example/login'))).error?.code,
    'FILL_NOT_OFFERED', 'other tab');

  // --- The entry used last on a site is listed first
  const again = await send({ type: 'showAutofillMenu', formKind: 'login' }, bank);
  assert.deepEqual(again.credentials.map((c) => c.id), ['c2', 'c1']);

  // --- A popup pick grants the whole tab briefly; cards stay out of third-party frames
  await send({ type: 'authorizeFill', tabId: 9, credentialId: 'card1' }, popup);
  const top9 = 'https://shop.example/checkout';
  assert.equal((await send({ type: 'getCredentialForFill', credentialId: 'card1' }, page(9, top9))).data?.number, '4242');
  assert.equal((await send({ type: 'getCredentialForFill', credentialId: 'card1' }, page(9, 'https://shop.example/pay', 2, top9))).data?.number,
    '4242', 'same-origin frame');
  assert.equal((await send({ type: 'getCredentialForFill', credentialId: 'card1' }, page(9, 'https://ads.example/x', 4, top9))).error?.code,
    'CROSS_ORIGIN_FRAME', 'third-party frame');

  // --- The popup may fill on a page with no site; the app is told so
  native.calls.length = 0;
  await send({ type: 'getCredentialForFill', credentialId: 'c1', domain: '' }, popup);
  await send({ type: 'getCredentialForFill', credentialId: 'c1', domain: 'bank.example' }, popup);
  assert.equal(JSON.stringify(native.called('fillCredential').map((c) => c.args[2])), '[{"unboundDomain":true},{"unboundDomain":false}]');

  // --- Navigating ends the tab's grants
  chrome.tabs.onUpdated.fire(7, { url: 'https://bank.example/home' });
  await new Promise((r) => setTimeout(r, 5));
  assert.equal((await send({ type: 'getCredentialForFill', credentialId: 'c2' }, bank)).error?.code, 'FILL_NOT_OFFERED');

  // --- Capture: the site is forced, the matching login is found by username
  const cap = await send({
    type: 'capturePendingSave',
    capture: { recordType: 'login', username: 'alice', password: 'new-pw', domain: 'evil.example', url: 'https://evil.example/' }
  }, bank);
  assert.equal(cap.matchedCredential?.id, 'c1');
  assert.equal(cap.alreadySaved, false);
  assert.equal(chrome.session.pendingSaveByTab['7'].capture.domain, 'bank.example', 'capture bound to the sender\'s site');
  assert.equal(chrome.session.pendingSaveByTab['7'].capture.url, 'https://bank.example/login');

  // Handed to the next page of the same site, not another site
  const next = await send({ type: 'contentScriptReady', url: 'https://bank.example/home' }, page(7, 'https://bank.example/home'));
  assert.equal(next.pendingSave?.capture?.username, 'alice', 'next page on the site gets the prompt');
  const elsewhere = await send({ type: 'contentScriptReady' }, page(7, 'https://other.example/'));
  assert.equal(elsewhere.pendingSave, null, 'another site does not');

  // --- Saving from a page saves the capture, not what the page sends
  assert.equal((await send({ type: 'saveCredential', credentialData: { existingId: 'c2' } }, bank)).error?.code, 'INVALID_PARAMS',
    'cannot update an entry the capture did not match');
  assert.equal((await send({ type: 'saveCredential', credentialData: {} }, page(7, 'https://other.example/'))).error?.code, 'DOMAIN_MISMATCH');
  assert.equal((await send({ type: 'saveCredential', credentialData: {} }, page(5, 'https://bank.example/'))).error?.code, 'NO_PENDING_SAVE');
  native.calls.length = 0;
  await send({ type: 'saveCredential', credentialData: { username: 'mallory', password: 'evil', domain: 'evil.example', existingId: 'c1' } }, bank);
  const saved = native.called('saveCredential')[0].args[0];
  assert.deepEqual([saved.username, saved.password, saved.domain, saved.existingId], ['alice', 'new-pw', 'bank.example', 'c1']);

  // Already saved (same password): no prompt, pending dropped
  const same = await send({ type: 'capturePendingSave', capture: { recordType: 'login', username: 'bob', password: 'pw-c2' } }, bank);
  assert.equal(same.alreadySaved, true);
  assert.equal(chrome.session.pendingSaveByTab['7'], undefined);
  // No username on the page and several logins: a change form saves as new
  const change = await send({ type: 'capturePendingSave', capture: { recordType: 'login', password: 'n', isPasswordChange: true } }, bank);
  assert.equal(change.matchedCredential, null);
  // A pending save is forgotten when its tab closes
  chrome.tabs.onRemoved.fire(7);
  await new Promise((r) => setTimeout(r, 5));
  assert.equal(chrome.session.pendingSaveByTab['7'], undefined);

  // --- Right-click menu and shortcut
  chrome.runtime.onInstalled.fire();
  assert.deepEqual(chrome.menus.map((m) => m.id),
    ['nexxpass', 'nexxpass:fill', 'nexxpass:sep', 'nexxpass:use-username', 'nexxpass:use-password', 'nexxpass:forget-fields']);
  assert.ok(chrome.menus.every((m) => m.contexts.includes('editable')), 'only on editable fields');
  assert.equal(chrome.menus[1].title, 'msg:ctxShowSuggestions', 'localised titles');
  chrome.contextMenus.onClicked.fire({ menuItemId: 'nexxpass:use-password', frameId: 3 }, { id: 7 });
  chrome.contextMenus.onClicked.fire({ menuItemId: 'other-extension-item', frameId: 0 }, { id: 7 });
  assert.deepEqual(plain(chrome.sent), [{ tabId: 7, message: { type: 'manualAction', action: 'use-password' }, options: { frameId: 3 } }],
    'sent to the clicked frame only');
  chrome.sent.length = 0;
  chrome.commands.onCommand.fire('fill-focused-field', { id: 7 });
  chrome.commands.onCommand.fire('something-else', { id: 7 });
  assert.deepEqual(plain(chrome.sent), [{ tabId: 7, message: { type: 'manualAction', action: 'fill-focused' } }],
    'shortcut goes to every frame of the tab');

  console.log('background tests passed');
})().catch((err) => { console.error(err); process.exit(1); });
