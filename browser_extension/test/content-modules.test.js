// The content script is split into feature files that add methods to
// FormDetector. Each file is loaded here in its own scope (as if top-level
// const/class were not shared between content scripts), so nothing may rely
// on another file's top-level names except what core.js puts on globalThis.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.join(__dirname, '..');
const manifest = JSON.parse(fs.readFileSync(path.join(root, 'manifest.json'), 'utf8'));
const files = manifest.content_scripts.find((cs) => cs.js.some((f) => f.endsWith('/core.js'))).js;
assert.equal(files.at(-1), 'src/content/main.js', 'main.js loads last');
assert.ok(files.indexOf('src/content/core.js') < files.indexOf('src/content/trusted-ui.js'), 'core.js before features');

const context = vm.createContext({ console });
context.globalThis = context;
for (const file of files.filter((f) => !f.endsWith('/main.js'))) {
  const code = fs.readFileSync(path.join(root, file), 'utf8');
  vm.runInContext(`(function () {\n${code}\n})();`, context, { filename: file });
}

const proto = context.FormDetector.prototype;
const methods = Object.getOwnPropertyNames(proto).filter((n) => n !== 'constructor');
for (const name of [
  'start', 'destroy', 'scanForForms', '_uiRoot', '_onTrustedClick', '_attachAutofillOverlay',
  '_renderAutofillPopover', '_onMenuKey', '_setInputValue', '_fillFormWithCredential',
  '_extractCaptureData', '_armSaveBanner', '_renderSaveBanner', '_onWebAuthnMessage'
]) {
  assert.equal(typeof proto[name], 'function', `${name} is on FormDetector`);
}
assert.ok(methods.length >= 88, `all methods present (${methods.length})`);
assert.throws(
  () => context.nexxpassMixin(class { start() {} }),
  /start is defined twice/,
  'a duplicate method fails loudly'
);
console.log(`content modules: ${files.length} files, ${methods.length} methods`);

// The save banner: the never-save list covers subdomains, and a plain-http
// page off this machine is marked insecure.
(async () => {
  const detector = Object.create(proto);
  context.chrome = { storage: { local: { get: async () => ({ nxpNeverSaveDomains: ['example.com'] }) } } };
  assert.equal(await detector._isNeverSaveDomain('www.example.com'), true, 'the site itself');
  assert.equal(await detector._isNeverSaveDomain('login.example.com'), true, 'a subdomain');
  assert.equal(await detector._isNeverSaveDomain('notexample.com'), false, 'a different site');

  const page = (protocol, hostname) => { context.window = { location: { protocol, hostname } }; };
  page('http:', 'router.example');
  assert.equal(detector._isInsecurePage(), true, 'plain http');
  page('https:', 'bank.example');
  assert.equal(detector._isInsecurePage(), false, 'https');
  for (const host of ['localhost', '127.0.0.1', '[::1]', 'app.localhost']) {
    page('http:', host);
    assert.equal(detector._isInsecurePage(), false, `loopback ${host}`);
  }
  console.log('save banner: never-save list and insecure page checks');
})().catch((err) => { console.error(err); process.exit(1); });
