# NexxPass Website & Application Identity Registry + Media Specification

## 1. Purpose & Core Architecture Principles

Credential sync (`NexxPassSync`) is designed to remain lean, fast, and strictly zero-knowledge. Coupling icons or website metadata to credential records causes sync bloat, unnecessary version churn, and key-hierarchy entanglement. Conversely, having clients directly fetch favicons from third-party websites or Google `s2/favicons` leaks the user's IP address and full list of accounts to external servers.

This specification defines **NexxPass Media** as an **independent Website & Application Identity Registry with an integrated MinIO-backed media distribution system**, governed by six strict principles:

1. **Zero Media Coupling in Vault Records**: Credential records in `nexxpass.vault.db` store **no** image bytes, **no** `icon_media_id`, and **no** media sync metadata. Vault records remain 100% pure credentials; toggling "Show Icons" never mutates records, bumps versions, or touches the sync outbox.
2. **Zero Cryptographic Coupling to `syncKey`**: Media never derives keys from `syncKey` or vault master secrets, and never flows through `NexxPassSync`.
3. **Zero Client → Web Requests**: Mobile and desktop clients **never** directly contact arbitrary third-party websites or Google `s2/favicons`.
4. **Globally Shared Public Registry (MinIO-Backed)**: Public website/app identities, brand metadata, and sanitized icons are globally shared and cached in MinIO — never duplicated per user.
5. **Account Unlinkability**: Public registry and icon fetches carry **no** `account_id`, `device_id`, auth headers, or cookies, and run on a separate origin with IP logging disabled.
6. **Presentation vs. Autofill Security Boundary**: Registry-provided domain/app associations are strictly for **UI presentation and branding** unless independently verified for security-sensitive autofill (e.g., Android Digital Asset Links, Apple Associated Domains, WebAuthn RP ID rules, or explicit user confirmation).

---

## 2. System Responsibilities

| Responsibility | Owner |
|---|---|
| Password & passkey storage | **Vault** (`nexxpass.vault.db`) |
| Credential & attachment synchronization | **NexxPassSync** (unchanged, zero media dependency) |
| Website identification & normalization | **Identity Registry** (`SiteIdentity`) |
| Application identification (Android/iOS/macOS) | **Identity Registry** |
| Website & application icons | **Local MediaStore** + **Media Service (MinIO)** |
| Brand metadata & website capabilities | **Identity Registry** |
| Public icon & metadata distribution | **Standalone Media Service** (`media.nexxserve.com`) + **MinIO** |
| Private / intranet / custom / APK icons | **Local MediaStore** (or optional independent media service, never `NexxPassSync`) |

---

## 3. High-Level Architecture (MinIO-Backed)

```mermaid
flowchart TD
    subgraph Client ["NexxPass Client (Android / macOS / iOS / Linux / Windows)"]
        Vault["Vault DB (Credentials Only)<br/>No icon_media_id, no image bytes"]
        Resolver["SiteKey / AppIdentity Resolver<br/>Derives site_key from URL / androidapp:// / rp_id"]
        MediaStore["Local MediaStore<br/>(Separate SQLite + Disk Cache outside vault manifest)"]
        Bundled["Bundled Offline Registry Pack<br/>(Top sites/apps + icons, 0 network)"]
        NativeOS["Local OS / APK Extractor<br/>(Android PackageManager / macOS .app)"]
        Ext["Browser Extension<br/>(In-tab favicon & metadata capture)"]
    end

    subgraph MediaService ["Standalone Identity Registry & Media Service<br/>(e.g. media.nexxserve.com — Unauthenticated, Stateless)"]
        PublicAPI["Public Registry & Icon API<br/>(No auth headers, no IP logs)"]
        Fetcher["SSRF-Hardened Fetcher<br/>& Image Sanitizer (128x128 WebP)"]
    end

    subgraph MinIO ["MinIO Object Storage (Self-Hosted S3)"]
        PublicBucket["Bucket: nexxpass-public-media<br/>registry/v1/{prefix}/{site_key}.json<br/>icons/v1/{prefix}/{media_id}.webp<br/>icons/v1/{prefix}/{site_key}.404"]
    end

    subgraph SyncServer ["NexxPassSync (Completely Independent)"]
        CredSync["Credential & Attachment Sync<br/>(Zero knowledge of Media Service or MinIO)"]
    end

    Vault -. "Syncs credentials only" .-> CredSync
    Vault --> |"Existing URL / app / rp_id"| Resolver
    Resolver --> |"Lookup SiteIdentity"| MediaStore
    MediaStore --> |"Tier 1: Local Cache Hit"| Resolver
    MediaStore --> |"Tier 2: Offline Pack"| Bundled
    MediaStore --> |"Tier 2: Local App Icon"| NativeOS
    Ext --> |"Tier 3: Local IPC Handoff"| MediaStore
    MediaStore --> |"Tier 4: Anonymous Fetch<br/>(public site_key, icons ON)"| PublicAPI
    PublicAPI --> |"Cache hit / write-through"| PublicBucket
    PublicAPI --> |"Cache miss"| Fetcher
    Fetcher --> |"Sanitized WebP"| PublicBucket
```

