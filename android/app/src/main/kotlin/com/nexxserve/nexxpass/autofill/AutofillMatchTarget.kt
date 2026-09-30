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
