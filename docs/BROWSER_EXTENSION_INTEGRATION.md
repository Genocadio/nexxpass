# Browser Extension Integration Guide

How the NexxPass browser extension talks to the desktop app, and how to load
it during development.

## Current implementation

- **Native host**: `nexxpass_native_host`, written in Swift
  (`macos/NativeMessagingHost/nexxpass_native_host.swift`), built by
  `macos/build_native_host.sh` into `NexxPass.app/Contents/MacOS/` with no
  entitlements. The app writes the host manifest into each browser's
  `NativeMessagingHosts/` folder.
- **Caller check**: the host identifies the parent browser. Known browsers are
  pinned by bundle ID and Apple Team ID; any other browser is shown to the
  user and pinned on approval (trust on first use). Pairing state is kept per
  browser.
- **Channel**: the extension (`browser_extension/src/lib/native-messaging.js`)
  opens an ephemeral X25519 ECDH + HKDF-SHA256 + AES-256-GCM channel per
  session; its keys are non-extractable Web Crypto keys. Requests are also
  HMAC-SHA256 signed.
- **Relay**: the host forwards each request to the running app over an
  authenticated Unix domain socket and starts the app in menu-bar mode if it
  is not running.
- macOS signing and entitlement details: `docs/macos-no-devlicense.md`.

## Development

```bash
cd browser_extension
npm ci                 # dev tooling only (TypeScript for the type check, web-ext)
npm test               # unit tests
npm run typecheck      # JSDoc type check
npm run test:e2e       # content-script end-to-end checks
npm run build          # Chromium package; build-firefox for Firefox
```

Load it unpacked:

- **Chrome / Edge / Brave**: `chrome://extensions` → Developer mode → Load
  unpacked → the `browser_extension/` folder.
- **Firefox (142 or newer)**: `about:debugging#/runtime/this-firefox` → Load
  Temporary Add-on → `browser_extension/manifest.json`.

The manifest declares both `background.service_worker` (used by Chromium) and
`background.scripts` (used by Firefox, which ignores the service worker key);
keep both. The desktop app must be running for anything that needs the vault.

## Original design notes

The sections below are the original integration plan. The HMAC request format
still applies; the plan for a Rust host and the checklist predate the Swift
host and the encrypted channel described above.

## Overview

The browser extension communicates with the NexxPass desktop app through the Chrome/Firefox **native messaging API**. This requires:

1. **Extension Side** (completed): Sends signed JSON messages via `chrome.runtime.sendNativeMessage()`
2. **Native Host Side** (implemented in Swift, see above): Listens on stdin, validates the caller, relays to the app

## Integration Checklist

- [ ] Implement native messaging host binary
- [ ] Register native host with operating system (macOS/Linux/Windows)
- [ ] Validate HMAC signatures from extension
- [ ] Relay requests to Rust core FFI
- [ ] Implement session key management
- [ ] Test with browser extension

## Implementation Steps

### 1. Create Native Messaging Host (Rust)

The native host should be a standalone binary that:
- Reads JSON from stdin (one message per line)
- Validates HMAC-SHA256 signatures
- Calls Rust core functions via FFI
- Writes JSON responses to stdout

**Location**: `rust/src/bin/nexxpass_native_host.rs`

```rust
// Skeleton implementation
use serde_json::{json, Value};
use std::io::{self, BufRead, BufReader, Write};

fn main() {
    let stdin = io::stdin();
    let reader = BufReader::new(stdin);

    for line in reader.lines() {
        if let Ok(line) = line {
            // Parse JSON
            if let Ok(request) = serde_json::from_str::<Value>(&line) {
                // Validate signature
                let response = handle_request(&request);
                
                // Write response
                if let Ok(response_json) = serde_json::to_string(&response) {
                    let _ = writeln!(io::stdout(), "{}", response_json);
                }
            }
        }
    }
}

fn handle_request(request: &Value) -> Value {
    let action = request["action"].as_str().unwrap_or("");
    
    match action {
        "ping" => json!({ "success": true, "data": { "version": "1.0.0" } }),
        "getVaultStatus" => handle_get_vault_status(request),
        "searchCredentials" => handle_search_credentials(request),
        "fillCredential" => handle_fill_credential(request),
        "generatePassword" => handle_generate_password(request),
        _ => json!({ "success": false, "error": { "code": "UNKNOWN_ACTION" } })
    }
}

fn handle_get_vault_status(request: &Value) -> Value {
    // Check if vault is locked/unlocked
    // Call Rust core if needed
    json!({
        "success": true,
        "data": {
            "status": "unlocked",
            "hasActiveSession": true
        }
    })
}

fn handle_search_credentials(request: &Value) -> Value {
    let domain = request["params"]["domain"].as_str().unwrap_or("");
    
    // Call Rust core: vault::api::search_by_domain(domain)
    // Return matching credentials
    json!({
        "success": true,
        "data": {
            "credentials": []
        }
    })
}

fn handle_fill_credential(request: &Value) -> Value {
    let cred_id = request["params"]["credentialId"].as_str().unwrap_or("");
    let domain = request["params"]["domain"].as_str().unwrap_or("");
    
    // Call Rust core: vault::api::get_credential(cred_id)
    // Validate domain matches
    // Return decrypted credential
    json!({
        "success": true,
        "data": {
            "username": "user",
            "password": "pass"
        }
    })
}

fn handle_generate_password(request: &Value) -> Value {
    // Call Rust core: generator::generate(options)
    json!({
        "success": true,
        "data": {
            "password": "GeneratedPassword123!"
        }
    })
}
```

