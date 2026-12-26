package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.content.Intent
import android.net.Uri
import java.util.concurrent.ConcurrentHashMap

/**
 * Decides which package identifier, if any, should be handed to the record
 * matcher.
 *
 * ## The identity rule (Bitwarden's model)
 *
 * - **The request names a web domain → the domain is the whole identity.**
 *   The package that *delivered* the page — a browser, a WebView host, an
 *   in-app tab — says nothing about which site's credential may be filled,
 *   and browsers change: a login captured through Chrome must still fill in
 *   Firefox, in a WebView, or in any other app showing the same site. So the
 *   package is always dropped when a domain is present, on the fill side
 *   *and* on the capture side (no `"Captured from <package>"` note is
 *   stamped onto a web credential).
 *
 * - **No domain → the package is the identity.** A native app's login
 *   screen has no web domain, and its credential must only ever be offered
 *   back to that exact app (`Captured from <package>` notes, matched
 *   exactly).
 *
 * A browser package is dropped even without a domain: a browser's package
 * names the browser, never a service, so it must not act as identity for
 * legacy records either.
 */
internal object AutofillMatchTarget {

    private val browserCache = ConcurrentHashMap<String, Boolean>()

    /**
     * The package to pass to the matcher: an empty string tells the Rust layer to
     * rely on the domain alone (or on nothing at all, for a browser's own
     * screen).
     *
     * Pure, so the rule is unit-testable without a `Context`.
     */
    fun packageFor(domain: String, packageName: String, packageIsBrowser: Boolean): String =
        if (domain.isNotEmpty() || packageIsBrowser) "" else packageName

    /**
     * The matcher's view of an app: `android://<digest>[,<digest>…]@<package>`
     * with every certificate the app is signed with (its rotation history
     * included), so a login pinned to the app's certificate is offered only to
     * it. Empty in, empty out. When the certificates cannot be read the bare
     * package goes out, which matches only logins with no pin.
     */
    fun appFacet(context: Context, packageName: String): String {
        if (packageName.isEmpty()) return ""
        return facetOf(packageName, OriginTrust.signingCertFingerprints(context, packageName))
            ?: packageName
    }

    /**
     * The pin to store for [packageName]: its current signing certificate (the
     * newest of its rotation history), or "" when it cannot be read.
     */
    fun pinFacet(context: Context, packageName: String): String {
        if (packageName.isEmpty()) return ""
        val current = OriginTrust.signingCertFingerprints(context, packageName).lastOrNull()
            ?: return ""
        return facetOf(packageName, listOf(current)).orEmpty()
    }

    /** `android://<base64url digest>,…@<package>` from colon-hex digests; null without one. */
    fun facetOf(packageName: String, fingerprints: Collection<String>): String? {
        val digests = fingerprints.mapNotNull { hexToBase64Url(it) }
        if (digests.isEmpty()) return null
        return "android://${digests.joinToString(",")}@${packageName.trim().lowercase()}"
    }

    private fun hexToBase64Url(fingerprint: String): String? {
        val parts = fingerprint.trim().split(':')
        if (parts.size != 32) return null
        val bytes = ByteArray(32)
        for ((i, h) in parts.withIndex()) {
            bytes[i] = (h.toIntOrNull(16) ?: return null).toByte()
        }
        return java.util.Base64.getUrlEncoder().encodeToString(bytes)
    }

    /**
     * Whether [packageName] is a web browser.
     *
     * Resolved by asking the package manager who handles a `https` `VIEW` intent.
     * The URL is deliberately a neutral one (`example.com`) so that apps which
     * register a browsable filter for *their own* domain are not misclassified.
     * Results are cached per package because this is an IPC on the fill-request
     * path.
     */
    fun isBrowserPackage(context: Context, packageName: String): Boolean {
        if (packageName.isEmpty()) return false
        browserCache[packageName]?.let { return it }
        val resolved = try {
            val probe = Intent(Intent.ACTION_VIEW, Uri.parse("https://example.com")).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
            }
            context.packageManager
                .queryIntentActivities(probe, 0)
                .any { it.activityInfo?.packageName == packageName }
        } catch (_: Exception) {
            // Never let a package-manager hiccup break a fill request.
            false
        }
        browserCache[packageName] = resolved
        return resolved
    }
}
