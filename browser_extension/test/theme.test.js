// One palette across the extension (60-30-10): the popup, the options page
// and the in-page UI agree on every shared colour, in light and dark mode,
// and no colour outside the palette sneaks in.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.join(__dirname, '..');
const read = (f) => fs.readFileSync(path.join(root, f), 'utf8');

function cssVars(css) {
  const block = (text) => Object.fromEntries([...text.matchAll(/--([\w-]+):\s*([^;]+);/g)].map((m) => [m[1], m[2].trim()]));
  const darkStart = css.indexOf('@media (prefers-color-scheme: dark)');
  const lightRoot = css.slice(css.indexOf(':root {'), darkStart);
  const darkRoot = css.slice(darkStart, css.indexOf('}\n}', darkStart));
  return { light: block(lightRoot), dark: block(darkRoot) };
}

// In-page tokens, from menu.js's _getThemeTokens
function contentTokens(isDark) {
  const src = read('src/content/menu.js');
  const start = src.indexOf('  _getThemeTokens() {');
  const body = src.slice(start + '  _getThemeTokens() '.length, src.indexOf('\n  }\n', start) + 4);
  const fn = vm.runInNewContext(`(function () { const window = { matchMedia: () => ({ matches: ${isDark} }) }; return (function () ${body})(); })`);
  return fn();
}

const popup = cssVars(read('src/popup/popup.css'));
const options = cssVars(read('src/options/options.css'));
for (const mode of ['light', 'dark']) {
  const t = contentTokens(mode === 'dark');
  const p = popup[mode];
  const o = options[mode];
  const same = (label, ...values) => assert.equal(new Set(values).size, 1, `${mode} ${label}: ${values.join(' / ')}`);
  same('ink', t.text, p.ink, o.ink);
  same('brand accent', t.accent, t.primaryBg, p.accent, o.accent);
  same('text on accent', t.primaryText, p['on-accent'], o['on-accent']);
  same('surface', t.surface, p.surface, o.surface);
  same('border', t.border, p.border, o.border);
  same('green', t.green, p.green, o.green);
  same('amber', t.amber, p.amber, o.amber);
  same('red', t.red, p.red, o.red);
  // The brand is the ink: black on light, white on dark, like the icon.
  assert.equal(t.accent, t.text, `${mode}: accent is the ink colour`);
}
assert.notEqual(contentTokens(false).accent, contentTokens(true).accent, 'accent flips between modes');

// No colours outside the palette (white/black text, the neutrals, brand, states)
const PALETTE = new Set([
  '#FFFFFF', '#111114', '#F5F5F7', '#1C1C1F', '#141416', '#242428', '#FAFAFB', '#2C2C31',
  '#16A34A', '#22C55E', '#D97706', '#F59E0B', '#DC2626', '#F87171'
]);
const RGB_OK = /rgba?\((17, 17, 20|255, 255, 255|0, 0, 0|245, 245, 247|22, 163, 74|217, 119, 6|220, 38, 38)\b/;
function walk(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((d) =>
    d.isDirectory() ? walk(path.join(dir, d.name)) : [path.join(dir, d.name)]);
}
for (const file of walk(path.join(root, 'src')).filter((f) => /\.(js|css|html)$/.test(f))) {
  const text = fs.readFileSync(file, 'utf8');
  const rel = path.relative(root, file);
  for (const m of text.matchAll(/#[0-9a-fA-F]{6}\b/g)) {
    assert.ok(PALETTE.has(m[0].toUpperCase()), `${rel}: ${m[0]} is not in the palette`);
  }
  for (const m of text.matchAll(/rgba?\([0-9][^)]*\)/g)) {
    assert.ok(RGB_OK.test(m[0]), `${rel}: ${m[0]} is not in the palette`);
  }
}

console.log('theme: one palette, light and dark, no stray colours');
