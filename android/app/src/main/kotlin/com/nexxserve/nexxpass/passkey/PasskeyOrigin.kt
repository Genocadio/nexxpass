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
                    if (!origin.isNullOrEmpty()) return origin
                } catch (_: Exception) {
                    // Fall through to the apk-key-hash form.
                }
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
     * The app's current signing certificate. [CallingAppInfo] carries the full
     * signing history (for key rotation); the current signers are the ones in
     * force, and a WebAuthn origin is derived from the first of them.
     */
    private fun currentSigningCert(callingApp: CallingAppInfo): Signature? =
        callingApp.signingInfoCompat?.apkContentsSigners?.firstOrNull()
            ?: callingApp.signingInfo?.apkContentsSigners?.firstOrNull()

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
        val cert = currentSigningCert(callingApp) ?: return null
        val fingerprint = sha256(cert.toByteArray())
            .joinToString(":") { "%02X".format(it) }
        return JSONObject().apply {
            put("apps", JSONArray().apply {
                put(JSONObject().apply {
                    put("type", "android")
                    put("info", JSONObject().apply {
                        put("package_name", callingApp.packageName)
                        put("signatures", JSONArray().apply {
                            put(JSONObject().apply {
                                // "release" is the production build tag the
                                // library matches against a user build type.
                                put("build", "release")
                                put("cert_fingerprint_sha256", fingerprint)
                            })
                        })
                    })
                })
            })
        }.toString()
    }
}
