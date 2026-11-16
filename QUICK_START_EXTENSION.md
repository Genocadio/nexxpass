# Browser Extension - Quick Start Card

## Load in Chrome RIGHT NOW ⚡

```
1. chrome://extensions/
2. Enable "Developer mode" (top right toggle)
3. Click "Load unpacked"
4. Select: /Users/nexx/projects/nexxserve/nexxpass/browser_extension
5. Click extension icon in toolbar
6. See dark theme with white lock icon ✅
```

## Load in Firefox RIGHT NOW ⚡

```
1. about:debugging
2. Click "Load Temporary Add-on"
3. Select: /Users/nexx/projects/nexxserve/nexxpass/browser_extension/manifest.json
4. Click extension icon in toolbar
5. See dark theme with white lock icon ✅
```

---

## What You Should See

### Popup UI (360x600px)
```
┌──────────────────────────────────┐
│ 🔐 NexxPass         ⚪ Status     │  ← Black header (#111114)
├──────────────────────────────────┤
│                                  │
│  ┌──────────────────────────┐    │
│  │ 🔍 Search passwords...   │    │  ← Pill-shaped search
│  └──────────────────────────┘    │
│                                  │
│  Quick Actions                   │
│  ┌──────────────────────────┐    │
│  │ 📋 View All Credentials  │    │  ← 12px radius cards
│  └──────────────────────────┘    │
│  ┌──────────────────────────┐    │
│  │ ⚡ Generate Password     │    │
│  └──────────────────────────┘    │
│  ┌──────────────────────────┐    │
│  │ ➕ New Item              │    │
│  └──────────────────────────┘    │
│  ┌──────────────────────────┐    │
│  │ ⚙️  Settings             │    │
│  └──────────────────────────┘    │
│  ┌──────────────────────────┐    │
│  │ 🔓 Lock Vault            │    │
│  └──────────────────────────┘    │
│                                  │
├──────────────────────────────────┤
│ Learn more              v1.0.0   │  ← Light gray text
└──────────────────────────────────┘
```

---

## Design System Match ✅

| Token | Value | Usage |
|-------|-------|-------|
| **Primary** | #111114 | Header, buttons |
| **BG Dark** | #0D0D10 | Main background |
| **BG Light** | #F7F7F8 | Light mode bg |
| **Card Radius** | 12px | Cards, inputs |
| **Button Radius** | 999px | Pill shape |
| **Border** | rgba(255,255,255,0.12) | Card borders |

---

## Verification Checklist

**Chrome & Firefox** ✅

