package com.nexxserve.nexxpass.passkey

import android.content.pm.Signature
import android.util.Base64
import androidx.credentials.provider.CallingAppInfo
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

/**
 * Computes the WebAuthn `origin` that goes into `clientDataJSON`.
 *
 * The Rust core builds clientDataJSON from this string and never derives an
 * origin itself — origin validation is a Kotlin responsibility (see the
 * contract comment in `rust/src/api/core.rs`).
 *
 * Two cases:
 *
 *  - **Privileged** (a browser holding `CREDENTIAL_MANAGER_SET_ORIGIN`): the
 *    system has already verified the browser is a genuine, user-installed
 *    browser and stamps a real web origin onto [CallingAppInfo]. That
 *    permission is `signature|privileged`, so the system gate *is* the trust
 *    anchor — we do not re-validate against a bundled allowlist (which would
 *    need the INTERNET permission this local-only app deliberately withholds).
 *    The library only releases the origin when the package matches the
 *    allowlist handed to `getOrigin`, so we hand it a **self-referential**
 *    allowlist built from the caller's own package + signing cert: a match
 *    then only proves the value the system stamped belongs to the caller we
 *    just identified.
 *
 *  - **Unprivileged** (a normal Android app): there is no web origin. The
 *    origin is `android:apk-key-hash:<base64url-nopad(sha256(signingCert))>`,
 *    the format the WebAuthn spec defines for Android apps. The Relying Party
 *    validates this against the app's published Digital Asset Links — the
 *    provider does not fetch assetlinks.json itself (that would require the
 *    INTERNET permission; RP-side validation is the trust anchor).
 *
 * Any failure to read a privileged origin falls back to the apk-key-hash
 * form rather than aborting: a wrong-but-well-formed origin is rejected by
 * the RP, whereas an exception here would surface as an opaque provider error.
 */
object PasskeyOrigin {

    /** WebAuthn Android origin prefix for an unprivileged app. */
    private const val APK_KEY_HASH_PREFIX = "android:apk-key-hash:"

    /**
     * Returns the origin string for [callingApp], or null when the signing
     * certificate cannot be read (in which case the caller must refuse the
     * request rather than mint a credential with an unverifiable origin).
     */
    fun compute(callingApp: CallingAppInfo): String? {
        if (callingApp.isOriginPopulated()) {
            val selfAllowlist = selfAllowlist(callingApp)
            if (selfAllowlist != null) {
                try {
                    val origin = callingApp.getOrigin(selfAllowlist)
                    if (!origin.isNullOrEmpty()) return normalizeOrigin(origin)
                } catch (_: Exception) {
                    // Fall through to reflection fallback or apk-key-hash form.
                }
            }
            val reflectedOrigin = reflectPopulatedOrigin(callingApp)
            if (!reflectedOrigin.isNullOrEmpty()) {
                return normalizeOrigin(reflectedOrigin)
            }
        }

        val cert = currentSigningCert(callingApp) ?: return null
        val hash = sha256(cert.toByteArray())
        val encoded = Base64.encodeToString(
            hash,
            Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP
        )
        return APK_KEY_HASH_PREFIX + encoded
    }

    /**
     * Normalizes an HTTP(S) WebAuthn origin so `clientDataJSON.origin` never
     * carries the trailing `/` that Chromium's `CredManHelper` appends (e.g.
     * `"https://example.com/"` → `"https://example.com"`), nor a default port
     * (`:443` for `https`, `:80` for `http`), and has a lowercase scheme/host.
     * Non-HTTP origins (`android:apk-key-hash:…`) are returned trimmed as-is.
     */
    fun normalizeOrigin(raw: String): String {
        val trimmed = raw.trim()
        val schemeIdx = trimmed.indexOf("://")
        if (schemeIdx <= 0) return trimmed
        val scheme = trimmed.substring(0, schemeIdx).lowercase()
        if (scheme != "https" && scheme != "http") return trimmed
        var authority = trimmed.substring(schemeIdx + 3)
        val slashIdx = authority.indexOf('/')
        if (slashIdx >= 0) {
            authority = authority.substring(0, slashIdx)
        }
        authority = authority.trimEnd('/').lowercase()
        val defaultPortSuffix = if (scheme == "https") ":443" else ":80"
        if (authority.endsWith(defaultPortSuffix)) {
            authority = authority.removeSuffix(defaultPortSuffix)
        }
        return if (authority.isEmpty()) trimmed.trimEnd('/') else "$scheme://$authority"
    }

