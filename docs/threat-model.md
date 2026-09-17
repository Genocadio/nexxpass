# NexxPass Threat Model

## Threat Vectors & Defenses

| Threat | Risk / Impact | Implemented Defenses & Mitigations | Remaining Limitations |
|---|---|---|---|
| **Stolen Device (Locked)** | Attacker extracts SQLite database from device flash. | Database encrypted with XChaCha20-Poly1305. Master key derived with Argon2id (64 MiB RAM, 3 iterations). Offline brute-force attack is computationally expensive. | Weak user master passwords remain vulnerable to dictionary attacks. |
| **Tampered Database** | Attacker modifies ciphertext, flips bits, or deletes records. | Authenticated Encryption (Poly1305 tags) + Encrypted Manifest. Modifying header, records, or deleting rows triggers immediate integrity error and prevents decryption. | None; tampering is cryptographically detectable. |
| **Screen Scraping / App Switcher** | Malicious app or shoulder surfing captures screen. | `FLAG_SECURE` prevents OS window snapshots and blocks screenshotting apps. | Physical cameras / human eyes. |
| **Backup Exfiltration** | Attacker initiates adb backup or extracts cloud backup. | `allowBackup="false"` and `data_extraction_rules.xml` exclude all database, root, and file storage. | Rooted devices with physical access can read private storage directly. |
| **Clipboard Snooping** | Third-party background apps monitor clipboard. | `ClipboardService` auto-clears sensitive data after configurable timeout (10–120s). | Any app monitoring clipboard during the active window can read contents prior to clear. |
| **Memory Extraction (Runtime)** | Attacker dumps process memory of unlocked app. | Rust `Zeroizing` scrubs `KEK` immediately after derivation. `DEK` is wiped on lock or background timeout. | While unlocked, `DEK` must reside in RAM to perform cryptographic operations. |
| **Compromised OS / Root Malware** | Kernel exploit, debugger attachment, keylogger. | Out of Scope for application level. | A compromised OS cannot be fully defended against by user-space software. |
