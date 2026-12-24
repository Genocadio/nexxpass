// The content script's DOM-driven rescans must coalesce: many mutation
// batches before the scheduled run produce exactly one scan.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../src/content/core.js'), 'utf8');
const start = source.indexOf('  _scheduleRescan(');
const end = source.indexOf('  _setupMutationObserver() {');
assert.ok(start > 0 && end > start, 'scheduler methods found');
const constants = source.match(/const RESCAN_[A-Z_]+ = \d+;/g).join('\n');

function harness({ withIdle }) {
  const queued = [];
  const window = {};
  if (withIdle) {
    window.requestIdleCallback = (fn, opts) => { queued.push({ fn, opts }); return queued.length; };
    window.cancelIdleCallback = (id) => { queued[id - 1].cancelled = true; };
  }
  const context = vm.createContext({
    window,
    setTimeout: (fn) => { queued.push({ fn }); return queued.length; },
    clearTimeout: (id) => { queued[id - 1].cancelled = true; },
  });
  vm.runInContext(`${constants}\nclass T {\n${source.slice(start, end)}\n}\nthis.T = T;`, context);
  const t = new context.T();
  t.calls = { scan: 0, totp: 0, cleanup: 0 };
  t.scanForForms = () => t.calls.scan++;
  t._scheduleTotpSetupScan = () => t.calls.totp++;
  t._cleanupStaleOverlays = () => t.calls.cleanup++;
  const flush = () => {
    while (queued.length) {
      const job = queued.shift();
      if (!job.cancelled) job.fn();
    }
  };
  return { t, queued, flush };
}

for (const withIdle of [true, false]) {
  const { t, queued, flush } = harness({ withIdle });
  for (let i = 0; i < 50; i++) t._scheduleRescan({ rescan: true, cleanup: i === 7 });
  assert.equal(queued.length, 1, 'one scheduled run for 50 batches');
  if (withIdle) assert.equal(queued[0].opts.timeout, 250);
  flush();
  assert.deepEqual({ ...t.calls }, { scan: 1, totp: 1, cleanup: 1 });

  // Cleanup-only batches do not trigger a full scan.
  t._scheduleRescan({ rescan: false, cleanup: true });
  flush();
  assert.deepEqual({ ...t.calls }, { scan: 1, totp: 1, cleanup: 2 });

  // A cancelled run never fires.
  t._scheduleRescan({ rescan: true });
  t._cancelScheduledRescan();
  flush();
  assert.equal(t.calls.scan, 1);
}

console.log('rescan coalescing: ok');
