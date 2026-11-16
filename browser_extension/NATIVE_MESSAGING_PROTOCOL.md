# NexxPass Browser Extension ↔ Native Messaging Protocol

## Overview

The browser extension communicates with the NexxPass desktop application via the Chrome/Firefox native messaging API. This document defines the message format, authentication, and request-response flow.

## Security Model

**Authentication**: HMAC-SHA256 using a shared secret derived from the vault master key.

- Each request must include a valid HMAC signature
- NexxPass validates the signature before processing
- Prevents unrelated applications from spoofing vault requests
- Timestamp-based replay attack prevention (5-minute window)

## Message Format

All messages are JSON objects sent over the native messaging channel.

```typescript
// Base message structure
interface Message {
  version: string;        // "1.0"
  id: string;            // UUID for request tracking
  action: string;        // Request type
  params: object;        // Action-specific parameters
  timestamp: number;     // Unix timestamp (milliseconds)
  nonce: string;         // Random 16-byte hex string
  signature: string;     // HMAC-SHA256(message_body, secret_key)
}

// Response structure
interface Response {
  version: string;
  id: string;            // Echoes request ID
  success: boolean;
  data?: object;         // Success payload
  error?: {
    code: string;        // Error code (e.g., "VAULT_LOCKED", "INVALID_DOMAIN")
    message: string;     // Human-readable error
  };
  timestamp: number;
}
```

## Authentication Mechanism

### Signature Generation (Client)

```javascript
// 1. Prepare message body (without signature)
const body = {
  version: "1.0",
  id: crypto.randomUUID(),
  action: "searchCredentials",
  params: { domain: "github.com" },
  timestamp: Date.now(),
  nonce: crypto.getRandomValues(new Uint8Array(8)).toString('hex')
};

// 2. Serialize to JSON (canonical form: sorted keys, no spaces)
const canonical = JSON.stringify(body);

// 3. Compute HMAC-SHA256 using vault session key
const signature = HMAC_SHA256(canonical, vaultSessionKey);
body.signature = signature;

// 4. Send to native host
chrome.runtime.sendNativeMessage("com.nexxserve.nexxpass", body);
```

### Signature Validation (Server / NexxPass)

```rust
// In NexxPass native messaging handler
fn validate_message(raw_json: &str, vault_session_key: &[u8]) -> Result<Message> {
    let mut msg: Value = serde_json::from_str(raw_json)?;
    let signature = msg["signature"].as_str().ok_or("missing signature")?;
    
    // Remove signature from body, re-serialize, validate HMAC
    msg.get_mut("signature").map(|v| *v = Value::Null);
    let canonical = msg.to_string();
    
    let expected = HMAC_SHA256(&canonical, vault_session_key);
    if !constant_time_eq(signature.as_bytes(), expected.as_bytes()) {
        return Err("Invalid signature");
    }
    
    // Check timestamp (5-minute window)
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_millis() as i64;
    let msg_time = msg["timestamp"].as_i64().ok_or("missing timestamp")?;
    if (now - msg_time).abs() > 5 * 60 * 1000 {
        return Err("Message timestamp expired");
    }
    
    Ok(serde_json::from_value(msg)?)
}
```

## Actions (BR-01 through BR-09)

### 1. `ping` — Health Check (No Auth Required)
Used to detect if NexxPass is running and accessible.

**Request**:
```json
{
  "version": "1.0",
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "action": "ping",
  "params": {},
  "timestamp": 1694529600000,
  "nonce": "a1b2c3d4e5f6g7h8",
  "signature": ""
}
```

**Response**:
```json
{
  "version": "1.0",
  "id": "550e8400-e29b-41d4-a716-446655440000",
  "success": true,
  "data": {
    "version": "1.0.0",
    "vaultStatus": "locked" | "unlocked",
    "apiVersion": "1"
  },
  "timestamp": 1694529600001
}
```

---

### 2. `unlockVault` — Unlock Vault (BR-04 / BR-12)

Requests NexxPass to unlock the vault. Triggers a biometric/password prompt in the main app.

