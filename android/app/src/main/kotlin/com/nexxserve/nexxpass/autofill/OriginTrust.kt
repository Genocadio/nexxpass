package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import org.json.JSONObject
import java.security.MessageDigest

/**
 * Which website an autofill request may be matched against.
 *
 * A request's `webDomain` is whatever the requesting app put on its views:
 * `ViewStructure.setWebDomain` is open to every app, so a phishing app can
 * name `yourbank.com` on its own login screen and be offered the bank's
 * password (the "AutoSpill" class of attack). The domain is therefore taken
 * only from a caller that can vouch for it:
 *
 *  - **a verified browser**: its package is on the allow-list *and* its
 *    OS-reported signing certificate matches one listed for it. The lists are
 *    Google's privileged-browser list (the one passkeys already use,
 *    `fido2_privileged_google.json`) plus `autofill_trusted_browsers.json`
 *    for common browsers Google leaves out. A wrong or missing fingerprint
 *    fails closed: that browser gets the search row, never a guess.
 *  - **an app the site names**: the domain's Digital Asset Links file grants
 *    this app (package *and* certificate) its logins. See [AssetLinks]. That
 *    is how an app showing its own login page in a WebView keeps working.
 *
 * Anyone else's domain is dropped: the request is matched by package alone
 * (an app's own captured logins), and the person can still pick anything
 * from "Search NexxPass", which is an explicit choice.
 */
internal object OriginTrust {
    private const val TAG = "OriginTrust"
    private const val GOOGLE_LIST = "fido2_privileged_google.json"
    private const val EXTRA_LIST = "autofill_trusted_browsers.json"

    enum class Source { BROWSER, ASSET_LINKS, NONE }

    data class Decision(val domain: String, val source: Source)

    @Volatile
    private var browsers: Map<String, Set<String>>? = null

    /** The domain this request may be matched against, or "" when none. */
    fun trustedDomain(context: Context, packageName: String, reported: String): String =
        decide(context, packageName, reported).domain

    fun decide(context: Context, packageName: String, reported: String): Decision {
        val domain = reported.trim().trimEnd('.').lowercase()
        if (domain.isEmpty() || packageName.isEmpty()) return Decision("", Source.NONE)
        val certs = signingCertFingerprints(context, packageName)
        if (certs.isEmpty()) return Decision("", Source.NONE)
        if (browserTrusted(browserList(context), packageName, certs)) {
            return Decision(domain, Source.BROWSER)
        }
        if (AssetLinks.isVerified(context, packageName, certs, domain)) {
            return Decision(domain, Source.ASSET_LINKS)
        }
        // The package only: the domain is the very thing in doubt.
        Log.w(TAG, "webDomain from $packageName not trusted; matching by app only")
        return Decision("", Source.NONE)
    }

    /** Whether [packageName] is a verified browser. */
    fun isTrustedBrowser(context: Context, packageName: String): Boolean =
        packageName.isNotEmpty() &&
            browserTrusted(browserList(context), packageName, signingCertFingerprints(context, packageName))

    /** Pure: [pkg] is listed and one of its current certificates is listed for it. */
    fun browserTrusted(list: Map<String, Set<String>>, pkg: String, certs: Set<String>): Boolean {
        val allowed = list[pkg] ?: return false
        return certs.any { normalize(it) in allowed }
    }

    /**
     * Pure: package → release fingerprints, from a privileged-apps JSON in
     * Google's format. `userdebug` keys are left out: they only sign test
     * builds, which user devices do not run.
     */
    fun parseBrowserList(json: String): Map<String, Set<String>> {
        val out = mutableMapOf<String, MutableSet<String>>()
        val apps = JSONObject(json).optJSONArray("apps") ?: return out
        for (i in 0 until apps.length()) {
            val app = apps.optJSONObject(i) ?: continue
            if (app.optString("type") != "android") continue
            val info = app.optJSONObject("info") ?: continue
            val pkg = info.optString("package_name").trim()
            val sigs = info.optJSONArray("signatures") ?: continue
            if (pkg.isEmpty()) continue
            for (j in 0 until sigs.length()) {
                val sig = sigs.optJSONObject(j) ?: continue
                if (sig.optString("build", "release") != "release") continue
                val fp = normalize(sig.optString("cert_fingerprint_sha256"))
                if (fp.length == 95) out.getOrPut(pkg) { mutableSetOf() }.add(fp)
            }
        }
        return out
    }

    private fun browserList(context: Context): Map<String, Set<String>> =
        browsers ?: synchronized(this) {
            browsers ?: run {
                val merged = mutableMapOf<String, MutableSet<String>>()
                for (asset in listOf(GOOGLE_LIST, EXTRA_LIST)) {
                    try {
                        val json = context.assets.open(asset).bufferedReader().use { it.readText() }
                        for ((pkg, fps) in parseBrowserList(json)) {
                            merged.getOrPut(pkg) { mutableSetOf() }.addAll(fps)
                        }
                    } catch (e: Exception) {
                        // Fail closed: a list that will not load trusts nobody.
                        Log.e(TAG, "could not read $asset: ${e.javaClass.simpleName}")
                    }
                }
                merged.also { browsers = it }
            }
        }

    /**
     * The app's current signing certificates, SHA-256, `AA:BB:…` form.
     * Empty when the package cannot be read, which trusts nothing.
     */
    fun signingCertFingerprints(context: Context, packageName: String): Set<String> = try {
        val pm = context.packageManager
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val info = pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
            val signing = info.signingInfo ?: return emptySet()
            // With a rotated key the history holds the lineage, newest last;
            // a list naming any key of the lineage is satisfied, as the OS
            // itself treats the lineage as one identity.
            if (signing.hasMultipleSigners()) signing.apkContentsSigners
            else signing.signingCertificateHistory
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES).signatures
        }
        signatures.orEmpty().map { fingerprint(it.toByteArray()) }.toSet()
    } catch (_: Exception) {
        emptySet()
    }

    fun fingerprint(der: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(der)
            .joinToString(":") { "%02X".format(it.toInt() and 0xff) }

    fun normalize(fp: String): String = fp.trim().uppercase()
}
