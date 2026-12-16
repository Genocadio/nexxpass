# Browser Extension - Testing Guide

## Test Environment Setup

### Prerequisites
- Node.js 16+
- Chrome 90+ or Firefox 88+
- NexxPass desktop app (or mock native host)
- A few test credentials saved in vault

### Development Setup

```bash
cd browser_extension
npm install
npm run dev  # Launches extension in Chrome
```

## Test Categories

### 1. Core Functionality (BR-01-04)

#### Test: Native Messaging Connection (BR-01)

**Setup**:
- Load extension in Chrome
- Open background worker inspector: `chrome://extensions/` → NexxPass → "Inspect views"

**Test**:
```javascript
// In background script console
await nativeMessaging.ping()
```

**Expected**:
```json
{
  "version": "1.0",
  "success": true,
  "data": {
    "version": "1.0.0",
    "vaultStatus": "locked"
  }
}
```

**Pass Criteria**: Response arrives within 5 seconds, no errors

---

#### Test: Form Detection (BR-02)

**Setup**:
- Navigate to https://github.com/login
- Open browser console

**Test**:
1. Look for NexxPass icon in password field
2. Right-click → Inspect → check for `nexxpass-autofill-overlay` elements

**Expected**:
- 🔐 button appears over password fields
- Console logs "Detected login form"
- Form analysis shows username and password fields

**Pass Criteria**: Button visible, form detected, no JS errors

**Negative checks**:
1. On a signup, password-reset, newsletter, or contact form, verify no login icon appears on email, name, or new-password fields.
2. On a login page, verify credentials stored only for a different website are not suggested.
3. On checkout, verify card and address icons appear only on matching visible card/address fields.

---

#### Test: Vault Status Display (BR-12)

**Setup**:
- Click NexxPass extension icon

**Test A - Vault Locked**:
1. Verify popup shows "Vault Locked"
2. Status indicator shows 🔒 icon
3. "Unlock Vault" button visible

**Test B - Vault Unlocked**:
1. Click "Unlock Vault"
2. Verify main menu appears
3. Status indicator shows ✓ icon
4. Search box visible

**Pass Criteria**: Correct UI for each state, no crashes

---

#### Test: Credential Search (BR-03)

**Setup**:
- Vault unlocked
- Have credentials with domains: github.com, google.com, etc.
- On github.com login page

**Test A - Domain-Based Search**:
1. Click NexxPass icon
2. Verify it shows credentials for github.com

**Test B - Query Search**:
1. Click NexxPass icon
2. Type "github" in search box
3. Press Enter or click search button

**Expected**:
- Results show matching credentials
- Each shows title and username
- No passwords visible in list

**Pass Criteria**: Correct credentials returned, quick response

---

#### Test: Autofill (BR-04)

**Setup**:
- Vault unlocked
- On login page (github.com, google.com, etc.)
- Have matching credentials saved

**Test A - Click Autofill Button**:
1. Look for 🔐 button on password field
2. Click it
3. Select a credential from popup

**Test B - Use Popup Menu**:
1. Click NexxPass icon in toolbar
2. Select a credential from list

**Expected**:
- Username field filled
- Password field filled
- Form ready to submit
- Window closes

**Pass Criteria**: Both fields filled correctly, no errors

---

### 2. Advanced Features (BR-05-11)

#### Test: Password Generation (BR-06)

**Setup**:
- Vault unlocked
- In popup or on login page

**Test**:
1. Click "Generate Password" button
2. Verify password appears in text field
3. Click "Regenerate" (🔄 button)
4. Change settings (length, symbols, etc.)
5. Click "Use Password"

**Expected**:
- Different password each generation
- Respects length setting
- Includes/excludes symbols based on checkbox
- Password usable in forms

**Pass Criteria**: Generated passwords match settings, no failures

---

#### Test: Vault Search (BR-07)

**Setup**:
- Vault unlocked
- Multiple credentials saved

**Test**:
1. Click "View All Credentials"
2. See complete list
3. Search by typing query
4. Filter by domain

**Expected**:
- All credentials visible
- Search results update as you type
- Supports fuzzy search
- Results show title and username

**Pass Criteria**: Responsive, accurate results, good UX

---

#### Test: Multiple Accounts (BR-08)

**Setup**:
- Save 2+ credentials for same domain (e.g., github.com/alice, github.com/bob)
- On login page

**Test**:
1. Trigger autofill
2. Popup shows both credentials
3. Select either one
4. Correct one fills

**Expected**:
- Both appear in list
- Both are selectable
- Fills with correct username/password

**Pass Criteria**: Can distinguish between accounts

---

### 3. Error Handling & Edge Cases

#### Test: Vault Not Running

**Setup**:
- Kill NexxPass process
- Or unregister native host

**Test**:
1. Click NexxPass icon
2. Observe error state

**Expected**:
- Shows "NexxPass Not Available"
- "Retry Connection" button works
- No crashes

**Pass Criteria**: Graceful degradation

---

#### Test: Vault Locked During Use

**Setup**:
- Vault unlocked
- Wait 15 minutes for session to expire

**Test**:
1. Try to search or fill
2. Extension prompts to unlock

**Expected**:
- Unlock prompt appears
- Can unlock and continue
- Or cancel and stop

**Pass Criteria**: Session expiry handled correctly

---

#### Test: Domain Mismatch Warning

**Setup**:
- Credential for github.com
- Try to fill on evil-github.com

**Test**:
1. Click autofill
2. Observe warning

**Expected**:
- Warning shown: "Domain mismatch"
- Stored domain: github.com
- Requested: evil-github.com
- Ask for confirmation

**Pass Criteria**: Phishing protection active

---

#### Test: Invalid Credentials