**Request**:
```json
{
  "action": "unlockVault",
  "params": {
    "reason": "autofill_request"
  }
}
```

**Response (Success)**:
```json
{
  "success": true,
  "data": {
    "unlocked": true,
    "sessionKey": "base64-encoded-session-key"
  }
}
```

**Response (User Denied)**:
```json
{
  "success": false,
  "error": {
    "code": "USER_CANCELLED",
    "message": "User cancelled the unlock prompt"
  }
}
```

**Response (Already Unlocked)**:
```json
{
  "success": true,
  "data": {
    "unlocked": true,
    "sessionKey": null
  }
}
```

---

### 3. `getVaultStatus` — Check Lock Status (BR-12)

Query the current lock/unlock status without triggering a prompt.

**Request**:
```json
{
  "action": "getVaultStatus",
  "params": {}
}
```

**Response**:
```json
{
  "success": true,
  "data": {
    "status": "unlocked" | "locked",
    "hasActiveSession": true | false
  }
}
```

---

### 4. `searchCredentials` — Find Credentials (BR-03, BR-07)

Search vault by domain or query string. Requires vault to be unlocked.

**Request**:
```json
{
  "action": "searchCredentials",
  "params": {
    "domain": "github.com",
    "query": null,
    "limit": 10
  }
}
```

**Response (Success)**:
```json
{
  "success": true,
  "data": {
    "credentials": [
      {
        "id": "uuid-1",
        "title": "GitHub (personal)",
        "domain": "github.com",
        "username": "alice",
        "password": "(encrypted)",
        "totp": null,
        "favorite": true
      },
      {
        "id": "uuid-2",
        "title": "GitHub (work)",
        "domain": "github.com",
        "username": "alice@company.com",
        "password": "(encrypted)",
        "totp": null,
        "favorite": false
      }
    ]
  }
}
```

**Response (Vault Locked)**:
```json
{
  "success": false,
  "error": {
    "code": "VAULT_LOCKED",
    "message": "Vault must be unlocked first"
  }
}
```

**Response (Invalid Domain)**:
```json
{
  "success": true,
  "data": {
    "credentials": []
  }
}
```

---

### 5. `fillCredential` — Decrypt & Return Credential (BR-04)

Get full credential details (including password) for autofill. Requires explicit user approval.

**Request**:
```json
{
  "action": "fillCredential",
  "params": {
    "credentialId": "uuid-1",
    "domain": "github.com"
  }
}
```

**Response**:
```json
{
  "success": true,
  "data": {
    "id": "uuid-1",
    "title": "GitHub (personal)",
    "username": "alice",
    "password": "p@ssw0rd123",
    "totp": "otpauth://totp/GitHub:alice?secret=...",
    "passwordUpdatedAt": 1694529600000
  }
}
```

**Response (Domain Mismatch - Security Warning)**:
```json
{
  "success": false,
  "error": {
    "code": "DOMAIN_MISMATCH",
    "message": "Credential domain 'github.com' doesn't match request domain 'example.com'",
    "severity": "warning",
    "storedDomain": "github.com",
    "requestedDomain": "example.com"
  }
}
```

---

### 6. `saveCredential` — Save New/Updated Credential (BR-05)

Save a new credential or update an existing one.

**Request (New)**:
```json
{
  "action": "saveCredential",
  "params": {
    "title": "My Bank",
    "domain": "mybank.com",
    "username": "alice@example.com",
    "password": "newPassword123",
    "totp": null,
    "notes": "Personal checking account"
  }
}
```

**Request (Update)**:
```json
{
  "action": "saveCredential",
  "params": {
    "credentialId": "uuid-1",
    "password": "updatedPassword456"
  }
}
```

**Response**:
```json
{
  "success": true,
  "data": {
    "credentialId": "uuid-1",
    "saved": true,
    "isNew": false,
    "timestamp": 1694529600000
  }
}
```

---

### 7. `generatePassword` — Request Password Generation (BR-06)

Generate a password using NexxPass rules.