    /**
     * Fallback reader when [CallingAppInfo.isOriginPopulated] is true (which
     * the system only sets when the caller holds the signature|privileged
     * `CREDENTIAL_MANAGER_SET_ORIGIN` permission) but `getOrigin(allowlist)`
     * threw due to signing-history quirks.
     */
    private fun reflectPopulatedOrigin(callingApp: CallingAppInfo): String? {
        try {
            val field = CallingAppInfo::class.java.getDeclaredField("origin")
            field.isAccessible = true
            val v = field.get(callingApp) as? String
            if (!v.isNullOrEmpty()) return v
        } catch (_: Throwable) {}
        try {
            val method = CallingAppInfo::class.java.declaredMethods.firstOrNull {
                it.parameterCount == 0 && it.name.startsWith("getOrigin")
            }
            if (method != null) {
                method.isAccessible = true
                val v = method.invoke(callingApp) as? String
                if (!v.isNullOrEmpty()) return v
            }
        } catch (_: Throwable) {}
        return null
    }

    /**
     * The app's current signing certificate. [CallingAppInfo] carries the full
     * signing history (for key rotation); the current signers are the ones in
     * force, and a WebAuthn origin is derived from the first of them.
     */
    private fun currentSigningCert(callingApp: CallingAppInfo): Signature? =
        allSigningCerts(callingApp).firstOrNull()

    private fun allSigningCerts(callingApp: CallingAppInfo): List<Signature> {
        val out = LinkedHashSet<Signature>()
        callingApp.signingInfoCompat.apkContentsSigners.let { out.addAll(it) }
        callingApp.signingInfoCompat.signingCertificateHistory.let { out.addAll(it) }
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.P) {
            @Suppress("DEPRECATION")
            callingApp.signingInfo.apkContentsSigners?.let { out.addAll(it) }
            @Suppress("DEPRECATION")
            callingApp.signingInfo.signingCertificateHistory?.let { out.addAll(it) }
        }
        return out.toList()
    }

    private fun sha256(input: ByteArray): ByteArray =
        MessageDigest.getInstance("SHA-256").digest(input)

    /**
     * A one-entry privileged allowlist naming [callingApp] itself, in the
     * shape the library's `PrivilegedApp.extractPrivilegedApps` expects:
     * `{"apps":[{"type":"android","info":{"package_name":…,"signatures":[
     * {"build":"release","cert_fingerprint_sha256":"AA:BB:…"}]}}]}`.
     *
     * The fingerprint is colon-separated uppercase hex — deliberately a
     * different encoding than the base64url used for the apk-key-hash origin,
     * because the two serve different consumers.
     */
    private fun selfAllowlist(callingApp: CallingAppInfo): String? {
        val certs = allSigningCerts(callingApp)
        if (certs.isEmpty()) return null
        val signaturesArray = JSONArray()
        for (cert in certs) {
            val fingerprint = sha256(cert.toByteArray())
                .joinToString(":") { "%02X".format(it) }
            signaturesArray.put(JSONObject().apply {
                put("build", "release")
                put("cert_fingerprint_sha256", fingerprint)
            })
            signaturesArray.put(JSONObject().apply {
                put("build", "userdebug")
                put("cert_fingerprint_sha256", fingerprint)
            })
        }
        return JSONObject().apply {
            put("apps", JSONArray().apply {
                put(JSONObject().apply {
                    put("type", "android")
                    put("info", JSONObject().apply {
                        put("package_name", callingApp.packageName)
                        put("signatures", signaturesArray)
                    })
                })
            })
        }.toString()
    }
}
