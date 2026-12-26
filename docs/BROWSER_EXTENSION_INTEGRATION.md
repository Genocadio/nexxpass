# Browser Extension

How the NexxPass browser extension works, how it talks to the desktop app,
and how to develop, test and package it. This is the single reference for
the extension; `browser_extension/README.md` only points here.

## Components

| Piece | Where | Role |
|---|---|---|
| Extension (MV3) | `browser_extension/` | Content scripts detect fields and show suggestions, the save banner and the inline menu; the background worker owns the native connection; popup and options pages |
| Content modules | `browser_extension/src/content/` | One module per concern (detection, fill, menu, save banner, passkeys, …); map in `src/content/README.md` |
| Native host | `macos/NativeMessagingHost/nexxpass_native_host.swift`, built by `macos/build_native_host.sh` | Started by the browser; checks the caller, relays to the app |
| App side | `macos/Runner/BrowserExtensionManager.swift` → `lib/services/browser_extension_bridge.dart` (handlers in `lib/services/browser_extension/`) | Socket server in the app; the Dart bridge authenticates and answers requests |
| Settings | `lib/features/settings/screens/browser_extension_settings_screen.dart` | Support mode, connected browsers, setup guide |

Supported browsers: Chrome, Edge, Brave, Chromium, Vivaldi (Chromium
manifest) and Firefox 142+. macOS signing details:
`docs/macos-no-devlicense.md`.

## Transport

1. The browser starts `nexxpass_native_host` and speaks native messaging:
   each message is a 4-byte little-endian length followed by UTF-8 JSON, at
   most 1 MiB either way.
2. The host identifies its parent browser. Known browsers are pinned by
   bundle ID and Apple Team ID; any other browser is shown to the user with
   its name, bundle ID and Team ID and pinned on approval (trust on first
   use), per browser.
3. The host forwards the request over a Unix socket to the running app
   (`~/Library/Containers/com.nexxserve.nexxpass/Data/.nxp.sock`, falling
   back to `~/.nxp.sock`). If the app is not running it starts it in
   menu-bar mode and waits for the socket.
4. The app adds the caller's browser key (`_callerBrowser`) and hands the
   request to `BrowserExtensionBridge.handleRequest`. Each browser has its
   own session: keys and seen nonces.

## Session

```
ping            → {status: ready, vaultStatus: locked|unlocked}     (public)
handshake       → ephemeral channel key                              (public)
unlockVault     → session key for signing                            (public)
…any other action, signed, params encrypted
lockVault                                                            (public)
```

- **Handshake**: the extension sends a raw 32-byte X25519 public key
  (`clientPublicKey`). The app answers with its own (`serverPublicKey`) and a
  16-byte `hkdfSalt`; both sides derive an AES-256-GCM key with HKDF-SHA256
  (info `nexxpass-ipc-v2`), cipher id `X25519-HKDF-SHA256-AES256GCM`. The
  extension keeps its keys non-extractable in Web Crypto
  (`src/lib/native-messaging.js`). A new handshake replaces the key.
- **Unlock**: if the vault is locked the app tries Touch ID first, then shows
  its own unlock prompt (window or menu bar). On success it issues a random
  session key for that browser, returned over the encrypted channel.
- **Locking the vault** clears every browser's session key and seen nonces;
  channel keys survive so the next unlock can still be encrypted.

## Request format

```json
{
  "version": "1.0",
  "id": "uuid",
  "action": "searchCredentials",
  "timestamp": 1735000000000,
  "nonce": "random",
  "encryptedParams": {"iv": "…", "ct": "…", "tag": "…"},
  "signature": "hex HMAC-SHA256"
}
```

- **Signature**: HMAC-SHA256 with the session key over the canonical JSON of
  the request without `signature`. Required for every non-public action
  (and for `generatePassword` once a session exists).
- **Freshness**: `timestamp` must be within 5 minutes; a `nonce` already
  seen in the session is refused.
- **Encryption**: `encryptedParams` is AES-GCM under the channel key with AAD
  `id|action|timestamp|nonce`. When a request is encrypted, its successful
  answer is too: `encryptedData` with AAD `id|action`. A request may instead
  carry plaintext `params`; the extension encrypts whenever it has a channel.
- **Response**: `{version, id, success, data | encryptedData, error:
  {code, message}, timestamp}`.

## Actions

