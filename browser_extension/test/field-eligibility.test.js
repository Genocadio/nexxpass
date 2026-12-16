const assert = require('node:assert/strict');
const { isLoginPasswordCandidate, isUsernameCandidate } = require('../src/content/field-eligibility');

function input({ type = 'text', autocomplete = '', name = '', placeholder = '', disabled = false } = {}) {
  const attrs = { type, autocomplete, name, placeholder };
  return {
    ...attrs,
    disabled,
    readOnly: false,
    getAttribute(attribute) {
      return attrs[attribute] || null;
    }
  };
}

assert.equal(isUsernameCandidate(input({ type: 'email', name: 'email' })), false);
assert.equal(
  isUsernameCandidate(input({ type: 'email', name: 'email' }), { hasPasswordField: true }),
  true
);
assert.equal(
  isUsernameCandidate(input({ type: 'text', name: 'email' }), { hasPasswordField: true }),
  true
);
assert.equal(isUsernameCandidate(input({ autocomplete: 'username' })), true);
assert.equal(isUsernameCandidate(input({ autocomplete: 'email' })), false);
assert.equal(
  isUsernameCandidate(input({ type: 'email', name: 'billing_email' }), { hasPasswordField: true }),
  false
);
assert.equal(isUsernameCandidate(input({ name: 'search' })), false);
assert.equal(isUsernameCandidate(input({ name: 'username' }), { isAccountCreationForm: true }), false);

assert.equal(isLoginPasswordCandidate(input({ type: 'password', autocomplete: 'current-password' })), true);
assert.equal(isLoginPasswordCandidate(input({ type: 'password', autocomplete: 'new-password' })), false);
assert.equal(isLoginPasswordCandidate(input({ type: 'password', name: 'confirm_password' })), false);
assert.equal(isLoginPasswordCandidate(input({ type: 'password' }), { isAccountCreationForm: true }), false);
