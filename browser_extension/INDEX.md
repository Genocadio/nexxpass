# NexxPass Browser Extension - Documentation Index

Welcome! This is your guide to understanding, using, and extending the NexxPass browser extension.

## 🚀 Start Here

1. **First time?** → [`QUICKSTART.md`](QUICKSTART.md) (5 minutes)
2. **Want to load it now?** → [`QUICKSTART.md`](QUICKSTART.md#1-load-in-chrome-easiest)
3. **Need to implement server?** → [`../docs/BROWSER_EXTENSION_INTEGRATION.md`](../docs/BROWSER_EXTENSION_INTEGRATION.md)

## 📚 Complete Documentation Map

### Getting Started
| Document | Purpose | Audience | Time |
|----------|---------|----------|------|
| [QUICKSTART.md](QUICKSTART.md) | Get running in 5 min | Everyone | 5 min |
| [README.md](README.md) | Complete user guide | Users & devs | 20 min |
| [IMPLEMENTATION_SUMMARY.md](IMPLEMENTATION_SUMMARY.md) | What's done & next | Project managers | 10 min |
| [BROWSER_EXTENSION_STATUS.md](../BROWSER_EXTENSION_STATUS.md) | Phase 1 completion status | Stakeholders | 10 min |

### Technical Deep Dives
| Document | Purpose | Audience | Time |
|----------|---------|----------|------|
| [NATIVE_MESSAGING_PROTOCOL.md](NATIVE_MESSAGING_PROTOCOL.md) | Message API spec | Backend devs | 30 min |
| [../docs/BROWSER_EXTENSION_INTEGRATION.md](../docs/BROWSER_EXTENSION_INTEGRATION.md) | How to implement server | Rust devs | 45 min |
| [BUILD.md](BUILD.md) | Build & deploy guide | DevOps / Release | 20 min |

### Testing & Quality
| Document | Purpose | Audience | Time |
|----------|---------|----------|------|
| [TESTING.md](TESTING.md) | Test suite & procedures | QA & devs | 60 min |
| [CHECKLIST.md](CHECKLIST.md) | Implementation checklist | Team leads | 10 min |

### Planning
| Document | Purpose | Audience | Time |
|----------|---------|----------|------|
| [ROADMAP.md](ROADMAP.md) | Phase 2-4 features | Product / Team | 25 min |

---

## 🗂️ Code Structure

```
src/
├── lib/
│   └── native-messaging.js      ⭐ Core client library
│                                (420 lines, handles HMAC auth)
│
├── background/
│   └── background.js             ⭐ Service worker
│                                (350 lines, message routing)
│
├── content/
│   └── content.js                ⭐ Content script
│                                (280 lines, form detection)
│
└── popup/
    ├── popup.html                (UI markup)
    ├── popup.css                 (Styles)
    └── popup.js                  (Controller logic)

manifest.json                      (MV3 configuration)
```

**⭐ = Critical for understanding the flow**

## 🔄 Message Flow

```
1. User visits website with login form
   ↓
2. Content script detects form → shows 🔐 button
   ↓
3. User clicks button or extension icon
   ↓
4. Popup displays vault status
   ↓
5. User selects credential
   ↓
6. Background script → Native messaging client → NexxPass native host
   ↓
7. Native host validates signature → calls Rust core → returns credential
   ↓
8. Content script fills form
   ↓
9. User submits form ✓
```

## 📖 How to Navigate

### "I want to..."

**...load the extension now**
→ [QUICKSTART.md](QUICKSTART.md)

**...understand how it works**
→ [README.md](README.md) → Architecture section

**...implement the native host**
→ [../docs/BROWSER_EXTENSION_INTEGRATION.md](../docs/BROWSER_EXTENSION_INTEGRATION.md)

**...understand the message format**
→ [NATIVE_MESSAGING_PROTOCOL.md](NATIVE_MESSAGING_PROTOCOL.md)

**...modify the extension code**
→ [README.md](README.md) → Development section

**...run the test suite**
→ [TESTING.md](TESTING.md)

**...see the roadmap**
→ [ROADMAP.md](ROADMAP.md)

**...build for Chrome Web Store**
→ [BUILD.md](BUILD.md)

**...debug an issue**
→ [TESTING.md](TESTING.md) → Troubleshooting

**...know the status**
→ [IMPLEMENTATION_SUMMARY.md](IMPLEMENTATION_SUMMARY.md)

---

## 🎯 Quick Reference

### Core Concepts

| Term | Definition | File |
|------|-----------|------|
| **Native Messaging** | IPC between browser & desktop app | NATIVE_MESSAGING_PROTOCOL.md |
| **HMAC-SHA256** | Signature scheme for auth | NATIVE_MESSAGING_PROTOCOL.md |
| **Session Key** | Secret derived from vault unlock | native-messaging.js |
| **Nonce** | Random value in each request | NATIVE_MESSAGING_PROTOCOL.md |
| **Domain Matching** | Logic to prevent phishing | README.md |
| **Form Detection** | Identifying username/password fields | content.js |
| **Autofill** | Filling forms with credentials | content.js + popup.js |

### File Purposes

| File | Purpose | Lines |
|------|---------|-------|
| manifest.json | MV3 configuration | 68 |
| native-messaging.js | HMAC auth + message handling | 420 |
| background.js | Orchestration & state management | 350 |
| content.js | Form detection & DOM interaction | 280 |
| popup.html | UI markup | 150 |
| popup.css | Styles | 280 |
| popup.js | UI controller | 320 |

### Key Functions

| Function | File | Purpose |
|----------|------|---------|
| `send()` | native-messaging.js | Send signed message |
| `_signMessage()` | native-messaging.js | Compute HMAC-SHA256 |
| `scanForForms()` | content.js | Detect login forms |
| `_fillFormWithCredential()` | content.js | Fill form fields |
| `_handleMessage()` | background.js | Route messages |
| `_showAutofillMenu()` | content.js | Show credentials |

---

## 🔒 Security Checklist

Before deploying, verify:
- [ ] Signatures validated correctly
- [ ] Nonce used only once
- [ ] Timestamps within 5-min window
- [ ] Passwords not logged
- [ ] Passwords not cached
- [ ] Session expires after 15 min
- [ ] Domain mismatches warned
- [ ] Content Security Policy set

See [TESTING.md](TESTING.md) for full security tests.

---

## 📊 Stats

- **Total Lines of Code**: 3,900+
- **Extension Code**: 1,800 lines
- **Documentation**: 2,100 lines
- **Features Implemented**: 7 core features
- **Platforms Supported**: Chrome 90+, Firefox 88+
- **Test Cases**: 50+
- **Security Features**: HMAC-SHA256, replay protection, domain matching

---

## 🚀 Development Path

```
Day 1: Load extension (QUICKSTART.md)
Day 2: Understand protocol (NATIVE_MESSAGING_PROTOCOL.md)
Day 3-4: Implement native host (BROWSER_EXTENSION_INTEGRATION.md)
Day 5-6: Integration testing (TESTING.md)
Day 7: Security hardening
Day 8: Release preparation (BUILD.md)
```

---

## ❓ FAQ

**Q: Can I load it right now?**  
A: Yes! See QUICKSTART.md. It'll show "NexxPass Not Available" until native host is running.

**Q: What needs implementation?**  
A: The native messaging host (Rust backend). See BROWSER_EXTENSION_INTEGRATION.md.

**Q: How long to build native host?**  
A: ~1-2 weeks (120 hours) including testing. Skeleton provided.

**Q: Which files should I modify?**  
A: None for Phase 1. See README.md Development section for Phase 2+.

**Q: Is it production-ready?**  
A: Extension code is. Native host needs implementation & testing.

**Q: How do I test?**  
A: See TESTING.md with 50+ test cases.

---

## 📞 Support Resources

| Question | Answer Location |
|----------|-----------------|
| How do I load it? | QUICKSTART.md |
| How does it work? | README.md |
| What's the API? | NATIVE_MESSAGING_PROTOCOL.md |
| How do I implement server? | ../docs/BROWSER_EXTENSION_INTEGRATION.md |
| What should I test? | TESTING.md |
| How do I deploy? | BUILD.md |
| What's next? | ROADMAP.md |
| Is it done? | IMPLEMENTATION_SUMMARY.md |

---

## 🗓️ Timeline

```
Nov 2024: ✅ Phase 1 (Architecture + Code)
Dec 2024: Phase 2 (Native Host + Integration)
Jan 2025: Phase 3 (Advanced Features)
Feb 2025: Phase 4 (Polish + Release)
```

---

## 🎓 Learning Order

1. **Understand the flow**: Read README.md Architecture
2. **See the code**: Look at src/ files (start with native-messaging.js)
3. **Learn the protocol**: Read NATIVE_MESSAGING_PROTOCOL.md
4. **Implement server**: Follow BROWSER_EXTENSION_INTEGRATION.md
5. **Test everything**: Use TESTING.md checklist
6. **Deploy**: Follow BUILD.md

---

**Welcome to NexxPass Browser Extension development!** 🚀

Start with [QUICKSTART.md](QUICKSTART.md) and let's go!

---

*Last Updated: November 10, 2024*  
*Phase 1 Status: 100% Complete ✅*  
*Next Phase: Native Host Implementation*
