# NexxPass Threat Model

**Scope:** DexxPass vault data confidentiality, integrity, and availability on
Android. This is a living document; it grows with each task.

A **fully compromised operating system** (kernel root, debugger attach, memory
dump with root) cannot be completely defended against by any user-space app.
NexxPass mitigates (see below) but does not claim protection against a root
adversary while the vault is unlocked in memory.

## Threat Vectors & Defenses

| Threat | Risk / Impact | Implemented Defenses & Mitigations | Remaining Limitations |
|---|---|---|---|
| **Stolen Device (Locked)** | Attacker extracts the SQLite vault file from device storage and tries to decrypt offline. | Vault encrypted with XChaCha20-Poly1305. DEK protected by Argon2id KDF (64 MiB RAM, 3 iterations, 4 lanes) stored in the header. No plaintext secrets on disk. Auto-lock clears the in-memory DEK on background. | A weak/shared master password can still be brute-forced offline; a strong, unique master password is required. |
| **Stolen Vault / Database (offline copy)** | Attacker obtains a copy of `nexxpass.vault.db` (backup, ADB, cloud, physical extraction). | The database is an opaque encrypted container. Header, manifest, and records are authenticated; tampering or partial extraction fails decryption/integrity checks. | Metadata leak: magic, KDF params, salt, nonces, ciphertext sizes, record UUIDs, `updated_at`, and `manifest_version` are visible to a holder of the file. Mitigation designed in vault-format.md §7 / vault-architecture-design.md §6; not yet implemented. |
| **Offline Password Guessing** | Attacker runs Argon2id guesses against the wrapped DEK. | Argon2id memory-hard parameters (64 MiB, t=3) raise per-guess cost; per-vault random salt prevents rainbow tables; AAD binds params so downgrade attacks fail authentication. | Brute-force cost is only as strong as the entropy of the chosen master password. Guessing speed depends on attacker hardware; recommend 20+ chars / diceware. |
| **Malicious Application (other apps / shared clipboard)** | A background app monitors the shared clipboard or overlays the screen. | FLAG_SECURE blocks overlays in the screenshot path and app-switcher previews; clipboard copies marked `EXTRA_IS_SENSITIVE` (Android 13+) and auto-cleared after 10–120 s; Flutter layer holds no keys (Rust owns all secrets). | During the small window before auto-clear, a granted app can still observe the shared clipboard. Android rate-limits background clipboard reads but cannot fully prevent them. |
| **Tampered Database** | Attacker modifies ciphertext, flips bits, swaps or deletes records, rolls back a copy. | Full AEAD authentication; per-record AAD binds `blake3(header)`, the canonical UUID string, and the record version; encrypted manifest cross-checks every record's version + BLAKE3 ciphertext hash. Any tamper fails unlock or per-record decrypt. | None detected; tampering is cryptographically detectable. Record-level "you were served an older valid snapshot" (rollback of the whole DB) is detectable via manifest version watch. |
| **Screen Scraping / App Switcher** | Shoulder surfing or screenshot-recording apps capture content. | `FLAG_SECURE` on the window (default ON, toggleable). | Physical observation (cameras/human eyes) and a compromised OS cannot be prevented. |
| **Clipboard Exposure** | Clipboard leak of a copied password or username. | Auto-clear timer (minimum 10 s) that clears only when the clipboard still holds NexxPass's value; sensitive clip marking on Android 13+; re-copy cancels the prior timer. | Clipboard is a shared, OS-managed resource; an app already holding access can read before the timer fires. |
| **Memory Extraction (Runtime)** | Attacker dumps process memory while unlocked. | Rust `Zeroizing` scrubs derived keys on drop; DEK lives only in the Rust core; vault locks on background; Dart avoids long-lived plaintext password Strings. | While unlocked, the DEK must reside in RAM; a root-level memory dump can recover it. Acceptable, standard for password managers. |
| **Logging / Debug** | Secrets leak into logs, analytics, or crash reports. | No password/vault-content logging; debug logs limited to non-sensitive error-type metadata; no analytics SDK; no crash-reporting of vault content. | Human error in future code — enforced by review rules (AGENTS/AGENTS2 security rules). |
| **Backup Exfiltration** | adb backup or cloud backup carries the vault DB (possibly in plaintext) off-device. | `android:allowBackup="false"` and `data-extraction-rules` exclude app-internal storage. | Rooted devices can copy internal storage directly regardless of flags. |
| **Sync-Server Compromise** | A future sync service stores or is breached for vault data. | **Sync is not implemented yet.** The vault is an encrypted/authenticated container, so a sync backend would only ever handle ciphertext keyed by a server-side or derived key, never plaintext records. Guidance: end-to-end encryption with client-held keys; server never sees DEK. | Not applicable yet; to be designed with a vault secret / E2EE protocol review before implementation. |
| **Browser / Autofill Threats** | Future browser-fill or Android autofill could feed credentials to the wrong frame or be scraped by a malicious IME/accessibility service. | **Not implemented yet.** When autofill/browser integration is added it must use platform credential APIs, restrict to verified origins, and classify every filled field as sensitive. | Accessibility Services / malicious IMEs can read fields a user types; mitigations limited (warn, avoid autofilling into unfamiliar fields, consider not filling in browsers with broad access). |
| **Compromised OS / Root Malware** | Kernel keylogger, debugger, overlay, memory dump, framework tampering. | Out of scope for the application layer: no user-space app can fully defend against a hostile OS. NexxPass minimizes residual exposure (auto-lock, short clipboard window, no key material at rest). | A fully compromised OS is outside the achievable security boundary. |

## Design Assumptions & Non-Goals

- The threat model assumes the **master password is strong and unique**.
- It assumes Android's app sandbox (per-app storage, SELinux, verified apps)
  is trusted; the Android Keystore will protect a device-bound slot in the
  v2 design (see vault-architecture-design.md §3).
- No claim of immunity to physical-access forensic extraction of the *unlocked*
  memory; vault data at rest is the hardened boundary.
- NexxPass is not yet security-audited.