| Action | Params | Notes |
|---|---|---|
| `ping` | — | Public. App and vault state |
| `handshake` | `clientPublicKey` | Public. Channel key (above) |
| `getVaultStatus` | — | Public |
| `unlockVault` | `masterPassword` (optional, encrypted) | Public. Touch ID / app prompt first |
| `lockVault` | — | Public |
| `searchCredentials` | `domain`, `query`, `formKind`, `limit` | Suggestions for a page; no secrets |
| `fillCredential` | `credentialId`, `domain`, `unboundDomain` | Returns the secret for one record; domain-checked; `SITE_BLOCKED` on a blocked site |
| `getTotpCode` | `credentialId` | Current code |
| `saveCredential` | `recordType`, `title`, `url`, `domain`, `username`, `password`, `totp`/`totpSecret`, `existingId`, identity and card fields, `customFields` | Create or update a login, identity or card |
| `blockSite` | `domain` | Adds the site to the app's blocklist (no saving or filling there). The background sends the tab's own site and refuses the request from the popup |
| `generatePassword` | `length`, `useUppercase`, `useLowercase`, `useNumbers`, `useSymbols`, `excludeAmbiguous` | |
| `getVaultMetadata` | `includeArchived` | Counts and folders, no secrets |
| `discoverPasskeys` | `rpId`, `origin`, `includeParentDomains` | |
| `registerPasskey` | `origin`, `requestJson` | WebAuthn create, run by the Rust core |
| `authenticatePasskey` | `credentialId`, `origin`, `requestJson` | WebAuthn get |

## Errors

From the app: `VAULT_LOCKED`, `INVALID_PARAMS`, `SITE_BLOCKED`,
`CAPTURE_BLOCKED`, `MISSING_SIGNATURE`,
`INVALID_SIGNATURE`, `INVALID_NONCE`, `REPLAY_DETECTED`,
`HANDSHAKE_REQUIRED` (channel key missing or decryption failed: redo the
handshake), `UNKNOWN_ACTION`, `INTERNAL_ERROR`.

From the host and the app's gatekeeping: `INVALID_JSON`, `APP_NOT_RUNNING`,
`APP_NOT_READY`, `EXTENSION_DISABLED` (support is off), `APPROVAL_REQUIRED`
(this browser is not approved yet), `BROWSER_NOT_ALLOWED`,
`EXTENSION_REVOKED`.

## Desktop settings

Settings → Browser Extension:

- **Support mode**: *Off* (no extension may connect), *Ask each time* (a new
  browser asks first) or *Allow all*.
- **Connected browsers** with details, and **Revoke access** per browser.
- **Setup guide** and troubleshooting. The app writes the host manifest into
  each browser's `NativeMessagingHosts/` folder (sandbox exceptions in
  `macos/Runner/*.entitlements`).

## Development

```bash
cd browser_extension
npm ci                 # dev tooling only (TypeScript, web-ext)
npm test               # unit tests
npm run typecheck      # JSDoc type check
npm run test:e2e       # content-script end-to-end checks
npm run dev            # web-ext run
```

Load it unpacked:

- **Chrome / Edge / Brave**: `chrome://extensions` → Developer mode → Load
  unpacked → `browser_extension/`. Background logs: *Inspect views →
  service worker*.
- **Firefox (142+)**: `about:debugging#/runtime/this-firefox` → Load
  Temporary Add-on → `browser_extension/manifest.json`.

The development manifest declares both `background.service_worker`
(Chromium) and `background.scripts` (Firefox); keep both. The desktop app
must be running for anything that needs the vault.

## Packaging

`npm run pack:all` (`build_packages.sh`) writes store packages to
`browser_extension/dist/` with a manifest per store:

- **Chromium**: `service_worker` only, no `gecko` block, no unpacked `key`,
  no Firefox-only theme icons.
- **Firefox (AMO)**: `background.scripts` and the gecko ID
  (`nexxpass@nexxserve.com`), no Chrome public key.

## Icons

The source is the app's white mark, `assets/images/logo_white.png`; never
redraw it or swap in a generic lock.

- Toolbar and popup: the white mark on a solid black circle, transparent
  outside, at 16, 32, 48 and 128 px (`assets/icons/icon-{size}.png`).
- Fields: `assets/icons/logo-white.png`, an exact copy of the app logo; the
  only image the manifest exposes to web pages.
- Regenerate with Python and Pillow, from the project root:
  `python3 browser_extension/assets/icons/create_lock_icons.py`. Reload the
  extension and refresh open pages afterwards.

## Blocked sites and plain-http pages

The app's blocklist (Settings › Security › Blocked sites and apps) keeps
NexxPass out of a site and its subdomains: `searchCredentials` returns
nothing, `fillCredential` answers `SITE_BLOCKED`, and `saveCredential`
answers `CAPTURE_BLOCKED`. The save banner marks a plain-http page off this
machine with a warning line, and its **More** control offers two choices:
*Don't offer to save on this site* (this browser only, `nxpNeverSaveDomains`
in `chrome.storage.local`, covering subdomains) and *Block NexxPass on this
site* (`blockSite`, the app's blocklist). The options page lists the first
kind under **No save prompts** and points to the app for the second. An https
login on an http page is filled only after a second click.

A passkey request whose `pubKeyCredParams` lacks ES256 (-7) goes straight to
the browser's own authenticator (`webauthn-hook.js`): NexxPass creates ES256
keys only.

