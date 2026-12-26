// Every locale has the same messages and placeholders as English, every key
// the code asks for exists, and no message is left unused.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..');
const localesDir = path.join(root, '_locales');
const load = (lang) => JSON.parse(fs.readFileSync(path.join(localesDir, lang, 'messages.json'), 'utf8'));
const en = load('en');
const tokens = (message) => (message.match(/\$[A-Z0-9_]+\$/g) || []).sort();

const langs = fs.readdirSync(localesDir).filter((d) => fs.existsSync(path.join(localesDir, d, 'messages.json')));
assert.ok(langs.includes('en') && langs.length >= 4, `locales: ${langs}`);
for (const lang of langs) {
  const msgs = load(lang);
  assert.deepEqual(Object.keys(msgs).sort(), Object.keys(en).sort(), `${lang}: same keys as en`);
  for (const [key, entry] of Object.entries(en)) {
    const other = msgs[key];
    assert.ok(other.message && other.message.trim(), `${lang}.${key} is not empty`);
    assert.deepEqual(other.placeholders || null, entry.placeholders || null, `${lang}.${key} placeholders`);
    assert.deepEqual(tokens(other.message), tokens(entry.message), `${lang}.${key} uses the same $PLACEHOLDERS$`);
    for (const name of Object.keys(entry.placeholders || {})) {
      assert.ok(entry.message.includes(`$${name.toUpperCase()}$`), `en.${key} uses $${name.toUpperCase()}$`);
    }
  }
}

// Keys used by the code
function walk(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((d) =>
    d.isDirectory() ? walk(path.join(dir, d.name)) : [path.join(dir, d.name)]);
}
const used = new Set();
const sources = walk(path.join(root, 'src')).filter((f) => /\.(js|html)$/.test(f));
for (const file of [...sources, path.join(root, 'manifest.json')]) {
  const text = fs.readFileSync(file, 'utf8');
  for (const m of text.matchAll(/(?:nexxpassT|getMessage|\bt)\(\s*'([A-Za-z0-9_]+)'/g)) used.add(m[1]);
  for (const m of text.matchAll(/__MSG_([A-Za-z0-9_]+)__/g)) used.add(m[1]);
  for (const m of text.matchAll(/data-i18n(?:-[a-z-]+)?="([A-Za-z0-9_]+)"/g)) used.add(m[1]);
}
for (const key of used) assert.ok(en[key], `en has a message for "${key}"`);
// Keys passed through a variable or a ternary still appear as string literals.
const allText = [...sources, path.join(root, 'manifest.json')].map((f) => fs.readFileSync(f, 'utf8')).join('\n');
const unused = Object.keys(en).filter((k) => !used.has(k) && !allText.includes(`'${k}'`));
assert.deepEqual(unused, [], 'every message is used');

console.log(`locales: ${langs.join(', ')} · ${Object.keys(en).length} messages, all used`);
