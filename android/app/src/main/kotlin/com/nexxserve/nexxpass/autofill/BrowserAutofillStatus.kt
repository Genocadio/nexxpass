package com.nexxserve.nexxpass.autofill

import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri

/**
 * Whether each installed Chromium browser hands its forms to NexxPass.
 *
 * Chrome (since 135) and the browsers built on it fill with their own
 * autofill unless the user picks "Autofill using another service" in the
 * browser's settings; until then NexxPass never sees their forms, which
 * reads to the user as "autofill doesn't work". These browsers say which
 * mode they are in through a content provider (described in Google's Chrome
 * third-party autofill announcement, Feb 2025), so the app can point at the
 * one setting that is off.
 */
internal object BrowserAutofillStatus {
    data class Browser(val packageName: String, val label: String)

    data class Status(val browser: Browser, val usesAutofillService: Boolean)

    val BROWSERS = listOf(
        Browser("com.android.chrome", "Chrome"),
        Browser("com.chrome.beta", "Chrome Beta"),
        Browser("com.chrome.dev", "Chrome Dev"),
        Browser("com.chrome.canary", "Chrome Canary"),
        Browser("com.brave.browser", "Brave"),
        Browser("com.vivaldi.browser", "Vivaldi"),
    )

    private const val PROVIDER_SUFFIX = ".AutofillThirdPartyModeContentProvider"
    private const val PATH = "autofill_third_party_mode"
    private const val COLUMN = "autofill_third_party_state"

    /**
     * The installed browsers that report their mode. A browser too old to have
     * the provider, or not installed, is left out: there is nothing to ask the
     * user to change in it.
     */
    fun check(context: Context): List<Status> = BROWSERS.mapNotNull { browser ->
        readMode(context, browser.packageName)?.let { Status(browser, it) }
    }

    private fun readMode(context: Context, packageName: String): Boolean? {
        if (!isInstalled(context, packageName)) return null
        val uri = Uri.Builder()
            .scheme(ContentResolver.SCHEME_CONTENT)
            .authority(packageName + PROVIDER_SUFFIX)
            .path(PATH)
            .build()
        return try {
            context.contentResolver.query(uri, arrayOf(COLUMN), null, null, null)?.use { c ->
                if (!c.moveToFirst()) return@use null
                val index = c.getColumnIndex(COLUMN)
                if (index < 0) null else c.getInt(index) != 0
            }
        } catch (_: Exception) {
            // A provider that refuses or crashes says nothing either way.
            null
        }
    }

    private fun isInstalled(context: Context, packageName: String): Boolean = try {
        context.packageManager.getPackageInfo(packageName, 0)
        true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    /**
     * Opens [packageName]'s settings, where "Autofill services" lives; failing
     * that, the browser itself. False when neither could be opened.
     */
    fun openSettings(context: Context, packageName: String): Boolean {
        if (BROWSERS.none { it.packageName == packageName }) return false
        val settings = Intent(Intent.ACTION_APPLICATION_PREFERENCES)
            .addCategory(Intent.CATEGORY_DEFAULT)
            .addCategory(Intent.CATEGORY_APP_BROWSER)
            .addCategory(Intent.CATEGORY_PREFERENCE)
            .setPackage(packageName)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(settings)
            true
        } catch (_: ActivityNotFoundException) {
            val launch = context.packageManager.getLaunchIntentForPackage(packageName)
                ?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ?: return false
            try {
                context.startActivity(launch)
                true
            } catch (_: Exception) {
                false
            }
        } catch (_: Exception) {
            false
        }
    }
}