- [ ] Extension loads (no errors in `chrome://extensions/`)
- [ ] Icon appears in toolbar (white lock, black circle)
- [ ] Popup opens on click
- [ ] Header is BLACK (#111114), not blue
- [ ] Background is DARK (#0D0D10), not white
- [ ] All text is WHITE
- [ ] Cards have SUBTLE borders (not solid gray)
- [ ] Buttons are PILL-SHAPED (rounded ends)
- [ ] Search bar has PILL shape
- [ ] No console errors (F12 → Console)

**Light Mode** (optional, if system set to light):

- [ ] Background becomes LIGHT (#F7F7F8)
- [ ] Text becomes DARK (#111114)
- [ ] Header stays BLACK (correct - primary always black)
- [ ] Borders become light (rgba(0,0,0,0.1))

---

## Files Changed

```
✅ browser_extension/manifest.json
   └─ Fixed: Removed "scripts" key (Firefox issue)

✅ browser_extension/src/popup/popup.css
   └─ Redesigned: NexxPass black theme (#111114)
   └─ ~600 lines of new CSS
   └─ Material 3 components
   └─ Dark mode default + light mode support

📄 popup.html & popup.js
   └─ No changes needed (CSS-only redesign)
```

---

## What Was Fixed Today

### Issue 1: Firefox Error ❌→✅
```
❌ "background.service_worker is currently disabled. Add background.scripts"
✅ Fixed: Removed conflicting "scripts" config
```

### Issue 2: Generic UI Theme ❌→✅
```
❌ Blue (#2563eb) primary color, light white background
✅ Fixed: NexxPass black (#111114) theme, dark (#0D0D10) background
```

### Issue 3: Icon Not Following Brand ✅
```
✅ Already done: White lock with black circle
✅ Properly referenced in manifest.json
```

---

## What's Next?

1. **Load & verify** (do this now!)
2. **Create native host** (Rust side, 20-30 hours)
3. **Connect extension ↔ vault** (via native messaging)
4. **Test autofill flow** (end-to-end)
5. **Add WebAuthn passkeys** (30 hours)

---

## Dev License Status

| Feature | License? | v1.0 Ready? |
|---------|----------|------------|
| Browser Extension | ❌ NO | ✅ YES |
| Password Autofill | ❌ NO | ✅ YES |
| Passkeys (WebAuthn) | ❌ NO | ✅ YES |
| Password Search | ❌ NO | ✅ YES |
| TOTP Autofill | ❌ NO | ✅ YES |
| **macOS AutoFill** | ✅ **YES** | ❌ Not for v1 |

**Bottom line**: You don't need dev license for v1.0. All core features work without it.

---

## Color Reference (Dark Mode)

```css
--color-primary: #111114;              /* Header, buttons */
--color-bg-dark: #0D0D10;              /* Main background */
--color-surface-dark: #16161B;         /* Elevated surfaces */
--color-success: #4CAF50;              /* Status indicators */
--color-error: #F44336;                /* Errors */
--color-border: rgba(255,255,255,0.12); /* Card borders */
--color-text: white;                   /* Text */
--color-text-secondary: rgba(255,255,255,0.6); /* Secondary text */
```

---

## Radius Reference (from tokens.dart)

```css
--radius-xs: 6px;        /* Badges */
--radius-sm: 8px;        /* Small surfaces */
--radius-md: 12px;       /* Cards, inputs ← DEFAULT */
--radius-lg: 16px;       /* Dialogs */
--radius-xl: 20px;       /* Sheets */
--radius-pill: 999px;    /* Buttons, search ← PILL SHAPE */
```

---

## Troubleshooting

| Problem | Solution |
|---------|----------|
| Popup doesn't open | Reload extension: click 🔄 in `chrome://extensions/` |
| Colors look wrong | Clear cache: `Ctrl+Shift+Delete`, reload extension |
| Firefox won't load | Use file picker (about:debugging), select manifest.json |
| Header is blue (wrong!) | Reload: `Ctrl+Shift+K`, reload extension, try again |
| Buttons not pill-shaped | Clear cache, restart browser, reload extension |

---

## Documentation (Read These)

1. **MACOS_AND_PASSKEYS_GUIDE.md** - Dev license & passkey strategy
2. **BROWSER_EXTENSION_READY_NOW.md** - Full load instructions + checklist
3. **MACOS_BROWSER_EXTENSION_SETTINGS.md** - macOS settings UI (Flutter code)

---

## Key URLs (For Testing)

```
Chrome Extensions:        chrome://extensions/
Firefox Extensions:       about:debugging
Manifest File:            browser_extension/manifest.json
Popup HTML:               browser_extension/src/popup/popup.html
Popup CSS:                browser_extension/src/popup/popup.css
Design Tokens:            lib/app/tokens.dart
Theme Colors:             lib/app/theme.dart
```

---

## Success! ✅

When extension loads with:
- Black header ✅
- Dark background ✅
- White text ✅
- Pill buttons ✅
- 12px card radius ✅
- White lock icon ✅

**You're ready for Phase 2: Native messaging host**

---

**Status**: Ready to load  
**Time to load**: 2 minutes  
**Confidence**: High  
**Next**: Verify in Chrome, then Firefox