**Setup**:
- Select credential that doesn't exist (deleted)

**Test**:
1. Click autofill
2. Extension handles error

**Expected**:
- Error message shown
- "Credential not found"
- Can retry or cancel

**Pass Criteria**: No crashes, helpful message

---

### 4. Security Tests

#### Test: HMAC Signature Validation

**Setup**:
- Tamper with message signature in background script

**Test**:
```javascript
// Modify request signature
const msg = { ...originalMsg };
msg.signature = 'tampered123';
// Try to send
```

**Expected**:
- NexxPass rejects with "Invalid signature"
- Error logged
- No data returned

**Pass Criteria**: Signature validation works

---

#### Test: Replay Attack Prevention

**Setup**:
- Intercept a valid request
- Replay same request multiple times

**Test**:
1. Capture JSON in console
2. Call it again with same data

**Expected**:
- First call succeeds
- Second call fails (nonce already used or timestamp expired)

**Pass Criteria**: Each request is unique

---

#### Test: No Password Caching

**Setup**:
- Fill credential
- Check browser storage and memory

**Test**:
1. Click autofill
2. Password fills
3. Check localStorage: `chrome.storage.local.get()`
4. Check sessionStorage: `sessionStorage`

**Expected**:
- Passwords NOT in localStorage
- Passwords NOT in sessionStorage
- Passwords NOT in JavaScript variables
- Only in DOM temporarily

**Pass Criteria**: No persistence of credentials

---

#### Test: Clipboard Security

**Setup**:
- Fill password
- Copy to clipboard

**Test**:
1. Password auto-filled
2. Verify clipboard contains password
3. Wait 5 seconds
4. Check clipboard again

**Expected**:
- Clipboard clears after 30 seconds
- Can't recover password after timeout

**Pass Criteria**: Clipboard auto-clear works

---

### 5. Browser Compatibility

#### Test: Chrome

**Setup**: Chrome 90+

**Test**:
1. Load extension
2. Run all tests above
3. Check `chrome://extensions/` for errors
4. Background script works

**Expected**: All tests pass

**Pass Criteria**: No Chrome-specific issues

---

#### Test: Firefox

**Setup**: Firefox 88+

**Test**:
1. Load extension as temporary add-on
2. Run all tests above
3. Check about:debugging for errors

**Expected**: All tests pass

**Pass Criteria**: No Firefox-specific issues

---

### 6. Performance Tests

#### Test: Form Detection Speed

**Setup**:
- Large page with many forms

**Test**:
1. Load page
2. Measure time to detect forms
3. Check CPU usage

**Expected**:
- Detection < 100ms
- No noticeable lag
- < 5% CPU usage

**Pass Criteria**: Efficient DOM scanning

---

#### Test: Search Performance

**Setup**:
- 1000+ credentials in vault
- Search for one

**Test**:
1. Type search query
2. Measure time to results
3. Check response latency

**Expected**:
- Results < 500ms
- Responsive UI
- No freezing

**Pass Criteria**: Scales to large vaults

---

#### Test: Memory Usage

**Setup**:
- Use extension for 30+ minutes

**Test**:
1. Open Chrome DevTools
2. Memory tab
3. Take heap snapshot
4. Check for leaks

**Expected**:
- No memory growth
- < 50MB total
- No detached DOM nodes

**Pass Criteria**: No memory leaks

---

### 7. Integration Tests

#### Test: Full Autofill Flow

**Setup**:
- Fresh NexxPass installation
- One credential saved
- Browser extension loaded

**Test**:
1. Navigate to login page
2. See autofill button
3. Click it
4. Unlock vault if needed
5. Select credential
6. Form fills
7. Can submit

**Expected**:
- Seamless flow
- No manual steps needed
- Form submits successfully

**Pass Criteria**: End-to-end works

---

#### Test: Multiple Tabs

**Setup**:
- Open 3+ login pages in different tabs
- Each for different service

**Test**:
1. Click extension icon in each tab
2. Verify correct credentials shown per tab
3. Autofill in each

**Expected**:
- Each tab gets correct domain match
- No cross-contamination
- Each works independently

**Pass Criteria**: Tab isolation works

---

## Test Data

### Sample Credentials

```
Domain: github.com
Title: GitHub (personal)
Username: alice@example.com
Password: SecurePass123!

Domain: google.com
Title: Google Account
Username: alice.smith@gmail.com
Password: GooglePass456!

Domain: bank.example.com
Title: My Bank
Username: alice
Password: BankSecure789!
```

## Test Automation (Future)

```javascript
// Example automated test
describe('NexxPass Extension', () => {
  test('detects login form', async () => {
    await page.goto('https://github.com/login');
    const overlay = await page.$('.nexxpass-autofill-overlay');
    expect(overlay).toBeTruthy();
  });

  test('fills credential', async () => {
    // Simulate autofill
    const response = await chrome.runtime.sendMessage({
      type: 'getCredentialForFill',
      credentialId: 'test-id',
      domain: 'github.com'
    });
    expect(response.success).toBe(true);
    expect(response.data.username).toBeDefined();
  });
});
```

## Regression Testing

Before each release, run:
1. All tests above
2. On both Chrome and Firefox
3. On macOS, Windows, Linux
4. With 3+ different vault sizes (10, 100, 1000 credentials)

## Issue Reporting

Template for test failures:

```markdown
## Test: [Name]
**Environment**: Chrome 110, macOS 13.5
**Vault Size**: 50 credentials
**Reproducibility**: Always / Sometimes / Once

**Steps**:
1. ...
2. ...
3. ...

**Expected**: 
...

**Actual**: 
...

**Console Errors**:
[Copy from DevTools]

**Screenshots**: 
[Attach if helpful]
```