### 2. Signature Validation

The extension sends HMAC-SHA256 signed messages. The native host must validate:

```rust
use hmac::{Hmac, Mac};
use sha2::Sha256;
use std::str;

type HmacSha256 = Hmac<Sha256>;

fn validate_signature(message: &Value, session_key: &[u8]) -> Result<(), String> {
    // Get and remove signature
    let mut msg = message.clone();
    let provided_sig = msg["signature"]
        .as_str()
        .ok_or("Missing signature")?
        .to_string();
    
    // Serialize message (canonical JSON: sorted keys, no spaces)
    let canonical = serde_json::to_string(&msg)?;
    
    // Compute expected signature
    let mut mac = HmacSha256::new_from_slice(session_key)
        .map_err(|_| "Invalid key")?;
    mac.update(canonical.as_bytes());
    let expected_sig = hex::encode(mac.finalize().into_bytes());
    
    // Constant-time comparison
    if constant_time_eq(provided_sig.as_bytes(), expected_sig.as_bytes()) {
        Ok(())
    } else {
        Err("Signature mismatch".to_string())
    }
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut result = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        result |= x ^ y;
    }
    result == 0
}
```

### 3. Platform-Specific Registration

#### macOS

Create native host registration file at:
```
~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json
```

Or for Firefox:
```
~/Library/Application Support/Firefox/Profiles/[PROFILE]/native-messaging-hosts/com.nexxserve.nexxpass.json
```

Content:
```json
{
  "name": "com.nexxserve.nexxpass",
  "description": "NexxPass native messaging host",
  "path": "/Applications/NexxPass.app/Contents/MacOS/nexxpass_native_host",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://YOUR_EXTENSION_ID/",
    "moz-extension://YOUR_EXTENSION_ID/"
  ]
}
```

**In build process**: Add post-install hook to register the native host:
```bash
# build.sh or similar
mkdir -p "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
cp browser_extension/native-host-config.json \
   "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json"
```

#### Linux

```
~/.config/google-chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json
~/.config/google-chrome/NativeMessagingHosts/com.nexxserve.nexxpass.json (Firefox)
```

#### Windows

```
%LOCALAPPDATA%\Google\Chrome\User Data\NativeMessagingHosts\com.nexxserve.nexxpass.json
%APPDATA%\Mozilla\Firefox\Profiles\[PROFILE]\native-messaging-hosts\com.nexxserve.nexxpass.json
```

### 4. Integration with Existing Flutter App

The native host runs as a **separate process** listening on stdin/stdout. It should:

1. **Share vault state** with the main app (vault locked/unlocked)
2. **Call Rust core** via the same FFI bindings Flutter uses
3. **Not require** Flutter to be running (can run independently)

Option A: **Shared vault state via file/socket**
```rust
// Native host reads vault state from a socket/IPC channel
// Same as Flutter app
let vault = VaultManager::get_shared_instance();
```

Option B: **Separate vault instances**
```rust
// Each process has its own vault instance
// Trade-off: simpler, but vault state can diverge
```

**Recommendation**: Use shared vault state. See architecture for IPC approach.

### 5. Testing

```bash
# Build native host
cargo build --bin nexxpass_native_host --release

# Test with a simple JSON request
echo '{"version":"1.0","id":"test","action":"ping","params":{},"timestamp":1694529600000,"nonce":"abc","signature":""}' | \
  ./target/release/nexxpass_native_host

# Expected output:
# {"version":"1.0","id":"test","success":true,"data":{"version":"1.0.0"},...}
```

### 6. Error Handling

The native host should handle:
- **Malformed JSON**: Return error response
- **Invalid signatures**: Reject request, log security event
- **Vault locked**: Return `VAULT_LOCKED` error
- **Credential not found**: Return `CREDENTIAL_NOT_FOUND`
- **Timeouts**: Respond with error if taking too long

See `NATIVE_MESSAGING_PROTOCOL.md` for error codes.

### 7. Security Best Practices

1. **Validate all inputs**: Don't assume JSON is well-formed
2. **Constant-time comparison**: Use for signature validation (prevent timing attacks)
3. **Rate limiting**: Limit requests per second from extension
4. **Audit logging**: Log all credential access via native messaging
5. **Session management**: Vault remains unlocked for 15 minutes, then auto-locks
6. **No caching**: Don't cache passwords in the native host process

## Integration Timeline

**Week 1**: Implement basic native host + signature validation
**Week 2**: Integrate with Rust core, test with extension
**Week 3**: Platform registration (macOS/Linux/Windows), hardening

## Related Files

- `browser_extension/NATIVE_MESSAGING_PROTOCOL.md` - Message spec
- `browser_extension/src/lib/native-messaging.js` - Extension client
- `rust/src/api/core.rs` - Rust FFI interface
- `docs/architecture.md` - System architecture

## Next Steps

1. Review `NATIVE_MESSAGING_PROTOCOL.md` in detail
2. Start with skeleton implementation in `rust/src/bin/nexxpass_native_host.rs`
3. Test message flow without FFI first
4. Integrate with Rust core FFI
5. Platform registration and testing

