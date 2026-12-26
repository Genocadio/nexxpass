// When to offer a generated password, which fields get it, and that it fits
// the field's rules.
const assert = require('node:assert/strict');
const S = require('../src/content/signup-detect');

function pw(attrs = {}) {
  const all = { type: 'password', ...attrs };
  return {
    disabled: false,
    readOnly: false,
    getAttribute: (n) => (n in all ? String(all[n]) : null)
  };
}

// Strong signals alone are enough
assert.ok(S.isNewPasswordField(pw({ autocomplete: 'new-password' })));
assert.ok(S.isNewPasswordField(pw({ name: 'confirm_password' })));
assert.ok(S.isNewPasswordField(pw({ id: 'newPassword'.replace(/([A-Z])/g, '-$1').toLowerCase() })));
const a = pw({ name: 'pass' });
const b = pw({ name: 'pass2' });
assert.ok(S.isNewPasswordField(a, { passwordFields: [a, b] }), 'password + confirm pair');

// A login field is not a new-password field
const login = pw({ name: 'password', autocomplete: 'current-password' });
assert.equal(S.isNewPasswordField(login, { passwordFields: [login], url: 'https://x.com/signup' }), false);
const plain = pw({ name: 'password' });
assert.equal(S.isNewPasswordField(plain, { passwordFields: [plain], url: 'https://x.com/login' }), false);

// Weak signals add up
assert.equal(S.isNewPasswordField(plain, { passwordFields: [plain], url: 'https://x.com/signup', hasTermsLink: true }), false);
assert.ok(S.isNewPasswordField(plain, { passwordFields: [plain], url: 'https://x.com/signup', hasTermsLink: true, hasNameField: true }));
assert.ok(S.isNewPasswordField(plain, { passwordFields: [plain], isAccountCreationForm: true, hasTermsLink: true }));

// Change form: the current field is never a target
const current = pw({ name: 'old_password' });
const next = pw({ name: 'new_password' });
const confirm = pw({ name: 'confirm_password' });
assert.ok(S.isCurrentPasswordField(current));
assert.equal(S.isNewPasswordField(current, { passwordFields: [current, next, confirm] }), false);
assert.ok(S.isNewPasswordField(next, { passwordFields: [current, next, confirm] }));
assert.deepEqual(S.newPasswordTargets([current, next, confirm]), [next, confirm]);
assert.ok(S.isCurrentPasswordField(pw({ autocomplete: 'current-password', name: 'x' })));
assert.equal(S.isCurrentPasswordField(pw({ autocomplete: 'new-password', name: 'current_password' })), false);

// Generation within the field's rules
const sequence = (() => { let i = 0; return (n) => Uint8Array.from({ length: n }, () => (i = (i * 73 + 41) % 256)); })();
const p20 = S.generatePassword({}, sequence);
assert.equal(p20.length, 20);
assert.ok(/[a-z]/.test(p20) && /[A-Z]/.test(p20) && /[0-9]/.test(p20) && /[^A-Za-z0-9]/.test(p20), p20);
assert.equal(S.generatePassword({ maxLength: 12 }).length, 12);
assert.equal(S.generatePassword({ minLength: 32 }).length, 32);
assert.equal(S.generatePassword({ maxLength: 6 }), null, 'too short to be worth suggesting');
const digitsOnlyNo = S.generatePassword({ pattern: '[A-Za-z0-9]{10,30}' });
assert.match(digitsOnlyNo, /^[A-Za-z0-9]{20}$/, 'pattern without symbols drops symbols');
assert.equal(S.generatePassword({ pattern: '[0-9]{4}' }), null, 'pattern it cannot meet');
assert.ok(S.generatePassword({ pattern: '(' }), 'invalid pattern is ignored');
assert.deepEqual(S.constraintsOf(pw({ minlength: '10', maxlength: '64', pattern: '.{10,}' })), {
  minLength: 10, maxLength: 64, pattern: '.{10,}'
});

// Unbiased: every character of a pool is reachable
const seen = new Set();
for (let i = 0; i < 300; i++) for (const ch of S.generatePassword()) seen.add(ch);
assert.equal(seen.size, 70, "every character of the 70-char set appears");

// User preferences from the menu's "Password options"
{
  const p = S.generatePassword({}, undefined, { length: 32, symbols: false });
  assert.equal(p.length, 32);
  assert.ok(!/[!@#$%^&*\-_=+?]/.test(p), 'no symbols when turned off');
  const digitsOnlyOff = S.generatePassword({}, undefined, { upper: false, digits: false, symbols: false });
  assert.match(digitsOnlyOff, /^[a-z]+$/, 'lower case only');
  assert.equal(S.generatePassword({}, undefined, { length: 3 }).length, S.MIN_LENGTH, 'never below the minimum');
  assert.equal(S.generatePassword({}, undefined, { length: 500 }).length, S.MAX_LENGTH, 'never above the maximum');
  assert.equal(S.generatePassword({ maxLength: 12 }, undefined, { length: 40 }).length, 12, 'the field\'s limit wins');
  // The field's pattern wins over the user's choice
  const needsSymbol = S.generatePassword({ pattern: '(?=.*[!@#$%^&*]).{8,}' }, undefined, { symbols: false });
  assert.match(needsSymbol, /[!@#$%^&*]/);

  // 1Password-style memorable passphrases & strength estimation
  const phrase = S.generatePassword({}, undefined, { mode: 'memorable', words: 4 });
  assert.match(phrase, /^[A-Z][a-z]+(?:[0-9]{2})?(?:-[A-Z][a-z]+(?:[0-9]{2})?){3}$/, `memorable passphrase format: ${phrase}`);
  assert.match(phrase, /[0-9]{2}/, 'memorable passphrase includes digits by default');
  const lowerPhrase = S.generatePassphrase({}, undefined, { words: 3, upper: false, digits: false });
  assert.match(lowerPhrase, /^[a-z]+-[a-z]+-[a-z]+$/, `lowercase passphrase: ${lowerPhrase}`);
  const boundedPhrase = S.generatePassphrase({ maxLength: 14 }, undefined, { words: 5 });
  assert.ok(boundedPhrase && boundedPhrase.length <= 14, `respects maxLength: ${boundedPhrase}`);
  // Pattern that forbids hyphens falls back cleanly
  const noHyphen = S.generatePassword({ pattern: '[A-Za-z0-9]{12,24}' }, undefined, { mode: 'memorable', words: 3 });
  assert.ok(noHyphen && /^[A-Za-z0-9]{12,24}$/.test(noHyphen), `pattern-safe memorable fallback: ${noHyphen}`);
  assert.equal(S.estimateStrength('abc').score, 1);
  assert.equal(S.estimateStrength('Abcd1234').score, 2);
  assert.equal(S.estimateStrength('Cedar-Orbit-Velvet48-Harbor').score, 4);
  assert.equal(S.estimateStrength(p20).score, 4);
}

console.log('signup-detect tests passed');
