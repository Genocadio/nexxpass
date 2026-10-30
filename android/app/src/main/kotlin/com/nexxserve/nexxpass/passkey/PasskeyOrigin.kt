package com.nexxserve.nexxpass.passkey

import android.content.Context
import android.content.pm.Signature
import android.util.Base64
import androidx.credentials.provider.CallingAppInfo
import java.security.MessageDigest

/**
 * Computes the WebAuthn `origin` that goes into `clientDataJSON`.
 *
 * The Rust core builds clientDataJSON from this string and never derives an
 * origin itself — origin validation is a Kotlin responsibility (see the
 * contract comment in `rust/src/api/core.rs`).
 *
 * A privileged browser origin is accepted only when the caller can be
 * validated against Google's bundled privileged-app signing-certificate list.
 * A privileged caller's claimed origin is not itself proof of trust.
 *
 * For an **unprivileged** normal Android app, there is no web origin. The
 *    origin is `android:apk-key-hash:<base64url-nopad(sha256(signingCert))>`,
 *    the format the WebAuthn spec defines for Android apps. The Relying Party
 *    validates this against the app's published Digital Asset Links — the
 *    provider does not fetch assetlinks.json itself (that would require the
 *    INTERNET permission; RP-side validation is the trust anchor).
 *
 * Failure to load or validate a privileged origin is fail-closed. It must not
 * be converted to an APK origin because the caller is claiming a web origin.
 */
object PasskeyOrigin {

    /** WebAuthn Android origin prefix for an unprivileged app. */
    private const val APK_KEY_HASH_PREFIX = "android:apk-key-hash:"
    // Release signing fingerprints for selected browsers from Google's published list.
    private const val PRIVILEGED_APPS_ALLOWLIST_ASSET = "fido2_privileged_google.json"

    /**
     * Returns the origin string for [callingApp], or null when the signing
     * certificate cannot be read (in which case the caller must refuse the
     * request rather than mint a credential with an unverifiable origin).
     */
    fun compute(callingApp: CallingAppInfo, context: Context): String? {
        if (callingApp.isOriginPopulated()) {
            return try {
                val allowlist = context.assets.open(PRIVILEGED_APPS_ALLOWLIST_ASSET)
                    .bufferedReader()
                    .use { it.readText() }
                callingApp.getOrigin(allowlist)
                    ?.takeIf { it.isNotEmpty() }
                    ?.let(::normalizeOrigin)
            } catch (_: Exception) {
                null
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

}
