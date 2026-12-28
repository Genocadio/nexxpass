package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.os.Build
import android.service.autofill.InlinePresentation
import android.service.autofill.SaveInfo
import androidx.annotation.RequiresApi
import com.nexxserve.nexxpass.autofill.NexxPassAutofillService.Companion.isCompatMode

/**
 * User settings that shape what the autofill service offers: fill and save
 * switches, the inline-chip style and the excluded-apps list.
 */
@RequiresApi(Build.VERSION_CODES.O)
internal object AutofillPrefs {

    const val PREF_FILE = "nexxpass_autofill"

    const val PREF_FILL_ENABLED = "fill_enabled"

    /** Whether forms carry SaveInfo, so the OS offers to save what was typed. */
    const val PREF_SAVE_ENABLED = "save_enabled"

    fun saveOffersEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
            .getBoolean(PREF_SAVE_ENABLED, true)

    /**
     * Where suggestions appear: `true` = the keyboard's inline suggestion
     * strip (Android 11+ `InlinePresentation`), `false` = only the
     * dropdown below the form field. Written by the Settings screen;
     * read here at fill time.
     */
    const val PREF_INLINE_SUGGESTIONS = "inline_suggestions"

    /**
     * The former "Excluded apps" list. The app moves it into the blocklist
     * ([PREF_BLOCKED_SITES]) at start and then empties it; until then it
     * still counts ([blockedPackages]).
     */
    const val PREF_EXCLUDED_PACKAGES = "excluded_packages"

    fun legacyExcludedPackages(context: Context): Set<String> =
        context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
            .getStringSet(PREF_EXCLUDED_PACKAGES, emptySet())
            ?.mapNotNull { AutofillSkipList.normalizePackageName(it) }
            ?.toSet()
            ?: emptySet()

    /**
     * Apps NexxPass stays out of entirely, browsers included (no fill, no
     * save, whatever page is open): every package-name entry on the
     * blocklist, plus any former excluded app not yet moved there. The
     * blocklist's site rule ([AutofillSitePolicy.isBlocked]) covers pages;
     * this covers the app itself.
     */
    fun blockedPackages(context: Context): Set<String> =
        legacyExcludedPackages(context) +
            AutofillSitePolicy.blockedPackages(blockedSites(context))

    /**
     * A copy of the app's blocklist (`SettingsStore.captureBlacklist`), so a
     * blocked site gets nothing even while the vault is locked, without
     * waking the app's engine. The app writes it at start and on every
     * change (`setBlockedSites`), and [SaveNeverReceiver] adds what it
     * blocks; the app's own check still runs once unlocked.
     */
    const val PREF_BLOCKED_SITES = "blocked_sites"

    fun blockedSites(context: Context): Set<String> =
        context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
            .getStringSet(PREF_BLOCKED_SITES, emptySet())
            ?.toSet()
            ?: emptySet()

    fun setBlockedSites(context: Context, sites: Collection<String>) {
        val cleaned = sites.map { it.trim().lowercase() }.filter { it.isNotEmpty() }.toSet()
        context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE).edit()
            .putStringSet(PREF_BLOCKED_SITES, cleaned)
            .apply()
    }

    fun addBlockedSite(context: Context, site: String) =
        setBlockedSites(context, blockedSites(context) + site)

    /**
     * Whether inline (keyboard) suggestions are allowed, read straight
     * from prefs because the fill-response builders are static helpers
     * with no service instance to ask. With the dropdown-only style no
     * inline spec is attached, so every dataset falls back to its plain
     * dropdown presentation.
     */
    private fun inlineSuggestionsEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)
            .getBoolean(PREF_INLINE_SUGGESTIONS, true)

    /**
     * Whether a given request may carry inline (keyboard-strip) chips.
     *
     * Two reasons to say no: the user turned chips off
     * ([inlineSuggestionsEnabled]), or the request comes from a browser in
     * compatibility mode — and the browser case is not cosmetic.
     *
     * Dropping chips into the IME strip changes the keyboard's layout;
     * Chromium answers that by rewriting what its omnibox displays (full
     * URL → bare domain), and the framework treats *any* text change in a
     * compat-mode "url bar" as proof the page changed under the user. It
     * then finishes the whole session (AOSP `Session.java`: "Finishing
     * session because URL bar changed") roughly 50ms after the request,
     * tearing down every suggestion it just accepted. The user sees chips
     * flash and vanish, or never see them at all, until they refocus the
     * field — which settles the omnibox, so the *next* session survives.
     *
     * A dropdown is a separate window floating over the page: it leaves
     * the IME's layout alone, the omnibox never reacts, and the session
     * survives. Verified on Brave (github.com/login): inline chips were
     * killed 3/3 times, the dropdown rendered 3/3 times.
     */
    internal fun useInlineSuggestions(context: Context, isCompatMode: Boolean): Boolean =
        !isCompatMode && inlineSuggestionsEnabled(context)
}
