// Per-site fields chosen from the right-click menu.
const assert = require('node:assert/strict');
const O = require('../src/content/field-overrides');

const input = (attrs) => ({ getAttribute: (n) => (n in attrs ? String(attrs[n]) : null) });

// Fingerprints keep stable attributes and skip generated ones
assert.deepEqual(O.fingerprint(input({ id: 'login-id', name: 'u', type: 'text' })), { type: 'text', id: 'login-id', name: 'u' });
assert.deepEqual(O.fingerprint(input({ id: ':r3:', name: 'acct' })), { type: 'text', name: 'acct' });
assert.deepEqual(O.fingerprint(input({ id: 'mat-input-12', placeholder: 'Account number' })), { type: 'text', placeholder: 'Account number' });
assert.equal(O.fingerprint(input({ id: 'f-1734567890', type: 'password' })), null, 'no stable attribute');
assert.equal(O.fingerprint(input({ type: 'text' })), null);

// Matching: id decides, then name, then the label-like attributes together
const byId = O.fingerprint(input({ id: 'login-id', name: 'u' }));
assert.equal(O.matches(input({ id: 'login-id', name: 'other' }), byId), true);
assert.equal(O.matches(input({ id: 'x', name: 'u' }), byId), false);
const byName = O.fingerprint(input({ name: 'pin', type: 'password' }));
assert.equal(O.matches(input({ name: 'pin', type: 'password' }), byName), true);
assert.equal(O.matches(input({ name: 'pin', type: 'text' }), byName), true, 'show-password toggle');
assert.equal(O.matches(input({ name: 'pin', type: 'email' }), byName), false, 'different kind of field');
const byLabel = O.fingerprint(input({ placeholder: 'Card ID', 'aria-label': 'Card ID' }));
assert.equal(O.matches(input({ placeholder: 'Card ID', 'aria-label': 'Card ID' }), byLabel), true);
assert.equal(O.matches(input({ placeholder: 'Card ID' }), byLabel), false);
assert.equal(O.matches(input({ id: 'a' }), null), false);

// Remember / forget / per host
let all = O.remember({}, 'bank.example', 'username', byId, 1);
all = O.remember(all, 'bank.example', 'password', byName, 2);
assert.deepEqual(O.forHost(all, 'bank.example'), { username: byId, password: byName });
assert.equal(O.forHost(all, 'other.example'), null);
// Choosing the same field for the other role moves it
all = O.remember(all, 'bank.example', 'password', byId, 3);
assert.deepEqual(O.forHost(all, 'bank.example'), { password: byId });
assert.equal(O.forHost(O.forget(all, 'bank.example'), 'bank.example'), null);
assert.deepEqual(O.remember(all, '', 'username', byId), all, 'no host: unchanged');
assert.deepEqual(O.remember(all, 'h', 'otp', byId), all, 'unknown role: unchanged');
// Bounded: oldest host goes first
let many = {};
for (let i = 0; i <= O.MAX_HOSTS; i++) many = O.remember(many, `h${i}.example`, 'username', byId, i);
assert.equal(Object.keys(many).length, O.MAX_HOSTS);
assert.equal(many['h0.example'], undefined);
// Junk in storage is ignored
assert.equal(O.forHost({ 'x.example': 'nope' }, 'x.example'), null);

console.log('field-overrides tests passed');
