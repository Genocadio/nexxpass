# NexxPass browser extension

Manifest V3 extension for Chromium browsers and Firefox 142+: suggests and
fills logins, identities and cards, offers to save and update them, suggests
generated passwords on sign-up forms, and handles passkeys. It talks to the
NexxPass desktop app through a native messaging host.

```
manifest.json          development manifest (both background keys)
src/background/        native connection, message routing
src/content/           field detection, fill, menus, save banner, passkeys (see its README)
src/lib/               native messaging client, sender trust
src/popup/, options/   popup and options pages
_locales/              translations
test/                  unit tests and test/e2e
build_packages.sh      per-store packages into dist/
```

```bash
npm ci && npm test && npm run typecheck && npm run test:e2e
```

Protocol, security model, loading unpacked, packaging and icons:
[`docs/BROWSER_EXTENSION_INTEGRATION.md`](../docs/BROWSER_EXTENSION_INTEGRATION.md).
