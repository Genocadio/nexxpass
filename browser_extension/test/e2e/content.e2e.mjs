// End-to-end check of the content script in headless Chrome: sign-up
// generator, save prompt timing, capture, real-click and clickjacking guards,
// typing-like fills, keyboard picking.
//
// The content script runs in the page with a stub chrome.* API (fixture.html),
// so the background script and the desktop app are not involved. Clicks and
// typing go through the DevTools protocol, which the page sees as a real user.
//
// Run: npm run test:e2e   (CHROME_PATH=/path/to/chrome to pick a browser)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const contentDir = path.join(here, '../../src/content');

const chromePath = [
  process.env.CHROME_PATH,
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/usr/bin/google-chrome',
  '/usr/bin/chromium',
  '/usr/bin/chromium-browser'
].find((p) => p && fs.existsSync(p));
if (!chromePath) {
  console.log('e2e: skipped (no Chrome found; set CHROME_PATH)');
  process.exit(0);
}

// The page loads the same content scripts, in the same order, as the manifest.
const manifest = JSON.parse(fs.readFileSync(path.join(here, '../../manifest.json'), 'utf8'));
const scripts = manifest.content_scripts.find((cs) => cs.js.some((f) => f.endsWith('/core.js'))).js;
const scriptTags = `<script src="/ext/webauthn-hook.js"></script>\n` +
  scripts.map((f) => `<script src="/ext/${path.basename(f)}"></script>`).join('\n');
const messages = fs.readFileSync(path.join(here, '../../_locales/en/messages.json'), 'utf8');
const extRoot = path.join(here, '../..');
// The popup page, in French, with a stub chrome.* API that never answers.
const popupStub = (lang) => `<script>
window.__messages = ${fs.readFileSync(path.join(extRoot, '_locales', lang, 'messages.json'), 'utf8')};
window.chrome = {
  i18n: {
    getUILanguage: () => '${lang}',
    getMessage: (key, subs = []) => {
      const m = window.__messages[key]; if (!m) return '';
      let text = m.message;
      for (const [name, ph] of Object.entries(m.placeholders || {})) text = text.split('$' + name.toUpperCase() + '$').join(subs[Number(ph.content.slice(1)) - 1] ?? '');
      return text;
    }
  },
  runtime: { id: 'test', getURL: (p) => p, sendMessage: () => new Promise(() => {}), onMessage: { addListener() {} }, connectNative() { throw new Error('none'); } },
  tabs: { query: async () => [], sendMessage: async () => ({}) },
  storage: { local: { get: async () => ({}), set: async () => {} }, session: { get: async () => ({}), set: async () => {} } }
};
</script>`;
const server = http.createServer((req, res) => {
  if (req.url.startsWith('/assets/icons/') && req.url.endsWith('.png')) {
    res.writeHead(200, { 'content-type': 'image/png' });
    res.end(fs.readFileSync(path.join(extRoot, 'assets/icons', path.basename(req.url.split('?')[0]))));
    return;
  }
  if (req.url.startsWith('/src/')) {
    const file = path.join(extRoot, req.url.split('?')[0]);
    if (!file.startsWith(path.join(extRoot, 'src'))) { res.writeHead(404); res.end(); return; }
    const type = (file.endsWith('.js') ? 'text/javascript' : file.endsWith('.css') ? 'text/css' : 'text/html') + '; charset=utf-8';
    res.writeHead(200, { 'content-type': type });
    let body = fs.readFileSync(file);
    if (file.endsWith('popup.html')) body = String(body).replace('<head>', () => `<head>${popupStub('fr')}`);
    res.end(body);
    return;
  }
  if (req.url.startsWith('/ext/')) {
    res.writeHead(200, { 'content-type': 'text/javascript; charset=utf-8' });
    res.end(fs.readFileSync(path.join(contentDir, path.basename(req.url))));
    return;
  }
  if (req.url.startsWith('/handoff/')) {
    // The page after a login: the background hands over the save prompt.
    const mode = req.url.split('/')[2];
    const bodies = {
      plain: '<h1>Welcome back</h1>',
      login: '<form><input name="username"><input type="password" name="password"></form>',
      otp: '<form id="otp"><input name="otp" id="code" autocomplete="one-time-code" inputmode="numeric" maxlength="6"></form>'
    };
    const head = fs.readFileSync(path.join(here, 'fixture.html'), 'utf8').split('<body>')[0]
      .replace(/<!--MESSAGES[^>]*-->/, () => `<script>window.__messages = ${messages};</script>`);
    const handoff = { capture: { recordType: 'login', username: 'alice', password: 'pw', domain: '127.0.0.1', title: 'Bank' },
      matchedCredential: null, createdAt: Date.now() };
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
    res.end(`${head}<body>${bodies[mode] || ''}<script>window.__handoff = ${JSON.stringify(handoff)};</script>${scriptTags}</body></html>`);
    return;
  }
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
  res.end(fs.readFileSync(path.join(here, 'fixture.html'), 'utf8')
    // Function replacements: the inserted text contains `$` sequences.
    .replace(/<!--CONTENT_SCRIPTS[^>]*-->/, () => scriptTags)
    .replace(/<!--MESSAGES[^>]*-->/, () => `<script>window.__messages = ${messages};</script>`));
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const pageUrl = `http://127.0.0.1:${server.address().port}/`;

const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'nexxpass-e2e-'));
const debugPort = 9300 + Math.floor(Math.random() * 500);
const chrome = spawn(chromePath, [
  '--headless=new', `--remote-debugging-port=${debugPort}`, '--no-first-run',
  '--no-default-browser-check', `--user-data-dir=${profile}`, '--window-size=1000,1600',
  // CI runners (Ubuntu 24.04) block the user namespaces Chrome's sandbox needs.
  ...(process.env.CI ? ['--no-sandbox'] : []),
  'about:blank'
], { stdio: 'ignore' });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let ws;
let nextId = 0;
const pending = new Map();
const send = (method, params = {}) => new Promise((resolve) => {
  const id = ++nextId;
  pending.set(id, resolve);
  ws.send(JSON.stringify({ id, method, params }));
});
const ev = async (expression) => {
  const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r.result.exceptionDetails) throw new Error(JSON.stringify(r.result.exceptionDetails));
  return r.result.result.value;
};
const msgs = (type) => ev(`__msgs.filter(m => m.type === ${JSON.stringify(type)})`);
async function click(elementExpr, { settle = 250 } = {}) {
  const p = await ev(`(() => { const b = (${elementExpr}).getBoundingClientRect(); return { x: b.left + b.width / 2, y: b.top + b.height / 2 }; })()`);
  for (const type of ['mousePressed', 'mouseReleased']) {
    await send('Input.dispatchMouseEvent', { type, x: p.x, y: p.y, button: 'left', clickCount: 1 });
  }
  await sleep(settle);
}
async function type(id, text) {
  await ev(`document.getElementById('${id}').focus()`);
  await send('Input.insertText', { text });
  await sleep(50);
}
async function key(k) {
  const code = { ArrowDown: 40, ArrowUp: 38, Enter: 13, Escape: 27, Tab: 9 }[k];
  // Enter needs its character too: that is what activates a focused button.
  const down = k === 'Enter' ? { type: 'keyDown', text: '\r' } : { type: 'rawKeyDown' };
  await send('Input.dispatchKeyEvent', { ...down, key: k, code: k, windowsVirtualKeyCode: code });
  await send('Input.dispatchKeyEvent', { type: 'keyUp', key: k, code: k, windowsVirtualKeyCode: code });
  await sleep(150);
}
// A menu or banner ignores clicks in its first moments; wait like a person would.
const human = () => sleep(400);