**Request**:
```json
{
  "action": "generatePassword",
  "params": {
    "length": 16,
    "useUppercase": true,
    "useLowercase": true,
    "useNumbers": true,
    "useSymbols": true,
    "excludeAmbiguous": false
  }
}
```

**Response**:
```json
{
  "success": true,
  "data": {
    "password": "Tr0pX$mK9pL2qNw8",
    "strength": "strong"
  }
}
```

---

### 8. `getVaultMetadata` — List All Credentials (BR-07)

Get lightweight metadata for all credentials (no passwords).

**Request**:
```json
{
  "action": "getVaultMetadata",
  "params": {
    "includeArchived": false
  }
}
```

**Response**:
```json
{
  "success": true,
  "data": {
    "credentials": [
      {
        "id": "uuid-1",
        "title": "GitHub (personal)",
        "domain": "github.com",
        "username": "alice",
        "favorite": true,
        "updatedAt": 1694529600000
      }
    ],
    "count": 1
  }
}
```

---

### 9. `passkey` — Passkey Operations (BR-09, Phase 2)

Placeholder for passkey registration/authentication.

**Request (Get Passkey for Domain)**:
```json
{
  "action": "passkey",
  "params": {
    "operation": "get",
    "domain": "example.com"
  }
}
```

**Response**:
```json
{
  "success": true,
  "data": {
    "passkeyId": "uuid-1",
    "publicKey": "base64-encoded",
    "rpId": "example.com"
  }
}
```

---

## Error Codes

| Code | HTTP | Meaning | Action |
|------|------|---------|--------|
| `OK` | 200 | Success | Proceed |
| `VAULT_LOCKED` | 401 | Vault is locked | Prompt unlock |
| `INVALID_SIGNATURE` | 403 | HMAC validation failed | Retry or restart |
| `MESSAGE_EXPIRED` | 408 | Timestamp outside 5-min window | Resend with current time |
| `NEXXPASS_NOT_RUNNING` | 503 | App not listening on native messaging | Show error UI |
| `DOMAIN_MISMATCH` | 422 | Phishing detected (domain mismatch) | Warn user |
| `INVALID_DOMAIN` | 400 | Malformed domain | Fix request |
| `CREDENTIAL_NOT_FOUND` | 404 | Credential ID doesn't exist | Retry search |
| `USER_CANCELLED` | 409 | User denied unlock prompt | Silent, don't retry |
| `SESSION_EXPIRED` | 401 | Session key expired | Request new unlock |

---

## Native Host Configuration

### macOS (`~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json`)
```json
{
  "name": "com.nexxserve.nexxpass",
  "description": "NexxPass native messaging host",
  "path": "/Applications/NexxPass.app/Contents/MacOS/nexxpass_native_host",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://[extension-id]/",
    "moz-extension://[extension-id]/"
  ]
}
```

### Linux (`~/.config/google-chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json`)
```json
{
  "name": "com.nexxserve.nexxpass",
  "description": "NexxPass native messaging host",
  "path": "/usr/bin/nexxpass-native-host",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://[extension-id]/",
    "moz-extension://[extension-id]/"
  ]
}
```

### Windows (`%LOCALAPPDATA%\Google\Chrome\User Data\NativeMessagingHosts\com.nexxserve.nexxpass.json`)
```json
{
  "name": "com.nexxserve.nexxpass",
  "description": "NexxPass native messaging host",
  "path": "C:\\Program Files\\NexxPass\\nexxpass_native_host.exe",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://[extension-id]/",
    "moz-extension://[extension-id]/"
  ]
}
```

---

## Implementation Notes

1. **Session Management**: Vault should remain unlocked for 15 minutes after successful unlock. Extension tracks this.
2. **Clipboard Security**: Passwords are never persisted in extension storage. Always kept in-memory.
3. **Replay Attack Prevention**: Nonce + timestamp combination. Each nonce is used exactly once.
4. **Graceful Degradation**: If NexxPass is not running, extension shows "Vault not accessible" instead of crashing.
5. **Audit Logging**: NexxPass logs all native messaging requests for security audit trail.

