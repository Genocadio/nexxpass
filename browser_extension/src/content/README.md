# Content script

Runs in every page and frame. `manifest.json` loads the files in this order. They share one
`FormDetector` instance: `core.js` defines the class, and each feature file adds its methods with
`nexxpassMixin(class … { … })`. A method defined in two files throws at load time.

| File | What it does |
|---|---|
| `webauthn-hook.js` | Runs in the page's own world and relays WebAuthn calls to `passkeys.js` |
| `field-eligibility.js` | Pure rules: username, login password and OTP fields |
| `signup-detect.js` | Pure rules: new-password fields (sign-up, reset, change) and the generator |
| `field-overrides.js` | Pure rules: remembering fields the user chose by hand on a site |
| `suggest-filter.js` | Pure rules: narrowing the suggestion list as the person types (never sent anywhere) |
| `core.js` | `FormDetector`: state, `start`/`destroy`, messaging, DOM helpers, coalesced rescans |
| `trusted-ui.js` | The closed shadow root, real-click checks and the clickjacking guard |
| `detection.js` | Scans the page for login, new-password, 2FA, card and identity fields |
| `overlay.js` | The NexxPass icon in detected fields |
| `menu.js` | The autofill menu, the generated-password row and keyboard navigation |
| `fill.js` | Fills a picked entry with typing-like events |
| `capture.js` | Reads a submitted form and decides when to offer saving it |
| `save-banner.js` | The save/update prompt (http warning, More: never-save list or block the site) and 2FA setup keys |
| `passkeys.js` | Passkey create and sign-in prompts |
| `inline-menu.js` | Opens the menu from a click, ↓ or typing in the field and narrows it as you type; trigger and card / address settings; quiet when there's nothing to offer |
| `manual.js` | Manual fallback: right-click menu, keyboard shortcut, fields chosen per site |
| `main.js` | Starts the detector |

Rules that hold across files:

- NexxPass UI goes through `_mountGuarded` (menus, banners) or `_uiRoot()` (icons), never the page's DOM.
- NexxPass controls take clicks through `_onTrustedClick`, never `addEventListener('click')`.
- Values go into page fields through `_setInputValue`.
- Constants stay in the file that uses them. Files share only what `core.js` puts on `globalThis`.

Tests: `npm test` (unit) and `npm run test:e2e` (headless Chrome, see `test/e2e/`).
