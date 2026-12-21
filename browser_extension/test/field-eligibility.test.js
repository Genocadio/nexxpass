const assert = require('node:assert/strict');
const {
  isLoginPasswordCandidate,
  isOtpCandidate,
  isSearchOrComboboxControl,
  isUsernameCandidate
} = require('../src/content/field-eligibility');

function input({
  type = 'text',
  autocomplete = '',
  name = '',
  id = '',
  placeholder = '',
  role = '',
  ariaLabel = '',
  ariaAutocomplete = '',
  ariaHasPopup = '',
  dataTestId = '',
  enterKeyHint = '',
  disabled = false
} = {}) {
  const attrs = {
    type,
    autocomplete,
    name,
    id,
    placeholder,
    role,
    'aria-label': ariaLabel,
    'aria-autocomplete': ariaAutocomplete,
    'aria-haspopup': ariaHasPopup,
    'data-testid': dataTestId,
    enterkeyhint: enterKeyHint
  };
  return {
    ...attrs,
    disabled,
    readOnly: false,
    getAttribute(attribute) {
      return attrs[attribute] || null;
    }
  };
}

// Legitimate login username cases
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
assert.equal(isUsernameCandidate(input({ name: 'username' })), true);
assert.equal(isUsernameCandidate(input({ autocomplete: 'email' })), false);
assert.equal(
  isUsernameCandidate(input({ type: 'email', name: 'billing_email' }), { hasPasswordField: true }),
  false
);
assert.equal(isUsernameCandidate(input({ name: 'search' })), false);
assert.equal(isUsernameCandidate(input({ name: 'username' }), { isAccountCreationForm: true }), false);

// Slack / SPA channel search & combobox false-positive guards
assert.equal(
  isUsernameCandidate(input({ placeholder: 'Jump to a channel or user', role: 'combobox' })),
  false
);
assert.equal(
  isUsernameCandidate(input({ ariaLabel: 'Find channels or users' })),
  false
);
assert.equal(
  isUsernameCandidate(input({ name: 'user', ariaAutocomplete: 'list' })),
  false
);
assert.equal(
  isUsernameCandidate(input({ placeholder: 'Select user', role: 'searchbox' })),
  false
);
assert.equal(
  isUsernameCandidate(input({ name: 'user' })),
  false
);
assert.equal(
  isUsernameCandidate(input({ name: 'user' }), { hasPasswordField: true }),
  true
);
assert.equal(
  isUsernameCandidate(input({ name: 'username' }), { inSearchContainer: true }),
  false
);
assert.equal(
  isUsernameCandidate(input({ dataTestId: 'channel_search_input', name: 'user' })),
  false
);
assert.equal(
  isSearchOrComboboxControl(input({ enterKeyHint: 'search' })),
  true
);

// Login password cases
assert.equal(isLoginPasswordCandidate(input({ type: 'password', autocomplete: 'current-password' })), true);
assert.equal(isLoginPasswordCandidate(input({ type: 'password', autocomplete: 'new-password' })), false);
assert.equal(isLoginPasswordCandidate(input({ type: 'password', name: 'confirm_password' })), false);
assert.equal(isLoginPasswordCandidate(input({ type: 'password' }), { isAccountCreationForm: true }), false);
assert.equal(isLoginPasswordCandidate(input({ type: 'password', name: 'old_password' })), false);
assert.equal(isLoginPasswordCandidate(input({ type: 'password', name: 'change_password' })), false);

// Extra username false-positive guards
assert.equal(isUsernameCandidate(input({ name: 'display_name' }), { hasPasswordField: true }), false);
assert.equal(isUsernameCandidate(input({ name: 'new_username' }), { hasPasswordField: true }), false);

// OTP detection guards
assert.equal(isOtpCandidate(input({ autocomplete: 'one-time-code', name: 'code' })), true);
assert.equal(isOtpCandidate(input({ name: 'otp' })), true);
assert.equal(isOtpCandidate(input({ name: 'card_cvc', placeholder: 'CVC' })), false);
assert.equal(isOtpCandidate(input({ name: 'device_passcode' })), false);
assert.equal(isOtpCandidate(input({ name: 'zip_code' })), false);
assert.equal(isOtpCandidate(input({ name: 'user' })), false);
assert.equal(isLoginPasswordCandidate(input({ type: 'password', name: 'verify_otp' })), false);