try {
  for (let i = 0; i < 50 && !ws; i++) {
    try {
      const list = await (await fetch(`http://127.0.0.1:${debugPort}/json`)).json();
      const target = list.find((t) => t.type === 'page');
      if (target) ws = new WebSocket(target.webSocketDebuggerUrl);
    } catch (_) { /* not up yet */ }
    if (!ws) await sleep(200);
  }
  assert.ok(ws, 'Chrome DevTools reachable');
  await new Promise((r) => { ws.onopen = r; });
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
  };

  await send('Page.navigate', { url: pageUrl });
  await sleep(1200);
  const S = 'formDetector._uiShadow';
  const menuButton = (text) => `[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].find(b => (b.textContent + ' ' + (b.getAttribute('aria-label') || '')).includes(${JSON.stringify(text)}))`;
  await ev(`window.__banners = 0; const r = formDetector._renderSaveBanner.bind(formDetector); formDetector._renderSaveBanner = (...a) => { window.__banners++; return r(...a); }`);
  await ev(`window.__evts = []; ['beforeinput','input','keydown','change'].forEach(t => document.getElementById('lu').addEventListener(t, e => __evts.push(t + ':' + (e.inputType || ''))))`);

  // E2E_SHOTS=<dir>: pictures of the in-page UI in light and dark mode
  const shotsDir = process.env.E2E_SHOTS;
  const shoot = async (name, selectorExpr) => {
    const r = await ev(`(() => { const b = (${selectorExpr}).getBoundingClientRect(); return { x: Math.max(0, b.left - 10), y: Math.max(0, b.top - 10), width: b.width + 20, height: b.height + 20 }; })()`);
    const shot = await send('Page.captureScreenshot', { format: 'png', clip: { ...r, scale: 2 } });
    fs.writeFileSync(path.join(shotsDir, `${name}.png`), Buffer.from(shot.result.data, 'base64'));
  };
  if (shotsDir) {
    for (const scheme of ['light', 'dark']) {
      await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: scheme }] });
      await ev(`document.body.style.background = '${scheme === 'dark' ? '#202124' : '#ffffff'}'`);
      const pop = `${S}.querySelector('.nexxpass-autofill-popover')`;
      await ev(`formDetector._renderAutofillPopover(document.getElementById('lu'), formDetector.detectedForms.get(document.getElementById('lu').form) || { formKind: 'login', usernameInputs: [document.getElementById('lu')], passwordInputs: [] }, { success: true, credentials: [{ id: 'a', title: 'example', username: 'old@x.com', domain: 'x', recordType: 'login' }, { id: 'b', title: 'example', username: 'work@x.com', domain: 'x', recordType: 'login' }], passkeys: [] })`);
      await sleep(150); await shoot(`${scheme}-logins`, pop);
      await ev(`formDetector.vaultStatus = 'locked'; formDetector._renderAutofillPopover(document.getElementById('lu'), { formKind: 'login', usernameInputs: [document.getElementById('lu')], passwordInputs: [] }, { success: false, locked: true })`);
      await sleep(150); await shoot(`${scheme}-locked`, pop);
      await ev(`formDetector.vaultStatus = 'unlocked'; formDetector._renderAutofillPopover(document.getElementById('p1'), formDetector.overlays.get(document.getElementById('p1')).fields, { success: true, credentials: [], passkeys: [] })`);
      await sleep(150); await shoot(`${scheme}-generator`, pop);
      await ev(`formDetector._closePopover()`);
      await ev(`formDetector._renderSaveBanner({ recordType: 'login', username: 'new@x.com', password: 'Abc123!xyz', domain: location.hostname, title: 'Example' }, null)`);
      await sleep(400);
      await shoot(`${scheme}-save`, `[...${S}.children].find(el => el.getAttribute && el.getAttribute('role') === 'dialog')`);
      await ev(`[...${S}.children].filter(el => el.getAttribute && el.getAttribute('role') === 'dialog').forEach(el => el.remove())`);
    }
    await send('Emulation.setEmulatedMedia', { features: [] });
    await ev(`document.body.style.background = ''; window.__banners = 0`);
  }

  // UI in a closed shadow root; icons on the right fields
  assert.equal(await ev(`document.querySelector('nexxpass-ui').shadowRoot === null`), true, 'closed shadow root');
  assert.equal(await ev(`document.querySelectorAll('.nexxpass-autofill-overlay').length`), 0, 'nothing in page DOM');
  const iconOn = await ev(`['email','p1','p2','c0','c1','c2','lu','lp'].filter(id => document.getElementById(id)._nexxpassOverlay)`);
  assert.ok(iconOn.includes('p1') && iconOn.includes('c1'), `new-password fields get an icon: ${iconOn}`);
  assert.ok(!iconOn.includes('p2') && !iconOn.includes('c2') && !iconOn.includes('c0'), `one icon per form, none on current: ${iconOn}`);

  // Scripted clicks do nothing
  await ev(`document.getElementById('p1')._nexxpassOverlay.querySelector('button').click()`);
  await sleep(200);
  assert.equal((await msgs('showAutofillMenu')).length, 0, 'scripted icon click ignored');

  // Sign-up: generated password fills new + confirm; saved logins hidden
  await type('email', 'new@x.com');
  await click(`document.getElementById('p1')._nexxpassOverlay.querySelector('button')`);
  const items = await ev(`[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].map(b => b.textContent + ' ' + (b.getAttribute('aria-label') || ''))`);
  assert.ok(items.some((t) => t.includes('Use this strong password')), 'generator offered');
  assert.equal(await ev(`${S}.querySelector('.nexxpass-autofill-popover').textContent.includes('Use this strong password')`), false,
    'no visible caption, only the password');
  assert.equal(await ev(`[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].filter(b => ['New suggestion', 'Password options'].includes(b.getAttribute('aria-label'))).map(b => b.textContent.trim()).join('')`), '',
    'new suggestion and options are icon-only');
  assert.ok(!items.some((t) => t.includes('old@x.com')), 'saved logins hidden on a sign-up form');
  assert.ok(!items.some((t) => t.includes('Search vault')), 'no vault search under a password suggestion');
  assert.ok(items.some((t) => t.includes('New suggestion')) && items.some((t) => t.includes('Password options')),
    'new suggestion and options offered instead');
  await click(menuButton('Use this strong password'), { settle: 100 });
  assert.equal(await ev(`document.getElementById('p1').value`), '', 'click right after the menu opened is ignored');
  await human();
  const suggestion = `${S}.querySelector('[data-nexxpass-suggestion]').textContent`;
  const first = await ev(suggestion);
  assert.equal(first.length, 20);
  await click(menuButton('New suggestion'));
  assert.notEqual(await ev(suggestion), first, 'new suggestion');
  // Password options: collapsed until asked for
  assert.equal(await ev(`getComputedStyle(${S}.querySelector('.nexxpass-autofill-popover > div')).scrollbarWidth`), 'none', 'menu never shows a scrollbar');
  if (process.env.E2E_SCREENSHOT) {
    await click(menuButton('Password options'));
    const r = await ev(`(() => { const b = ${S}.querySelector('.nexxpass-autofill-popover').getBoundingClientRect(); return { x: b.left - 8, y: b.top - 8, width: b.width + 16, height: b.height + 16 }; })()`);
    const shot = await send('Page.captureScreenshot', { format: 'png', clip: { ...r, scale: 2 } });
    fs.writeFileSync(process.env.E2E_SCREENSHOT, Buffer.from(shot.result.data, 'base64'));
    await click(menuButton('Password options'));
  }
  const optionsButton = menuButton('Password options');
  assert.equal(await ev(`${optionsButton}.getAttribute('aria-expanded')`), 'false');
  await click(optionsButton);
  assert.equal(await ev(`${optionsButton}.getAttribute('aria-expanded')`), 'true');
  const symbolsChip = `${S}.querySelector('.nexxpass-autofill-popover [aria-label="Symbols"]')`;
  await click(symbolsChip);
  assert.equal(await ev(`${symbolsChip}.getAttribute('aria-pressed')`), 'false');
  assert.doesNotMatch(await ev(suggestion), /[!@#$%^&*\-_=+?]/, 'no symbols once turned off');
  // Length slider: a real click in its middle
  await click(`${S}.querySelector('.nexxpass-autofill-popover input[type=range]')`);
  const chosenLength = Number(await ev(`${S}.querySelector('.nexxpass-autofill-popover input[type=range]').value`));
  assert.ok(chosenLength > 20, `length moved (${chosenLength})`);
  assert.equal((await ev(suggestion)).length, chosenLength, 'suggestion follows the length');
  assert.equal(JSON.parse(await ev(`localStorage.getItem('__nexxpassStorage')`)).nexxpassGeneratorPrefs.symbols, false, 'choices remembered');
  await click(menuButton('Use this strong password'));
  const [p1, p2] = await ev(`[document.getElementById('p1').value, document.getElementById('p2').value]`);
  assert.equal(p1.length, chosenLength);
  assert.equal(p1, p2, 'password and confirm filled');
  // Back to the defaults for the rest of the run
  await ev(`formDetector._generatorPrefs = {}; localStorage.removeItem('__nexxpassStorage')`);

  // Sign-up submit: prompt once the form goes away, with the email
  await click(`document.getElementById('signupSubmit')`, { settle: 700 });
  let caps = await msgs('capturePendingSave');
  assert.equal(caps.at(-1).capture.password, p1);
  assert.equal(caps.at(-1).capture.username, 'new@x.com');
  assert.deepEqual(caps.at(-1).capture.customFields, []);
  assert.equal(await ev(`__banners`), 1, 'sign-up prompt shown');
  assert.equal(await ev(`${S}.querySelectorAll('.nexxpass-save-banner').length > 0`), true, 'prompt inside the shadow root');
  const dialog = await ev(`(() => { const b = ${S}.querySelector('.nexxpass-save-banner'); const h = ${S}.getElementById(b.getAttribute('aria-labelledby')); return b.getAttribute('role') + ':' + (h && h.textContent); })()`);
  assert.equal(dialog, 'dialog:Save this login?', 'prompt is a dialog named by its heading');
  // 127.0.0.1 is this machine, so no "not secure" line; More reveals two choices
  assert.equal(await ev(`Boolean(${S}.querySelector('.nexxpass-save-banner [data-nexxpass-insecure]'))`), false,
    'a loopback page is not marked insecure');
  const more = `${S}.querySelector('.nexxpass-save-banner [data-nexxpass-more]')`;
  const morePanel = `${S}.querySelector('.nexxpass-save-banner [data-nexxpass-more-panel]')`;
  assert.equal(await ev(`${morePanel}.style.display`), 'none', 'the choices start hidden');
  await human(); // banner clicks count once it has been visible a moment
  await click(more);
  assert.equal(await ev(`${morePanel}.style.display`), 'flex', 'More reveals the choices');
  assert.equal(await ev(`${more}.getAttribute('aria-expanded')`), 'true');
  assert.equal(await ev(`${morePanel}.querySelectorAll('button').length`), 2, 'never ask here, block the site');
  await click(more);
  assert.equal(await ev(`${morePanel}.style.display`), 'none', 'More closes again');

  // Change form: saves the new password
  await type('c0', 'OldPass1');
  await type('c1', 'NewPass2!');
  await type('c2', 'NewPass2!');
  await click(`document.getElementById('changeSubmit')`, { settle: 700 });
  caps = await msgs('capturePendingSave');
  assert.equal(caps.at(-1).capture.password, 'NewPass2!');
  assert.equal(caps.at(-1).capture.isPasswordChange, true);
  assert.equal(await ev(`__banners`), 2);

  // Login menu on an http page: warn first, then fill like typing
  await click(`document.getElementById('lu')._nexxpassOverlay.querySelector('button')`);
  await human();
  const row = menuButton('old@x.com');
  await click(row);
  assert.equal((await msgs('getCredentialForFill')).length, 0, 'first pick on an http page only warns');
  assert.ok((await ev(`${row}.textContent`)).includes('not secure'));
  // A page layer over the menu (click passes through it): picks are ignored
  await ev(`const d = document.createElement('div'); d.id = 'veil'; d.style.cssText = 'position:fixed;inset:0;z-index:2147483647;opacity:0.05;background:#000;pointer-events:none'; document.documentElement.appendChild(d)`);
  await sleep(400);
  const vouchV2 = await ev(`typeof IntersectionObserverEntry !== 'undefined' && 'isVisible' in IntersectionObserverEntry.prototype`);
  if (vouchV2) {
    await click(row);
    assert.equal((await msgs('getCredentialForFill')).length, 0, 'covered menu ignores clicks');
  }
  await ev(`document.getElementById('veil').remove()`);
  await sleep(400);
  await click(row, { settle: 300 });
  assert.equal((await msgs('getCredentialForFill')).length, 1);
  assert.equal(await ev(`document.getElementById('lu').value`), 'old@x.com');
  const evts = await ev(`__evts`);
  assert.ok(evts.includes('beforeinput:insertReplacementText') && evts.includes('input:insertReplacementText') && evts.includes('keydown:'), evts.join());

  // Keyboard: arrow to the entry, Enter (twice on http) fills
  await ev(`document.getElementById('lu').value = ''`);
  await click(`document.getElementById('lu')._nexxpassOverlay.querySelector('button')`);
  await human();
  await ev(`document.getElementById('lu').focus()`);
  await key('ArrowDown');
  // Screen readers: a listbox of options, the chosen one focused and selected, an announcement
  assert.equal(await ev(`formDetector.activePopover.getAttribute('role')`), 'listbox');
  assert.equal(await ev(`formDetector.activePopover.getAttribute('aria-label')`), 'NexxPass suggestions');
  assert.equal(await ev(`${S}.activeElement.getAttribute('role') + ':' + ${S}.activeElement.getAttribute('aria-selected')`), 'option:true');
  assert.ok((await ev(`formDetector._liveRegion.textContent`)).includes('2 suggestions'), 'menu announced');
  await key('Escape');
  assert.equal(await ev(`document.activeElement.id`), 'lu', 'Escape returns to the field');
  await click(`document.getElementById('lu')._nexxpassOverlay.querySelector('button')`);
  await human();
  await ev(`document.getElementById('lu').focus()`);
  await key('ArrowDown');
  await key('Enter');
  await key('Enter');
  await sleep(200);
  assert.equal((await msgs('getCredentialForFill')).length, 2, 'Enter picks the highlighted entry');

  // Login typed by the user: email username, prompt when the form hides
  await ev(`document.getElementById('lu').value = ''; document.getElementById('lp').value = ''`);
  await type('lu', 'me@x.com');
  await type('lp', 'Secret123');
  await click(`document.getElementById('loginSubmit')`, { settle: 1100 });
  caps = await msgs('capturePendingSave');
  assert.equal(caps.at(-1).capture.username, 'me@x.com');
  assert.equal(caps.at(-1).capture.password, 'Secret123');
  assert.equal(await ev(`__banners`), 3);

  // Scripted banner clicks do nothing
  const saves = (await msgs('saveCredential')).length;
  await ev(`[...${S}.querySelectorAll('.nexxpass-save-banner button')].forEach(b => b.click())`);
  await sleep(200);
  assert.equal((await msgs('saveCredential')).length, saves, 'scripted banner click ignored');
  assert.equal((await msgs('blockSite')).length, 0, 'a scripted click never blocks the site');

  // A password the page set itself is never captured
  const nCaps = (await msgs('capturePendingSave')).length;
  await type('su', 'someone');
  await ev(`document.getElementById('sp').value = 'PageSet1'`);
  await click(`document.getElementById('scriptedSubmit')`, { settle: 500 });
  assert.equal((await msgs('capturePendingSave')).length, nCaps, 'page-set password not captured');

  // Custom fields: whole-word names, one input each
  await ev(`formDetector._fillCustomFields(document.body, [{name:'id',value:'1'},{name:'until',value:'2'},{name:'pin',value:'9'}], [])`);
  assert.deepEqual(await ev(`[document.getElementById('cfa').value, document.getElementById('cfb').value]`), ['2', '9']);

  // Covered password field is not filled
  assert.equal(await ev(`formDetector._setInputValue(document.getElementById('covered'), 'x')`), false);

  // Failed login: the field stays, no prompt, pending save dropped
  const clears = (await msgs('clearPendingSave')).length;
  await type('fu', 'me');
  await type('fp', 'WrongPass1');
  await click(`document.getElementById('failSubmit')`, { settle: 11000 });
  assert.equal(await ev(`__banners`), 3, 'no prompt after a failed login');
  assert.equal((await msgs('clearPendingSave')).length, clears + 1, 'pending save dropped');

  // Scripted submit long after any user action is not captured
  await sleep(10500);
  const n = (await msgs('capturePendingSave')).length;
  await ev(`document.getElementById('fp').value = 'Other999'; document.getElementById('fail').requestSubmit()`);
  await sleep(400);
  assert.equal((await msgs('capturePendingSave')).length, n, 'scripted submit ignored');

  // The menu opens from a real click in the field (Bitwarden / 1Password style)
  const openOn = `formDetector.activePopover ? formDetector.activePopoverContext?.anchor?.id : null`;
  const fieldClick = (id) => click(`document.getElementById('${id}')`, { settle: 400 });
  await ev(`formDetector._closePopover(); document.getElementById('iu').scrollIntoView({ block: 'center' })`);
  await ev(`document.getElementById('iu').focus()`);
  await sleep(300);
  assert.equal(await ev(openOn), null, 'focus alone opens nothing');
  await ev(`document.getElementById('iu').click()`);
  await sleep(300);
  assert.equal(await ev(openOn), null, 'a script click opens nothing');
  await fieldClick('iu');
  assert.equal(await ev(openOn), 'iu', 'a real click opens the menu below the field');
  assert.ok((await ev(`[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].map(b => b.textContent)`)).some((t) => t.includes('old@x.com')));
  await fieldClick('iu');
  assert.equal(await ev(openOn), 'iu', 'clicking the field again keeps it open');
  await key('Escape');
  assert.equal(await ev(openOn), null, 'Escape closes it');
  await fieldClick('iu');
  assert.equal(await ev(openOn), null, 'and it stays closed while the field keeps focus');
  await fieldClick('ip');
  assert.equal(await ev(openOn), 'ip', 'another field opens it');
  await fieldClick('iu');
  assert.equal(await ev(openOn), 'iu', 'the first field opens it again once it lost focus');
  await key('Escape');

  // Typing narrows the list (like the browser's own autofill); never on a password
  await ev(`window.__realRespond = __respond;
    __respond = (m) => m.type === 'showAutofillMenu' && (m.formKind || 'login') === 'login'
      ? { success: true, vaultStatus: 'unlocked', passkeys: [], credentials: [
          { id: 'c1', title: 'example', username: 'old@x.com', recordType: 'login', domain: 'x', scheme: 'https' },
          { id: 'c2', title: 'example', username: 'work@x.com', recordType: 'login', domain: 'x', scheme: 'https' },
          { id: 'c3', title: 'example', username: 'wolf@x.com', recordType: 'login', domain: 'x', scheme: 'https' }] }
      : __realRespond(m)`);
  const shownRows = `[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].filter(b => b._nexxpassFilter && b.style.display !== 'none').map(b => b._nexxpassFilter.primaryText)`;
  await click(`document.querySelector('h1')`, { settle: 200 });
  await fieldClick('iu');
  assert.deepEqual(await ev(shownRows), ['old@x.com', 'work@x.com', 'wolf@x.com'], 'empty field: every login');
  const asked = (await msgs('showAutofillMenu')).length;
  await send('Input.insertText', { text: 'wo' });
  await sleep(150);
  assert.equal(await ev(openOn), 'iu', 'typing keeps the menu open');
  assert.deepEqual(await ev(shownRows), ['work@x.com', 'wolf@x.com'], 'only what matches "wo"');
  assert.equal(await ev(`[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].find(b => b._nexxpassFilter?.primaryText === 'work@x.com').querySelector('span span').textContent`), 'wo',
    'the typed part in bold');
  await send('Input.insertText', { text: 'r' });
  await sleep(150);
  assert.deepEqual(await ev(shownRows), ['work@x.com'], 'narrower');
  await key('ArrowDown');
  assert.equal(await ev(`formDetector._uiShadow.activeElement?._nexxpassFilter?.primaryText`), 'work@x.com', 'the arrow keys skip hidden rows');
  await ev(`document.getElementById('iu').focus()`);
  assert.equal((await msgs('showAutofillMenu')).length, asked, 'no message per keystroke');
  assert.ok(!(await msgs()).some((m) => JSON.stringify(m).includes('wor')), 'what is typed never leaves the page');
  await send('Input.insertText', { text: 'k@x.com' });
  await sleep(150);
  assert.equal(await ev(openOn), null, 'the field holds the only match: nothing left to suggest');
  await ev(`document.getElementById('iu').select()`);
  await send('Input.insertText', { text: 'zz' });
  await sleep(400);
  assert.equal(await ev(openOn), null, 'nothing matches: no menu');
  await ev(`document.getElementById('iu').select()`);
  await send('Input.insertText', { text: 'old' });
  await sleep(500);
  assert.equal(await ev(openOn), 'iu', 'typing reopens it once something matches');
  assert.deepEqual(await ev(shownRows), ['old@x.com']);
  await click(`document.querySelector('h1')`, { settle: 200 });
  await ev(`document.getElementById('iu').value = 'wo'`);
  await fieldClick('iu');
  assert.deepEqual(await ev(shownRows), ['work@x.com', 'wolf@x.com'], 'a click in a field with text: what matches it');
  await key('Escape'); // the menu covers the password field
  await fieldClick('ip');
  assert.equal(await ev(openOn), 'ip');
  await send('Input.insertText', { text: 'x' });
  await sleep(200);
  assert.equal(await ev(openOn), null, 'typing a password closes it: passwords are never filtered');
  await ev(`document.getElementById('ip').value = ''; document.getElementById('iu').value = ''; __respond = __realRespond`);
  await click(`document.querySelector('h1')`, { settle: 200 });
  await fieldClick('iu');
  await key('Escape');
  await key('ArrowDown');
  assert.equal(await ev(openOn), 'iu', 'the down arrow opens it');
  await key('Escape');

  // Quiet when there is nothing to offer
  const blur = () => click(`document.querySelector('h1')`, { settle: 200 });
  await ev(`document.getElementById('iu').value = ''; window.__realRespond = __respond;
    __respond = (m) => m.type === 'showAutofillMenu' ? { success: false, locked: true, vaultStatus: 'locked', error: { code: 'VAULT_LOCKED' } } : __realRespond(m)`);
  await blur();
  await fieldClick('iu');
  assert.equal(await ev(openOn), null, 'locked vault: no menu pops up');
  await click(`document.getElementById('iu')._nexxpassOverlay.querySelector('button')`, { settle: 400 });
  assert.equal(await ev(openOn), 'iu', 'the icon still opens it (to unlock)');
  await ev(`formDetector._closePopover(); formDetector._setVaultStatus('unlocked');
    __respond = (m) => m.type === 'showAutofillMenu' ? { success: true, vaultStatus: 'unlocked', credentials: [], passkeys: [] } : __realRespond(m)`);
  await blur();
  await fieldClick('ip');
  assert.equal(await ev(openOn), null, 'no matches: no menu pops up');
  await ev(`__respond = __realRespond`);

  // The setting: icon only, or off (no icons at all)
  await ev(`formDetector._setMenuTrigger('icon')`);
  await blur();
  await fieldClick('ip');
  assert.equal(await ev(openOn), null, '"only the icon": a click in the field opens nothing');
  await click(`document.getElementById('ip')._nexxpassOverlay.querySelector('button')`, { settle: 400 });
  assert.equal(await ev(openOn), 'ip', '"only the icon": the icon opens it');
  await key('Escape');
  await ev(`formDetector._setMenuTrigger('off')`);
  assert.equal(await ev(`Boolean(document.getElementById('fu')._nexxpassOverlay || document.getElementById('ip')._nexxpassOverlay)`), false,
    '"off": no icons');
  await ev(`formDetector._setMenuTrigger('click')`);
  await sleep(300);
  assert.ok(await ev(`Boolean(document.getElementById('fu')._nexxpassOverlay && document.getElementById('ip')._nexxpassOverlay)`),
    'icons come back');

  // Addresses, contact info and cards: only on clear forms, filled into visible fields
  await ev(`window.__realRespond = __respond;
    __respond = (m) => {
      if (m.type === 'showAutofillMenu' && m.formKind === 'identity')
        return { success: true, vaultStatus: 'unlocked', passkeys: [], credentials: [
          // The title is itself an email: it must not show up as "from" another address.
          { id: 'i1', title: 'old@home.fr', username: 'me@home.fr', email: 'me@home.fr', fullName: 'Ana Silva', recordType: 'identity' },
          // An older app: only username (here the name, as there is no email).
          { id: 'i2', title: 'Work', username: 'Bo Chen', recordType: 'identity' }] };
      if (m.type === 'showAutofillMenu' && m.formKind === 'card')
        return { success: true, vaultStatus: 'unlocked', passkeys: [], credentials: [{ id: 'k1', title: 'Travel card', cardBrand: 'Visa', recordType: 'card' }] };
      if (m.type === 'getCredentialForFill' && m.credentialId === 'i1')
        return { success: true, data: { recordType: 'identity', fullName: 'Ana Silva', email: 'me@home.fr', phone: '+33 1 23', streetAddress: '12 rue Lepic', postalCode: '75018', country: 'France', company: 'Acme' } };
      if (m.type === 'getCredentialForFill' && m.credentialId === 'k1')
        return { success: true, data: { recordType: 'card', cardNumber: '4111111111111111', expMonth: 3, expYear: 2027, cardCode: '123' } };
      return __realRespond(m);
    }`);
  const identityOf = (id) => `[...formDetector.detectedForms.values()].some(f => f.formKind === 'identity' && Object.values(f.identityInputs).includes(document.getElementById('${id}')))`;
  await ev(`formDetector.scanForForms()`);
  await sleep(300);
  assert.ok(await ev(identityOf('astreet')), 'an address form is a profile form');
  assert.ok(await ev(identityOf('acountry')), 'its country dropdown too');
  assert.equal(await ev(identityOf('nl')), false, 'a lone email field is not');
  assert.equal(await ev(identityOf('jemail')), false, 'a sign-up form is not (it gets the saved email instead)');
  await ev(`document.getElementById('addr').scrollIntoView({ block: 'center' })`);
  await fieldClick('atel');
  assert.equal(await ev(openOn), 'atel', 'any field of the form opens the menu, not only the one with the icon');
  const idRow = `[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].find(b => b._nexxpassFilter?.primaryText === 'Ana Silva')`;
  assert.equal(await ev(`${idRow}.textContent`), 'Ana Silvame@home.fr · Fills name, email, phone, address, and company',
    'name in bold, email under it, and what it fills; never the title that is an email');
  assert.equal(await ev(`[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].find(b => b._nexxpassFilter?.primaryText === 'Bo Chen')?.textContent`),
    'Bo ChenFills name, email, phone, address, and company', 'older app: the name it sends');
  await ev(`document.getElementById('aorg').style.opacity = '0'`); // hidden after the page loaded
  await click(idRow, { settle: 500 });
  assert.deepEqual(await ev(`['aname','aemail','atel','astreet','azip','acountry','aorg'].map(id => document.getElementById(id).value)`),
    ['Ana Silva', 'me@home.fr', '+33 1 23', '12 rue Lepic', '75018', 'FR', ''],
    'visible fields filled (country picked in the dropdown); a hidden field is not');

  // A real-world checkout form: fields known only by their labels, a plain
  // "address" field, and first/last fields for an identity saved with just a
  // full name.
  await ev(`document.getElementById('ship').scrollIntoView({ block: 'center' })`);
  await fieldClick('f4');
  assert.equal(await ev(openOn), 'f4', 'label-only address field: the menu opens');
  await click(idRow, { settle: 500 });
  assert.deepEqual(await ev(`['f1','f2','f3','f4','f5','f6'].map(id => document.getElementById(id).value)`),
    ['Ana', 'Silva', 'me@home.fr', '12 rue Lepic', '', '75018'],
    'first/last from the full name, email by its label, plain address field, zip by its name');

  await ev(`formDetector._setSuggestKind('identity', false)`);
  assert.equal(await ev(`Boolean(document.getElementById('astreet')._nexxpassOverlay)`), false, 'addresses switched off: no icon');
  await click(`document.querySelector('h1')`, { settle: 200 });
  await fieldClick('aname');
  assert.equal(await ev(openOn), null, 'and no menu');
  await ev(`formDetector._setSuggestKind('identity', true)`);
  await sleep(200);
  assert.ok(await ev(`Boolean(document.getElementById('astreet')._nexxpassOverlay)`), 'switched back on: the icon returns');

  await ev(`document.getElementById('pay').scrollIntoView({ block: 'center' })`);
  await fieldClick('ccnum');
  assert.equal(await ev(openOn), 'ccnum', 'card form: the menu opens');
  const cardRow = `[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].find(b => b._nexxpassFilter?.primaryText === 'Travel card')`;
  assert.match(await ev(`${cardRow}.textContent`), /Visa · Fills card number, expiry,? and security code/);
  await click(cardRow, { settle: 500 });
  assert.deepEqual(await ev(`['ccnum','ccmonth','ccyear','cccvc'].map(id => document.getElementById(id).value)`),
    ['4111111111111111', '03', '2027', '123'], 'card filled, expiry dropdowns included');
  await fieldClick('ccnum');
  await send('Input.insertText', { text: '4' });
  await sleep(200);
  assert.equal(await ev(openOn), null, 'card numbers are never filtered: typing closes the menu');

  await ev(`document.getElementById('join').scrollIntoView({ block: 'center' })`);
  await fieldClick('jemail');
  assert.equal(await ev(openOn), 'jemail', 'sign-up email field: the menu opens');
  const emailRow = `[...${S}.querySelectorAll('.nexxpass-autofill-popover button')].find(b => b._nexxpassFilter?.primaryText === 'me@home.fr')`;
  assert.equal(await ev(`${emailRow}.textContent`), 'me@home.frAna Silva', 'the saved email, with whose it is (the name)');
  assert.ok(!(await ev(`${S}.querySelector('.nexxpass-autofill-popover').textContent`)).includes('old@home.fr'),
    'a title that is an email is never shown as where it comes from');
  await click(emailRow, { settle: 300 });
  assert.equal(await ev(`document.getElementById('jemail').value`), 'me@home.fr', 'the email goes in');
  await ev(`__respond = __realRespond`);

  // Manual fallback: fields detection misses, chosen from the right-click menu
  await ev(`localStorage.clear()`);
  await send('Emulation.setFocusEmulationEnabled', { enabled: true });
  assert.equal(await ev(`Boolean(document.getElementById('mu')._nexxpassOverlay || document.getElementById('mpw')._nexxpassOverlay)`), false,
    'no icon on fields detection cannot place');
  async function rightClick(id) {
    const p = await ev(`(() => { const b = document.getElementById('${id}').getBoundingClientRect(); return { x: b.left + 20, y: b.top + b.height / 2 }; })()`);
    for (const type of ['mousePressed', 'mouseReleased']) {
      await send('Input.dispatchMouseEvent', { type, x: p.x, y: p.y, button: 'right', clickCount: 1 });
    }
    await sleep(100);
  }
  const popoverAnchor = `formDetector.activePopoverContext?.anchor?.id`;
  // A script can't fake the right-click target
  await ev(`document.getElementById('mu').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true }))`);
  assert.deepEqual(await ev(`__toContent({ type: 'manualAction', action: 'fill' })`), { handled: false }, 'synthetic contextmenu ignored');
  await rightClick('mu');
  assert.deepEqual(await ev(`__toContent({ type: 'manualAction', action: 'use-username' })`), { handled: true });
  await sleep(200);
  assert.equal(await ev(popoverAnchor), 'mu', 'menu opens on the chosen username field');
  assert.ok(await ev(`Boolean(document.getElementById('mu')._nexxpassOverlay)`), 'chosen field gets an icon');
  await key('Escape');
  await rightClick('mpw');
  assert.deepEqual(await ev(`__toContent({ type: 'manualAction', action: 'use-password' })`), { handled: true });
  await sleep(200);
  assert.deepEqual(await ev(`(() => { const f = formDetector.detectedForms.get(document.getElementById('mpw')); return [f.usernameInputs[0].id, f.passwordInputs[0].id, f.manual]; })()`),
    ['mu', 'mpw', true], 'username and password paired');
  assert.equal(await ev(popoverAnchor), 'mpw');
  await human();
  // http test page: the first pick warns, the second fills
  await click(menuButton('old@x.com'));
  await human();
  await click(menuButton('old@x.com'));
  assert.deepEqual(await ev(`[document.getElementById('mu').value, document.getElementById('mpw').value]`), ['old@x.com', 'Pw1-filled'],
    'fills the chosen fields');
  const stored = await ev(`JSON.parse(localStorage.getItem('__nexxpassStorage')).nexxpassFieldOverrides[location.hostname]`);
  assert.deepEqual([stored.username.name, stored.password.name], ['customer_ref', 'secret_code'], 'remembered per site');

  // Remembered after a reload; capture uses the chosen fields too
  await send('Page.reload');
  await sleep(1200);
  assert.ok(await ev(`Boolean(document.getElementById('mu')._nexxpassOverlay && document.getElementById('mpw')._nexxpassOverlay)`),
    'icons come back on the next visit');
  await type('mu', 'acct-42');
  await type('mpw', 'S3cret-code');
  assert.deepEqual(await ev(`(() => { const d = formDetector._extractCaptureData(document.getElementById('bank')); return [d?.username, d?.password]; })()`),
    ['acct-42', 'S3cret-code'], 'capture reads the chosen fields');

  // Keyboard shortcut: menu on the focused field
  await ev(`document.getElementById('lu').focus()`);
  assert.deepEqual(await ev(`__toContent({ type: 'manualAction', action: 'fill-focused' })`), { handled: true });
  await sleep(200);
  assert.equal(await ev(popoverAnchor), 'lu', 'shortcut opens the menu on the focused field');
  await key('Escape');

  // Forget
  await ev(`__toContent({ type: 'manualAction', action: 'forget-fields' })`);
  await sleep(200);
  assert.equal(await ev(`Boolean(document.getElementById('mu')._nexxpassOverlay || document.getElementById('mpw')._nexxpassOverlay)`), false,
    'forgotten fields lose their icons');
  assert.equal(await ev(`JSON.parse(localStorage.getItem('__nexxpassStorage')).nexxpassFieldOverrides[location.hostname]`), undefined);

  // 1Password-like UX: visual preview, post-fill Undo + 2FA copy toast, Tab auto-open,
  // second shortcut direct fill, memorable passphrase mode, on-demand password suggest,
  // and viewport-aware popover flip.
  await ev(`window.__realRespond = __respond;
    __respond = (m) => {
      if (m.type === 'showAutofillMenu' && (m.formKind || 'login') === 'login')
        return { success: true, vaultStatus: 'unlocked', passkeys: [], credentials: [
          { id: 'c1', title: 'example', username: 'old@x.com', recordType: 'login', domain: 'x', scheme: 'http', hasTotp: true, lastUsed: true },
          { id: 'c2', title: 'example', username: 'alt@x.com', recordType: 'login', domain: 'x', scheme: 'http' }] };
      if (m.type === 'getCredentialForFill' && m.credentialId === 'c1')
        return { success: true, data: { recordType: 'login', username: 'old@x.com', password: 'Pw1-filled', totp: '654321', customFields: [] } };
      return __realRespond(m);
    }`);
  await ev(`document.getElementById('iu').value = 'before'; document.getElementById('ip').value = ''; document.getElementById('iu').scrollIntoView({ block: 'center' })`);
  await click(`document.getElementById('iu')._nexxpassOverlay.querySelector('button')`, { settle: 400 });
  // Badges on login row: 2FA and Last used
  assert.ok((await ev(`${S}.querySelector('.nexxpass-autofill-popover').textContent`)).includes('2FA'), '2FA badge shown');
  assert.ok((await ev(`${S}.querySelector('.nexxpass-autofill-popover').textContent`)).includes('Last used'), 'Last used badge shown');
  // Visual target field highlight preview on ArrowDown (without mutating DOM values!)
  await ev(`document.getElementById('iu').focus()`);
  await key('ArrowDown');
  assert.equal(await ev(`${S}.querySelectorAll('.nexxpass-fill-preview').length`), 2, 'preview highlights username + password fields');
  assert.equal(await ev(`document.getElementById('ip').value`), '', 'preview never leaks secret into DOM');
  // Second press of Cmd+Shift+L while open fills directly + shows 2FA copied toast with Undo
  await ev(`document.getElementById('iu').focus()`);
  await ev(`__toContent({ type: 'manualAction', action: 'fill-focused' })`);
  await sleep(450);
  assert.deepEqual(await ev(`[document.getElementById('iu').value, document.getElementById('ip').value]`), ['old@x.com', 'Pw1-filled'],
    'second shortcut press fills highlighted/top login directly');
  assert.ok((await ev(`${S}.querySelector('.nexxpass-fill-toast')?.textContent || ''`)).includes('2FA code copied'),
    'post-fill toast announces auto-copied 2FA code');
  await click(`${S}.querySelector('[data-nexxpass-undo]')`, { settle: 250 });
  assert.deepEqual(await ev(`[document.getElementById('iu').value, document.getElementById('ip').value]`), ['before', ''],
    'Undo restores previous values cleanly');

  // User-initiated Tab focus opens inline menu quietly
  await ev(`document.getElementById('iu').value = ''; document.getElementById('iu').focus()`);
  await key('Tab');
  await sleep(350);
  assert.equal(await ev(openOn), 'ip', 'Tab into password field opens inline menu automatically');
  // On-demand "Suggest strong password" action on a non-signup password field
  await human();
  assert.ok(await ev(`Boolean(${S}.querySelector('[data-nexxpass-suggest-password]'))`), 'on-demand password suggestion offered on password field');
  await click(`${S}.querySelector('[data-nexxpass-suggest-password]')`, { settle: 250 });
  await click(menuButton('Password options'), { settle: 200 });
  await click(`${S}.querySelector('[data-nexxpass-gen-mode="memorable"]')`, { settle: 200 });
  assert.match(await ev(`${S}.querySelector('[data-nexxpass-suggestion]').textContent`), /^[A-Z][a-z]+(?:[0-9]{2})?(?:-[A-Z][a-z]+(?:[0-9]{2})?)+$/,
    'memorable passphrase generated inline');
  await ev(`formDetector._generatorPrefs = {}; localStorage.removeItem('__nexxpassStorage')`);
  await key('Escape');

  // Viewport-aware flip: field pinned near the bottom flips the popover above it
  await ev(`const b = document.createElement('input'); b.id = 'bottomPw'; b.type = 'password';
    b.style.cssText = 'position:fixed;bottom:8px;left:20px;width:240px;height:28px;z-index:10';
    document.body.appendChild(b); formDetector.scanForForms()`);
  await sleep(250);
  await click(`document.getElementById('bottomPw')._nexxpassOverlay.querySelector('button')`, { settle: 350 });
  assert.equal(await ev(`formDetector.activePopover?.dataset?.nexxpassPlacement`), 'top', 'popover flips above bottom-edge input');
  await ev(`formDetector._closePopover(); document.getElementById('bottomPw').remove(); __respond = __realRespond`);

  // Passkey sign-in in real Chrome (omitted rpId, click closes popup & resolves PublicKeyCredential)
  await ev(`window.__realRespond = __respond;
    __respond = (m) => {
      if (m.type === 'discoverPasskeys')
        return { success: true, data: { passkeys: [{ credentialId: 'pk-1', rpId: location.hostname, userName: 'alice@x.com', userDisplayName: 'Alice' }] } };
      if (m.type === 'authenticatePasskey')
        return { success: true, data: { assertionResponseJson: JSON.stringify({
          id: 'pk-1', rawId: 'pk-1', type: 'public-key',
          response: { clientDataJSON: 'e30', authenticatorData: 'AAAA', signature: 'BBBB', userHandle: 'dXNlcg' }
        }) } };
      return __realRespond(m);
    };
    window.__pkRes = null;
    navigator.credentials.get({ publicKey: { challenge: new Uint8Array([1, 2, 3, 4]) } })
      .then((c) => { window.__pkRes = { ok: true, id: c.id, isPKC: c instanceof PublicKeyCredential, isAssert: c.response instanceof AuthenticatorAssertionResponse }; })
      .catch((e) => { window.__pkRes = { ok: false, err: String(e) }; });
    void 0;`);
  await sleep(600);
  assert.equal(await ev(`Boolean(${S}.querySelector('[data-nexxpass-passkey-id="pk-1"]'))`), true, 'passkey popup rendered');
  await click(`${S}.querySelector('[data-nexxpass-passkey-id="pk-1"]')`, { settle: 450 });
  const authMsg = (await msgs('authenticatePasskey')).at(-1);
  assert.equal(JSON.parse(authMsg.requestJson).rpId, '127.0.0.1', 'passkey requestJson populated missing rpId');
  assert.deepEqual(await ev(`window.__pkRes`), { ok: true, id: 'pk-1', isPKC: true, isAssert: true },
    'clicking passkey resolves with proper PublicKeyCredential + AuthenticatorAssertionResponse');
  assert.equal(await ev(`Boolean(${S}.querySelector('.nexxpass-save-banner[data-nexxpass-kind="passkey"]'))`), false,
    'passkey popup closes after authentication');
  await ev(`__respond = __realRespond`);

  // Password reset form (<button type="button"> inside <form>, no username) shows Save + Update with account picker + inline edit
  await ev(`window.__realRespond = __respond;
    __respond = (m) => {
      if (m.type === 'capturePendingSave')
        return { success: true, alreadySaved: false, matchedCredential: null,
          siteCredentials: [
            { id: 'c1', title: 'Example', username: 'old@x.com' },
            { id: 'c2', title: 'Example', username: 'work@x.com' }],
          folders: [
            { uuid: 'f-personal', name: 'Personal' },
            { uuid: 'f-work', name: 'Work' }] };
      return __realRespond(m);
    };
    document.getElementById('resetForm').scrollIntoView({ block: 'center' })`);
  await type('rp1', 'ResetPass99!');
  await type('rp2', 'ResetPass99!');
  await click(`document.getElementById('resetBtn')`, { settle: 700 });
  const resetCap = (await msgs('capturePendingSave')).at(-1);
  assert.equal(resetCap.capture.password, 'ResetPass99!');
  assert.equal(resetCap.capture.isPasswordChange, true, 'password reset marked as password change');
  assert.equal(await ev(`Boolean(${S}.querySelector('[data-nexxpass-update-existing]'))`), true, 'Update button shown alongside Save');
  assert.equal(await ev(`Boolean(${S}.querySelector('[data-nexxpass-update-target]'))`), true, 'account picker shown for multiple site logins');
  // Inline edit title, username, and folder directly inside the save banner
  await ev(`const t = ${S}.querySelector('[data-nexxpass-edit-title]'); t.value = 'Acme Portal';
    const u = ${S}.querySelector('[data-nexxpass-edit-username]'); u.value = 'new-reset@x.com';
    const f = ${S}.querySelector('[data-nexxpass-edit-folder]'); f.value = 'f-work';
    const sel = ${S}.querySelector('[data-nexxpass-update-target]'); sel.value = 'c2'; sel.dispatchEvent(new Event('change'));`);
  await human();
  await click(`${S}.querySelector('[data-nexxpass-update-existing]')`, { settle: 300 });
  const lastSave = (await msgs('saveCredential')).at(-1);
  assert.equal(lastSave.credentialData.existingId, 'c2', 'Update button saves into the chosen existing login');
  assert.equal(lastSave.credentialData.editedTitle, 'Acme Portal', 'inline edited title sent');
  assert.equal(lastSave.credentialData.editedUsername, 'new-reset@x.com', 'inline edited username sent');
  assert.equal(lastSave.credentialData.folderUuid, 'f-work', 'inline chosen folder sent');
  await ev(`__respond = __realRespond`);

  // Inline cross-vault search inside the popover (works without chrome.action.openPopup)
  await ev(`window.__realRespond = __respond;
    __respond = (m) => {
      if (m.type === 'searchInlineVault')
        return { success: true, credentials: [{ id: 'x1', recordType: 'login', title: 'Other Bank', username: 'cross@bank.io', domain: 'bank.io' }] };
      if (m.type === 'getCredentialForFill' && m.credentialId === 'x1')
        return { success: true, data: { recordType: 'login', username: 'cross@bank.io', password: 'CrossPassword!', customFields: [] } };
      return __realRespond(m);
    };
    document.getElementById('iu').value = ''; document.getElementById('ip').value = '';
    document.getElementById('iu').scrollIntoView({ block: 'center' })`);
  await click(`document.getElementById('iu')._nexxpassOverlay.querySelector('button')`, { settle: 400 });
  await human();
  await click(`${S}.querySelector('[data-nexxpass-open-inline-search]')`, { settle: 200 });
  await send('Input.insertText', { text: 'bank' });
  await sleep(350);
  assert.equal(await ev(`Boolean(${S}.querySelector('[data-nexxpass-search-item-id="x1"]'))`), true, 'inline vault search displays cross-domain result');
  await click(`${S}.querySelector('[data-nexxpass-search-item-id="x1"]')`, { settle: 350 });
  assert.deepEqual(await ev(`[document.getElementById('iu').value, document.getElementById('ip').value]`), ['cross@bank.io', 'CrossPassword!'],
    'picking inline search result fills form directly');
  await ev(`__respond = __realRespond`);

  // Cross-iframe payment card fanout & sibling frame fillCardFrame handler
  await ev(`['ccnum','ccmonth','ccyear','cccvc'].forEach(id => document.getElementById(id).value = '');
    document.getElementById('pay').scrollIntoView({ block: 'center' })`);
  const fanoutResp = await ev(`__toContent({ type: 'fillCardFrame', card: { recordType: 'card', cardNumber: '4242424242424242', expMonth: 4, expYear: 2028, cardCode: '999' } })`);
  assert.equal(fanoutResp.success, true, 'fillCardFrame fills sibling card inputs');
  assert.deepEqual(await ev(`['ccnum','ccmonth','ccyear','cccvc'].map(id => document.getElementById(id).value)`),
    ['4242424242424242', '04', '2028', '999'], 'all visible card fields populated via coordinated cross-frame fill');

  // Attach new passkey to an existing login
  await ev(`window.__realRespond = __respond;
    __respond = (m) => {
      if (m.type === 'getPasskeyAttachTargets')
        return { success: true, logins: [
          { id: 'c1', title: 'Example', username: 'old@x.com' },
          { id: 'c2', title: 'Example', username: 'alice@x.com' }] };
      if (m.type === 'registerPasskey')
        return { success: true, data: { recordUuid: m.recordUuid || 'new-pk', registrationResponseJson: JSON.stringify({
          id: 'pk-new', rawId: 'pk-new', type: 'public-key',
          response: { clientDataJSON: 'e30', attestationObject: 'AAAA' }
        }) } };
      return __realRespond(m);
    };
    window.__pkCreateRes = null;
    navigator.credentials.create({ publicKey: {
      challenge: new Uint8Array([1, 2, 3, 4]),
      rp: { name: 'Example' },
      user: { id: new Uint8Array([9, 8]), name: 'alice@x.com', displayName: 'Alice' },
      pubKeyCredParams: [{ type: 'public-key', alg: -7 }]
    } }).then((c) => { window.__pkCreateRes = { ok: true, id: c.id }; })
      .catch((e) => { window.__pkCreateRes = { ok: false, err: String(e) }; });
    void 0;`);
  await sleep(600);
  assert.equal(await ev(`${S}.querySelector('[data-nexxpass-passkey-attach]')?.value`), 'c2',
    'passkey create prompt pre-selects matching existing login');
  await click(`${S}.querySelector('.nexxpass-save-banner[data-nexxpass-kind="passkey"] button')`, { settle: 450 });
  const regMsg = (await msgs('registerPasskey')).at(-1);
  assert.equal(regMsg.recordUuid, 'c2', 'registerPasskey sends selected existing login recordUuid');
  assert.deepEqual(await ev(`window.__pkCreateRes`), { ok: true, id: 'pk-new' }, 'passkey registration resolves cleanly');
  await ev(`__respond = __realRespond`);

  // Unlock → Auto-Fill Resume (zero extra click when 1 exact match exists)
  await ev(`window.__realRespond = __respond;
    window.__unlockedOnce = false;
    __respond = (m) => {
      if (m.type === 'unlockVault') { window.__unlockedOnce = true; return { success: true }; }
      if (m.type === 'showAutofillMenu') {
        if (!window.__unlockedOnce) return { success: false, locked: true, vaultStatus: 'locked', error: { code: 'VAULT_LOCKED' } };
        return { success: true, vaultStatus: 'unlocked', passkeys: [], credentials: [
          { id: 'c1', title: 'example', username: 'old@x.com', recordType: 'login', domain: 'x', scheme: 'http' }] };
      }
      if (m.type === 'getCredentialForFill' && m.credentialId === 'c1')
        return { success: true, data: { recordType: 'login', username: 'old@x.com', password: 'Pw1-filled', customFields: [] } };
      return __realRespond(m);
    };
    document.getElementById('iu').value = ''; document.getElementById('ip').value = '';
    document.getElementById('iu').scrollIntoView({ block: 'center' });
    formDetector._setVaultStatus('locked');`);
  await click(`document.getElementById('iu')._nexxpassOverlay.querySelector('button')`, { settle: 450 });
  await click(menuButton('Unlock NexxPass'), { settle: 500 });
  assert.deepEqual(await ev(`[document.getElementById('iu').value, document.getElementById('ip').value]`), ['old@x.com', 'Pw1-filled'],
    'unlocking from locked popover immediately fills single exact match without another click');
  assert.equal(await ev(`Boolean(formDetector.activePopover)`), false, 'popover stays closed after auto-fill resume');
  await ev(`__respond = __realRespond`);

  // Row Quick-Actions (⋯ -> Copy password) + Clipboard Auto-Clear
  await ev(`window.__realRespond = __respond;
    window.__copiedLog = [];
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: {
        writeText: (t) => { window.__copiedLog.push(t); return Promise.resolve(); },
        readText: () => Promise.resolve(window.__copiedLog.at(-1) ?? '')
      }
    });
    __respond = (m) => {
      if (m.type === 'showAutofillMenu' && (m.formKind || 'login') === 'login')
        return { success: true, vaultStatus: 'unlocked', passkeys: [], credentials: [
          { id: 'c1', title: 'example', username: 'old@x.com', recordType: 'login', domain: 'x', scheme: 'http', hasTotp: true }] };
      if (m.type === 'getCredentialForFill' && m.credentialId === 'c1')
        return { success: true, data: { recordType: 'login', username: 'old@x.com', password: 'Pw1-filled', totp: '777888', customFields: [] } };
      return __realRespond(m);
    };`);
  await click(`document.getElementById('iu')._nexxpassOverlay.querySelector('button')`, { settle: 450 });
  await click(`${S}.querySelector('[data-nexxpass-quick-toggle]')`, { settle: 250 });
  assert.equal(await ev(`${S}.querySelector('[data-nexxpass-quick-tray]')?.style.display`), 'flex', 'quick-copy tray expands on ⋯ click');
  await click(`${S}.querySelector('[data-nexxpass-quick-action="password"]')`, { settle: 300 });
  assert.equal(await ev(`window.__copiedLog.at(-1)`), 'Pw1-filled', 'quick-copy password writes secret to clipboard');
  assert.ok((await msgs('scheduleClipboardClear')).length >= 1, 'copying secret schedules clipboard auto-clear');
  await ev(`formDetector._clearCopiedSecretIfMatch('Pw1-filled')`);
  assert.equal(await ev(`window.__copiedLog.at(-1)`), '', 'clipboard auto-clear wipes matching secret');
  await key('Escape');
  await ev(`__respond = __realRespond`);

  // Per-Site Pause / Never Autofill exclusion list
  await ev(`formDetector._setPausedDomains([location.hostname])`);
  await sleep(150);
  assert.equal(await ev(`Boolean(document.getElementById('iu')._nexxpassOverlay)`), false, 'pausing site removes field overlays');
  await fieldClick('iu');
  assert.equal(await ev(openOn), null, 'pausing site suppresses inline menu auto-open');
  await ev(`formDetector._setPausedDomains([])`);
  await sleep(250);
  assert.equal(await ev(`Boolean(document.getElementById('iu')._nexxpassOverlay)`), true, 'resuming site restores field overlays');

  // Inline Watchtower security hint badge (Weak / Reused) + compact horizontal row layout after typeahead filter
  await ev(`window.__realRespond = __respond;
    __respond = (m) => {
      if (m.type === 'showAutofillMenu' && (m.formKind || 'login') === 'login')
        return { success: true, vaultStatus: 'unlocked', passkeys: [], credentials: [
          { id: 'c1', title: 'nexxserve.dev', username: 'yvesgenocadiot@gmail.com', recordType: 'login', domain: 'nexxserve.dev', scheme: 'http', securityAlerts: ['weak', 'reused'] },
          { id: 'c2', title: 'nexxserve.dev', username: 'yves.alt@gmail.com', recordType: 'login', domain: 'nexxserve.dev', scheme: 'http' }] };
      return __realRespond(m);
    };
    document.getElementById('iu').value = '';`);
  await click(`document.getElementById('iu')._nexxpassOverlay.querySelector('button')`, { settle: 350 });
  assert.equal(await ev(`${S}.querySelector('[data-nexxpass-security-hint]')?.textContent`), 'Weak',
    'Watchtower Weak amber badge rendered on login row');
  // Typeahead filter must preserve flex horizontal row layout (never reset display to inline/block)
  await ev(`formDetector._applyMenuFilter('yves')`);
  const rowMetrics = await ev(`(() => {
    const pop = ${S}.querySelector('.nexxpass-autofill-popover');
    const row = [...pop.querySelectorAll('button')].find(b => b._nexxpassFilter);
    const more = pop.querySelector('[data-nexxpass-quick-toggle]');
    const popR = pop.getBoundingClientRect();
    const rowR = row.getBoundingClientRect();
    const moreR = more.getBoundingClientRect();
    return {
      display: getComputedStyle(row).display,
      height: Math.round(rowR.height),
      moreInsidePopover: moreR.right <= popR.right + 1
    };
  })()`);
  assert.equal(rowMetrics.display, 'flex', 'filtered row stays display:flex');
  assert.ok(rowMetrics.height < 64, `compact horizontal row height (${rowMetrics.height}px < 64px)`);
  assert.equal(rowMetrics.moreInsidePopover, true, '⋯ quick-action button stays neatly inside popover bounds');
  await key('Escape');
  await ev(`__respond = __realRespond`);

  // Masked / Alias email suggestion on sign-up form
  await ev(`window.__realRespond = __respond;
    __respond = (m) => {
      if (m.type === 'getEmailAliasConfig') return { success: true, enabled: true, provider: 'custom' };
      if (m.type === 'generateEmailAlias') return { success: true, email: 'signup-a1b2c3@aliases.me', provider: 'custom' };
      return __realRespond(m);
    };
    document.getElementById('jemail').value = '';
    document.getElementById('join').scrollIntoView({ block: 'center' })`);
  await fieldClick('jemail');
  assert.equal(await ev(`Boolean(${S}.querySelector('[data-nexxpass-alias-email]'))`), true, 'masked email suggestion offered on sign-up email field');
  await click(`${S}.querySelector('[data-nexxpass-alias-email]')`, { settle: 400 });
  assert.equal(await ev(`document.getElementById('jemail').value`), 'signup-a1b2c3@aliases.me', '1-click masked email fills sign-up input');
  await ev(`__respond = __realRespond`);

  // Custom UI Checkout Dropdown (ARIA role="combobox" + listbox portal, like Radix / MUI / React Select)
  await ev(`(() => {
    const wrap = document.createElement('form'); wrap.id = 'spaCheckout';
    wrap.innerHTML = '<input id="spaStreet" autocomplete="street-address" placeholder="Street">' +
      '<button type="button" id="spaCountry" role="combobox" aria-haspopup="listbox" aria-controls="spaListbox" aria-label="Country">Select country</button>' +
      '<div id="spaListbox" role="listbox" style="display:none"><div role="option" data-value="US">United States</div><div role="option" data-value="FR">France</div></div>';
    document.body.appendChild(wrap);
    const btn = document.getElementById('spaCountry');
    const lb = document.getElementById('spaListbox');
    btn.addEventListener('click', () => { lb.style.display = 'block'; });
    lb.querySelectorAll('[role="option"]').forEach(o => o.addEventListener('click', () => {
      btn.dataset.selected = o.dataset.value; btn.textContent = o.textContent; lb.style.display = 'none';
    }));
    formDetector.scanForForms();
    wrap.scrollIntoView({ block: 'center' });
  })()`);
  await sleep(250);
  await ev(`(() => {
    const spaFields = formDetector.detectedForms.get(document.getElementById('spaStreet'));
    formDetector._fillIdentityFields(spaFields, { streetAddress: '12 rue Lepic', country: 'FR' });
  })()`);
  await sleep(150);
  assert.equal(await ev(`document.getElementById('spaCountry').dataset.selected`), 'FR',
    'custom ARIA combobox dropdown filled via option matching');
  assert.equal(await ev(`document.getElementById('spaCountry').textContent`), 'France');
  await ev(`document.getElementById('spaCheckout').remove()`);

  // Save prompt handed to the next page
  const savePrompt = `Boolean([...${S}.querySelectorAll('[role="dialog"]')].find(d => d.textContent.includes('Save this login?')))`;
  await send('Page.navigate', { url: `${pageUrl}handoff/plain` });
  await sleep(1200);
  assert.equal(await ev(savePrompt), true, 'next page shows the save prompt');
  await send('Page.navigate', { url: `${pageUrl}handoff/login` });
  await sleep(1200);
  assert.equal(await ev(savePrompt), false, 'login form again: the login failed, no prompt');
  assert.equal((await msgs('clearPendingSave')).length, 1, 'and the pending save is dropped');
  await send('Page.navigate', { url: `${pageUrl}handoff/otp` });
  await sleep(1500);
  assert.equal(await ev(savePrompt), false, 'waits while the 2FA step is on screen');
  await ev(`document.getElementById('otp').remove()`);
  await sleep(1500);
  assert.equal(await ev(savePrompt), true, 'shows once the 2FA step is done');

  // Popup in French: static labels, placeholders and accessible names
  await send('Page.navigate', { url: `${pageUrl}src/popup/popup.html` });
  await sleep(800);
  assert.equal(await ev(`document.getElementById('retryButton').textContent`), 'Réessayer la connexion');
  assert.equal(await ev(`document.getElementById('newItemPassword').placeholder`), 'Saisissez le mot de passe');
  assert.equal(await ev(`document.getElementById('lockButton').getAttribute('aria-label')`), 'Verrouiller le coffre');
  assert.equal(await ev(`document.documentElement.lang`), 'fr');
  if (shotsDir) {
    for (const scheme of ['light', 'dark']) {
      await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: scheme }] });
      await ev(`popupController._showState('locked')`);
      await sleep(150); await shoot(`${scheme}-popup-locked`, `document.querySelector('.shell')`);
      await ev(`(() => { const c = popupController; c._showState('unlocked'); c.activeDomain = 'example.com';
        c.siteMatches = [{ id: 'a', title: 'example.com', username: 'old@x.com', domain: 'example.com', recordType: 'login' },
                         { id: 'b', title: 'Bank card', username: '•••• 4242', recordType: 'card' }];
        c.allCredentials = c.siteMatches; c._renderCurrentItems(); })()`);
      await sleep(150); await shoot(`${scheme}-popup-unlocked`, `document.querySelector('.shell')`);
    }
  }

  console.log(`e2e: all checks passed${vouchV2 ? '' : ' (covered-menu check skipped: no IntersectionObserver v2)'}`);
} catch (err) {
  console.error('e2e FAILED:', err.message);
  process.exitCode = 1;
} finally {
  ws?.close();
  const exited = new Promise((r) => chrome.once('exit', r));
  chrome.kill();
  await Promise.race([exited, sleep(3000)]);
  server.close();
  try { fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5 }); } catch (_) { /* temp dir */ }
}