---

## 4. Data Model: Website & Application Identity Registry

### 4.1 Independent `SiteIdentity` Model (Owned by `MediaStore`, NOT the Vault)
A credential containing `https://github.com/login`, `androidapp://com.github.android`, or a passkey with `rp_id = "github.com"` resolves dynamically at read time to `site_key = "github.com"`. The credential itself stores nothing about media.

```json
{
  "site_key": "github.com",
  "website_identities": [
    "github.com",
    "www.github.com",
    "gist.github.com"
  ],
  "app_identities": {
    "android": ["com.github.android"],
    "ios": ["com.github.stormcrow"],
    "macos": []
  },
  "brand": {
    "display_name": "GitHub",
    "accent_color": "#24292F",
    "icon_media_id": "sha256:9f86d081884c7d659a2feaa0c55ad015"
  },
  "capabilities": {
    "change_password_url": "https://github.com/settings/security",
    "mfa_setup_url": "https://github.com/settings/two_factor_authentication/intro",
    "passkey_supported": true
  },
  "updated_at": "2026-11-22T00:00:00Z"
}
```

> **Security Invariant (Presentation vs. Autofill)**:
> `website_identities` and `app_identities` in `SiteIdentity` are **presentation associations** (for icon lookup, display naming, and visual grouping). Security-sensitive credential autofill **must** continue to enforce platform/cryptographic verification (exact origin / eTLD+1 rules, Android Digital Asset Links, Apple Associated Domains, WebAuthn RP ID rules, or explicit user confirmation). A registry entry can never authorize cross-domain autofill on its own.

### 4.2 Local `MediaStore` Schema (Separate from `nexxpass.vault.db`)
Stored in `<app_support>/media_store/registry.db` + `<app_support>/media_store/blobs/` (completely outside the vault database and its tamper-evident manifest):

| Table | Columns | Purpose |
|---|---|---|
| `site_identities` | `site_key` (PK), `display_name`, `accent_color`, `icon_media_id`, `website_identities_json`, `app_identities_json`, `capabilities_json`, `source` (`bundled` \| `registry` \| `os_apk` \| `extension` \| `custom`), `updated_at`, `expires_at` | Deduplicated per-website/app identity & metadata shared across all logins for that site |
| `identity_aliases` | `alias_key` (PK, e.g. `android:com.github.android` or `host:gist.github.com`), `site_key` (FK) | Fast O(1) lookup from any hostname or mobile/desktop app package to its canonical `site_key` |
| `media_blobs` | `media_id` (PK), `mime_type`, `width`, `height`, `sha256`, `local_path`, `source`, `last_accessed_at` | Content-addressed icon binaries on disk (LRU eviction for cache hygiene) |
| `fetch_negative_cache` | `site_key` (PK), `retry_after` | Negative cache so unreachable/intranet domains aren't retried repeatedly |

---

## 5. MinIO Storage Layout & Policies

MinIO acts as the globally shared, S3-compatible storage backend for the standalone Media Service:

### 5.1 Public Bucket: `nexxpass-public-media`
- **Access policy**: Private inside MinIO (served only through the standalone Media Service or read-only CDN/Nginx cache; never direct public write).
- **Key layout**:
  - `registry/v1/{sha256_prefix_2}/{site_key}.json` — Curated or dynamically populated `SiteIdentity` JSON.
  - `icons/v1/{sha256_prefix_2}/{media_id}.webp` — Content-addressed, sanitized `128×128` WebP icon (shared globally across all sites/aliases pointing to the same `media_id`).
  - `icons/v1/{sha256_prefix_2}/{site_key}.404` — Zero-byte negative cache marker (TTL 7 days via MinIO ILM lifecycle rule) to prevent repeated upstream fetches.
  - `packs/v1/top-sites-latest.tar.zst` — Optional periodic snapshot bundle for client offline warm-up.
- **Lifecycle (ILM)**:
  - Expire `.404` negative markers after **7 days**.
  - Optional background refresh of dynamically fetched icons after **30–90 days** via `ETag` / `Last-Modified`.
- **IAM**: Dedicated least-privilege service account scoped exclusively to `nexxpass-public-media/*` (`s3:GetObject`, `s3:PutObject`, `s3:HeadObject`). Zero shared credentials with `NexxPassSync`.

### 5.2 Private / Custom / Intranet / APK Icons
Public icons and curated registry metadata are **globally shared** and do not require per-user encryption or duplication.

For **private/custom/intranet/APK assets**:
- **Default (Phases 1–3)**: Stored **locally on the device** inside `MediaStore` (`source = os_apk | extension | custom`). Zero server storage, zero sync traffic.
- **Optional Future Cross-Device Custom Media (Phase 4, if ever needed)**: Handled by a completely independent media bucket/service with its own separate device authorization and independent keys — **never** reusing `syncKey`, master password derivation, or `NexxPassSync`.

---

## 6. Four-Tier Client Resolution Pipeline

When the UI renders a credential **and** `showIcons == true`:

1. **Tier 1 — Local `MediaStore` (`0ms`, offline)**
   - Resolve `site_key` (via `identity_aliases` or canonical domain/app extraction).
   - If `site_identities[site_key]` and its `media_blobs[icon_media_id]` exist locally, render immediately.
2. **Tier 2 — Zero-Network Local Sources (`<10ms`, offline)**
   - **Bundled Offline Registry Pack**: Top 500–1,000 popular websites/apps + sanitized WebP icons (~1–2 MB) shipped inside the app bundle. Most common entries resolve with **zero network calls ever**.
   - **Native OS / APK Extraction**:
     - **Android**: For `androidapp://<package>` entries, extract the installed app icon via `PackageManager.getApplicationIcon(packageName)`, downscale to `128×128` WebP, and store in local `MediaStore` (`source = os_apk`).
     - **macOS**: Extract installed `.app` icons when matched locally.
3. **Tier 3 — Browser Extension In-Tab Capture (0 extra web requests)**
   - When the user is already visiting a site in Zen/Firefox/Chrome/Brave, the extension extracts the active tab's favicon (rendered onto an offscreen canvas to `128×128` PNG/WebP — stripping scripts/SVG) and basic page metadata (`title`, `theme-color`), and hands it off over authenticated Native Messaging IPC to the desktop app's `MediaStore`.
   - Zero extra HTTP requests to the site, and works automatically for **private intranets, localhost, and behind-login portals**.
4. **Tier 4 — Standalone Media Service Fetch (Lazy, Anonymous, Public Domains Only)**
   - Only if `showIcons == true`, the domain passes strict public-domain filtering, and Tiers 1–3 missed:
   - Client sends an **unauthenticated** request to `media.nexxserve.com`.
   - Media Service checks MinIO `nexxpass-public-media`; on miss, runs the SSRF-hardened fetcher + image sanitizer, caches the result in MinIO, and returns the sanitized WebP icon / `SiteIdentity` JSON.

---

## 7. Security & Privacy Hardening

