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
  const local = {};
  const sent = [];
  const menus = [];
  return {
    sent,
    menus,
    session,
    local,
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
      local: {
        get: async (key) => {
          if (typeof key === 'string') return key in local ? { [key]: structuredClone(local[key]) } : {};
          return structuredClone(local);
        },
        set: async (obj) => { Object.assign(local, structuredClone(obj)); }
      }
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
    blockSite: rec('blockSite', () => ({ success: true, data: { blocked: true } })),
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

  // --- A page blocks only its own site, and the popup blocks nothing
  native.calls.length = 0;
  const blocked = await send({ type: 'blockSite', domain: 'victim.example' }, bank);
  assert.equal(blocked.success, true);
  assert.deepEqual(native.called('blockSite').map((c) => c.args[0]), ['bank.example'], 'the sender\'s site, not the request\'s');
  const fromPopup = await send({ type: 'blockSite', domain: 'bank.example' }, popup);
  assert.equal(fromPopup.error?.code, 'FORBIDDEN_SENDER', 'the popup names no page');
  assert.equal(native.called('blockSite').length, 1);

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

  // --- The entry used last on a site is listed first (and tagged lastUsed)
  const again = await send({ type: 'showAutofillMenu', formKind: 'login' }, bank);
  assert.deepEqual(again.credentials.map((c) => c.id), ['c2', 'c1']);
  assert.equal(again.credentials[0].lastUsed, true, 'top entry tagged as lastUsed');
  assert.equal(Boolean(again.credentials[1].lastUsed), false, 'other entries not tagged');

  // --- The app's own tag (it remembers across browser restarts) wins over
  // this browser session's memory
  const realSearch = native.searchCredentials;
  native.searchCredentials = (...args) => realSearch(...args).then((r) => {
    r.data.credentials.find((c) => c.id === 'c1').lastUsed = true;
    return r;
  });
  const tagged = await send({ type: 'showAutofillMenu', formKind: 'login' }, bank);
  native.searchCredentials = realSearch;
  assert.deepEqual(tagged.credentials.map((c) => c.id), ['c1', 'c2'], 'the app\'s order is kept');
  assert.deepEqual(tagged.credentials.map((c) => Boolean(c.lastUsed)), [true, false], 'only the app\'s entry is tagged');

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
  // No username on the page and several logins: a change/reset form does not
  // guess one account, but returns siteCredentials so the user can pick Update or Save.
  const change = await send({ type: 'capturePendingSave', capture: { recordType: 'login', password: 'n', isPasswordChange: true } }, bank);
  assert.equal(change.matchedCredential, null);
  assert.deepEqual(change.siteCredentials.map((c) => c.id), ['c1', 'c2'], 'siteCredentials offered for Update picker');
  native.calls.length = 0;
  const updPicked = await send({ type: 'saveCredential', credentialData: { existingId: 'c2' } }, bank);
  assert.equal(updPicked.success, true, 'updating a site login chosen in the banner succeeds');
  assert.equal(native.called('saveCredential')[0].args[0].existingId, 'c2');
  assert.equal((await send({ type: 'saveCredential', credentialData: { existingId: 'other-site-id' } }, bank)).error?.code,
    'INVALID_PARAMS', 'cannot update an id that does not belong to this site');

  // Passkey authenticatePasskey normalizes missing rpId in requestJson
  native.calls.length = 0;
  await send({ type: 'authenticatePasskey', requestJson: JSON.stringify({ challenge: 'AQID' }), credentialId: 'pk1' }, bank);
  const authArgs = native.called('send').find((c) => c.args[0] === 'authenticatePasskey')?.args[1];
  assert.equal(JSON.parse(authArgs.requestJson).rpId, 'bank.example', 'missing rpId filled from trusted sender host');

  // --- Inline edit before saving: title, username (on new save), and valid folderUuid
  native.getVaultMetadata = () => Promise.resolve({
    success: true,
    data: { folders: [{ uuid: 'f-work', name: 'Work' }, { uuid: 'f-personal', name: 'Personal' }] }
  });
  const capForEdit = await send({
    type: 'capturePendingSave',
    capture: { recordType: 'login', username: '', password: 'reset-pw', isPasswordChange: true }
  }, bank);
  assert.deepEqual(capForEdit.folders.map((f) => f.uuid), ['f-work', 'f-personal'], 'folders passed to save banner');
  native.calls.length = 0;
  await send({
    type: 'saveCredential',
    credentialData: { editedTitle: 'My Bank', editedUsername: 'reset@bank.example', folderUuid: 'f-work' }
  }, bank);
  const editedSaved = native.called('saveCredential')[0].args[0];
  assert.deepEqual([editedSaved.title, editedSaved.username, editedSaved.folderUuid, editedSaved.password],
    ['My Bank', 'reset@bank.example', 'f-work', 'reset-pw'], 'inline edits applied while password stays capture-bound');
  // Unknown folder UUID is ignored
  native.calls.length = 0;
  await send({ type: 'saveCredential', credentialData: { folderUuid: 'evil-folder' } }, bank);
  assert.equal(native.called('saveCredential')[0].args[0].folderUuid, undefined, 'unlisted folder UUID rejected');

  // --- Inline cross-vault search inside the popover (bounded + cross-domain grant)
  native.searchCredentials = (...args) => {
    native.calls.push({ name: 'searchCredentials', args });
    return Promise.resolve({
      success: true,
      data: { credentials: [{ id: 'c1', title: 'Other Bank', username: 'alice', domain: 'other.example', recordType: 'login' }] }
    });
  };
  const inlineRes = await send({ type: 'searchInlineVault', query: 'other' }, bank);
  assert.equal(inlineRes.success, true);
  assert.deepEqual(inlineRes.credentials.map((c) => c.id), ['c1']);
  native.calls.length = 0;
  const crossFill = await send({ type: 'getCredentialForFill', credentialId: 'c1' }, bank);
  assert.equal(crossFill.data?.password, 'pw-c1', 'inline-search pick fills across domains');
  assert.equal(native.called('fillCredential')[0].args[2]?.unboundDomain, true, 'inline search uses unboundDomain');

  // --- Cross-iframe payment card autofill (Stripe sibling frames filled, ads.example blocked)
  const shopTop = 'https://shop.example/checkout';
  const stripeNum = page(11, 'https://js.stripe.com/v3/num.html', 1, shopTop);
  const stripeExp = page(11, 'https://js.stripe.com/v3/exp.html', 2, shopTop);
  const topFrame = page(11, shopTop, 0, shopTop);
  const adFrame = page(11, 'https://ads.example/ad.html', 3, shopTop);
  await send({ type: 'contentScriptReady', url: shopTop }, topFrame);
  await send({ type: 'contentScriptReady', url: stripeNum.url }, stripeNum);
  await send({ type: 'contentScriptReady', url: stripeExp.url }, stripeExp);
  await send({ type: 'contentScriptReady', url: adFrame.url }, adFrame);
  // Offer card1 in stripeNum frame
  native.searchCredentials = (...args) => {
    native.calls.push({ name: 'searchCredentials', args });
    return Promise.resolve({ success: true, data: { credentials: [{ id: 'card1', title: 'Visa', recordType: 'card' }] } });
  };
  await send({ type: 'showAutofillMenu', formKind: 'card' }, stripeNum);
  chrome.sent.length = 0;
  const fanout = await send({ type: 'fillCardAcrossFrames', credentialId: 'card1' }, stripeNum);
  assert.equal(fanout.success, true);
  assert.equal(fanout.filledFrames, 2, 'fills top frame + sibling Stripe frame, excludes adFrame');
  assert.deepEqual(chrome.sent.map((s) => s.options.frameId).sort(), [0, 2], 'ads frameId 3 never receives card');
  assert.equal(chrome.sent.every((s) => s.message.type === 'fillCardFrame'), true);
  chrome.sent.length = 0;

  // --- Passkey attach to existing login: targets exclude logins that already have a passkey; forged UUID rejected
  const origSearch = native.searchCredentials;
  const origSend = native.send;
  native.searchCredentials = (...args) => {
    native.calls.push({ name: 'searchCredentials', args });
    return Promise.resolve({
      success: true,
      data: {
        credentials: [
          { id: 'login-plain', title: 'Bank', username: 'alice@bank.example' },
          { id: 'login-has-pk', title: 'Bank', username: 'bob@bank.example' }
        ]
      }
    });
  };
  native.send = (action, params, opts) => {
    native.calls.push({ name: 'send', args: [action, params, opts] });
    if (action === 'discoverPasskeys') {
      return Promise.resolve({ success: true, data: { passkeys: [{ credentialId: 'pk-b', recordUuid: 'login-has-pk' }] } });
    }
    if (action === 'registerPasskey') {
      return Promise.resolve({ success: true, data: { recordUuid: params.recordUuid || 'new-pk', registrationResponseJson: '{}' } });
    }
    return origSend(action, params, opts);
  };
  const attachTargets = await send({ type: 'getPasskeyAttachTargets', rpId: 'bank.example' }, bank);
  assert.equal(attachTargets.success, true);
  assert.deepEqual(attachTargets.logins.map((l) => l.id), ['login-plain'], 'filters out login that already has a passkey');

  const forgedAttach = await send({
    type: 'registerPasskey',
    requestJson: JSON.stringify({ publicKey: { rp: { id: 'bank.example' } } }),
    recordUuid: 'login-has-pk'
  }, bank);
  assert.equal(forgedAttach.success, false);
  assert.equal(forgedAttach.error.code, 'INVALID_PARAMS', 'forged recordUuid rejected');

  native.calls.length = 0;
  const okAttach = await send({
    type: 'registerPasskey',
    requestJson: JSON.stringify({ publicKey: { rp: { id: 'bank.example' } } }),
    recordUuid: 'login-plain'
  }, bank);
  assert.equal(okAttach.success, true);
  assert.equal(native.called('send').at(-1).args[1].recordUuid, 'login-plain', 'granted recordUuid forwarded to native registerPasskey');
  native.searchCredentials = origSearch;
  native.send = origSend;

  // --- Clipboard auto-clear scheduling
  const clipScheduled = await send({ type: 'scheduleClipboardClear', delaySec: 30 }, bank);
  assert.equal(clipScheduled.success, true);
  assert.equal(clipScheduled.scheduled, true);
  const clipOff = await send({ type: 'scheduleClipboardClear', delaySec: 0 }, bank);
  assert.equal(clipOff.success, true);
  assert.equal(clipOff.scheduled, false);

  // --- Port-aware domain forwarding for local dev apps
  const devApp = page(12, 'http://localhost:3000/login');
  native.calls.length = 0;
  await send({ type: 'showAutofillMenu', formKind: 'login' }, devApp);
  assert.equal(native.called('searchCredentials')[0].args[0], 'localhost:3000', 'preserves explicit port for localhost');

  // --- Masked / Alias email config hides secrets and generates custom domain alias
  chrome.local.nexxpassEmailAliasConfig = { provider: 'simplelogin', apiKey: 'sl-secret-key', customDomain: '' };
  const aliasCfg = await send({ type: 'getEmailAliasConfig' }, bank);
  assert.deepEqual(plain(aliasCfg), { success: true, enabled: true, provider: 'simplelogin' }, 'never exposes apiKey to content script');
  chrome.local.nexxpassEmailAliasConfig = { provider: 'custom', customDomain: 'aliases.example.net', apiKey: '' };
  const customAlias = await send({ type: 'generateEmailAlias' }, bank);
  assert.equal(customAlias.success, true);
  assert.match(customAlias.email, /^bank-[0-9a-f]{6}@aliases\.example\.net$/, 'generates site-tagged catch-all alias');
  delete chrome.local.nexxpassEmailAliasConfig;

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
