// Narrowing suggestions as the person types.
const assert = require('node:assert/strict');
const F = require('../src/content/suggest-filter');

// Folding ignores case and accents but keeps positions
assert.equal(F.fold('ÉLodie@Café.fr'), 'elodie@cafe.fr');
assert.equal(F.fold('Straße').length, 'Straße'.length);

// Prefix, then word start, then anywhere
assert.deepEqual(F.locate('work@example.com', 'wo'), { score: F.PREFIX, start: 0 });
assert.deepEqual(F.locate('Jane Work', 'wo'), { score: F.WORD_START, start: 5 });
assert.deepEqual(F.locate('network', 'wo'), { score: F.ANYWHERE, start: 3 });
assert.equal(F.locate('old@example.com', 'wo').score, F.NONE);
assert.equal(F.locate('jane.doe@x.com', 'doe').score, F.WORD_START, 'after a dot');
assert.equal(F.locate('élodie@x.com', 'elo').score, F.PREFIX, 'accents ignored');
assert.equal(F.locate('anything', '').score, F.PREFIX, 'empty query keeps all');
assert.equal(F.locate('anything', '   ').score, F.PREFIX);

// Filter: best first, ties keep the vault's order
const creds = [
  { id: 'a', username: 'old@example.com', title: 'Example' },
  { id: 'b', username: 'jane@network.io', title: 'Network' },
  { id: 'c', username: 'work@example.com', title: 'Example' },
  { id: 'd', username: 'wolf@example.com', title: 'Example' }
];
const values = (c) => [c.username, c.title];
assert.deepEqual(F.filter(creds, 'wo', values).map((m) => m.item.id), ['c', 'd', 'b']);
assert.deepEqual(F.filter(creds, 'WORK', values).map((m) => m.item.id), ['c', 'b'], 'case ignored; inside a word ranks last');
assert.deepEqual(F.filter(creds, 'zz', values), []);
assert.deepEqual(F.filter(creds, '', values).map((m) => m.item.id), ['a', 'b', 'c', 'd']);
const hit = F.filter(creds, 'net', values)[0];
assert.equal(hit.item.id, 'b');
assert.equal(hit.valueIndex, 1, 'title starts with it: better than the middle of the username');
assert.equal(F.filter([{ username: null, title: 'Bank' }], 'ba', values).length, 1, 'missing values skipped');

// Exact value: nothing left to suggest
assert.equal(F.isExact(['work@example.com', 'Example'], 'Work@Example.com '), true);
assert.equal(F.isExact(['work@example.com'], 'work@'), false);
assert.equal(F.isExact(['x'], ''), false);

console.log('suggest filter: prefix, word start, anywhere; accents and case ignored');