| Threat | Mitigation |
|---|---|
| **Correlating domains to vault accounts** | **Zero authentication** on public registry/icon endpoints: clients send no `account_id`, no `device_id`, no cookies, and no custom user-agents. Reverse proxy/service disables IP access logging. |
| **Target website tracking user IP** | Only the standalone Media Service fetches upstream icons (and caches them in MinIO for 30+ days); target websites never see client IPs. |
| **Leaking private/intranet domains** | Clients **strictly filter** before Tier 4: never query `localhost`, IP literals (`10.x`, `192.168.x`, `172.16-31.x`, `127.x`, `::1`), single-label hostnames, `.local`, `.internal`, `.lan`, `.corp`, `.home`, or non-public TLDs. |
| **SSRF against server / MinIO internal network** | Media Service resolves DNS first, rejects all private/loopback/link-local/multicast/cloud-metadata (`169.254.169.254`) and internal MinIO IPs on **every** redirect hop, caps redirects to 3, enforces 5s timeout and 512 KiB max download. |
| **Malicious icons (SVG XSS, polyglots, decompression bombs)** | Server **never** stores or serves raw downloaded bytes. It decodes with a memory-safe Rust image decoder (`image` crate) under strict dimension caps (max `2048×2048` input), strips all EXIF/metadata, and re-encodes to clean `128×128` WebP. Raw SVGs are rejected or rasterized in an isolated sandbox. |
| **Traffic analysis (bulk burst on vault open)** | Clients lazy-fetch only visible/requested items (concurrency cap 2–3 with jitter), never dumping all vault domains at startup. |
| **Registry-poisoned autofill** | Presentation-only invariant: registry aliases never bypass platform/origin autofill verification. |

---

## 8. API Surface (Standalone Public Media & Registry Service)

All endpoints are **unauthenticated**, stateless, and backed by MinIO `nexxpass-public-media`:

- **`GET /v1/site/{site_key}`**
  - Returns `SiteIdentity` JSON (with `Cache-Control: public, max-age=604800`, `ETag`).
- **`GET /v1/app/{platform}/{app_id}`** (e.g. `/v1/app/android/com.github.android`)
  - Resolves a mobile/desktop app identifier to its canonical `SiteIdentity` JSON.
- **`GET /v1/icon/{site_key}`** *(or `GET /v1/media/{media_id}`)*
  - Query params: `?size=128&format=webp` (defaults: `128`, `webp`).
  - Flow: Check MinIO `nexxpass-public-media` → on hit, stream with `Cache-Control: public, max-age=604800`, `ETag`, `X-Content-Type-Options: nosniff` → on miss, SSRF-safe fetch + transcode to `128×128` WebP + store in MinIO → return `200 OK` (or write `.404` marker and return `404 Not Found`).

---

## 9. Phased Implementation Roadmap

### Phase 1 — Local `MediaStore` & Eliminate Direct Web Calls
- Create an independent `MediaStore` (`lib/services/media/media_store.dart`) with its own local SQLite/disk cache outside `nexxpass.vault.db`.
- Replace direct Google `s2/favicons` calls in `lib/services/favicon_cache.dart` with the 4-tier resolver.
- Add strict private/intranet domain filtering and ship a **Bundled Offline Registry Pack** (top sites/apps + WebP icons).

### Phase 2 — Standalone Identity Registry & Media Service + MinIO
- Build `NexxPassMedia` (lightweight Rust/Axum service) connected to MinIO `nexxpass-public-media` on its own domain/origin with zero IP logging, SSRF-hardened DNS/IP validation, bounded fetcher, `image`-crate WebP sanitizer, and MinIO ILM lifecycle rules.
- Connect clients' Tier 4 anonymous resolver to `media.nexxserve.com`.

### Phase 3 — Native OS / APK & Browser Extension Capture
- **Android**: Extract installed app icons via `PackageManager` into local `MediaStore`.
- **Browser Extension**: Capture in-tab canvas-sanitized favicon + page brand metadata and pass to desktop `MediaStore` over Native Messaging IPC.

### Phase 4 — Rich Registry Intelligence (Zero Vault Coupling)
- Populate curated `SiteIdentity` metadata in MinIO (`display_name`, `accent_color`, `capabilities.change_password_url`, `mfa_setup_url`, `passkey_supported`, presentation-only `website_identities` / `app_identities`).
- Surface actionable links in Security Monitor (one-click "Change Password" / "Enable Passkey") using the registry without ever modifying credential records.
