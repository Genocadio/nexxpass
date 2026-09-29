package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.content.Intent
import android.net.Uri
import java.util.concurrent.ConcurrentHashMap

/**
 * Decides which package identifier, if any, should be handed to the record
 * matcher.
 *
 * ## Why a browser package must be dropped
 *
 * Records captured from autofill store `"Captured from <package>"` in their
 * notes, and the matcher treats that as identity: a record whose notes name
 * package P matches app P. That is correct for an app, whose package identifies
 * *what the user is signing in to*.
 *
 * A browser is the exception. Its package identifies the browser, not the site,
 * so a single credential captured through it starts matching **every** site that
 * browser visits — one saved login turns into "all my passwords" on every login
 * page. For a web page the domain is the identity; the package is meaningless.
 */
internal object AutofillMatchTarget {

    private val browserCache = ConcurrentHashMap<String, Boolean>()

    /**
     * The package to pass to the matcher: an empty string tells the Rust layer to
     * rely on the domain alone.
     *
     * Pure, so the rule is unit-testable without a `Context`.
     */
    fun packageFor(domain: String, packageName: String, packageIsBrowser: Boolean): String =
        if (domain.isNotEmpty() && packageIsBrowser) "" else packageName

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
