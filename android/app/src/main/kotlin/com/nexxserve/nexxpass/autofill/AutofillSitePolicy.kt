package com.nexxserve.nexxpass.autofill

/**
 * What the app's blocklist and http rule allow for one fill request, as the
 * bridge's `fillForPackage` answers it (`autofillSitePolicy` in
 * `lib/features/autofill/autofill_bridge.dart`).
 *
 * @property blocked the site or app is on the blocklist: no suggestions and
 *   no save prompt.
 * @property insecure the page is plain http off this device: the save
 *   prompt carries a warning.
 * @property saveAllowed a save from this form would be kept.
 */
internal data class AutofillSitePolicy(
    val blocked: Boolean,
    val insecure: Boolean,
    val saveAllowed: Boolean,
) {
    companion object {
        private val LOOPBACK = setOf("localhost", "127.0.0.1", "::1", "[::1]")

        /**
         * The blocklist entries that name an app (an Android package ID):
         * NexxPass stays out of those apps entirely, whatever page a browser
         * among them shows ([AutofillSkipList.shouldSkip]). Domain entries
         * are matched per page by [isBlocked].
         */
        fun blockedPackages(blocked: Collection<String>): Set<String> =
            blocked.mapNotNull { AutofillSkipList.normalizePackageName(it) }.toSet()

        /**
         * Whether [site] (a page's verified domain, or an app's package) is
         * on [blocked], by the app's rule: the entry itself or any of its
         * subdomains (`SettingsStore.isDomainBlacklisted`).
         */
        fun isBlocked(site: String, blocked: Set<String>): Boolean {
            if (blocked.isEmpty()) return false
            val host = site.trim().lowercase().removePrefix("www.")
            if (host.isEmpty()) return false
            return blocked.any { host == it || host.endsWith(".$it") }
        }

        /**
         * Whether [url] is a plain `http://` page off this device, the same
         * rule as `SettingsStore.isInsecureUrl`: loopback addresses are not.
         */
        fun isInsecureUrl(url: String?): Boolean {
            val lower = url?.trim()?.lowercase().orEmpty()
            if (!lower.startsWith("http://")) return false
            val authority = lower.removePrefix("http://").substringBefore('/')
                .substringAfterLast('@')
            val host = if (authority.startsWith("[")) {
                authority.substringBefore(']') + "]"
            } else {
                authority.substringBefore(':')
            }
            return host !in LOOPBACK && !host.endsWith(".localhost")
        }

        /**
         * Reads the policy from a bridge answer. An answer without one (an
         * older bridge, a timeout) blocks nothing and warns about nothing,
         * as before the policy existed; the app still refuses a save it
         * does not allow when the save arrives.
         */
        fun from(raw: Any?): AutofillSitePolicy {
            val map = raw as? Map<*, *>
            return AutofillSitePolicy(
                blocked = map?.get("blocked") == true,
                insecure = map?.get("insecure") == true,
                saveAllowed = map?.get("saveAllowed") != false,
            )
        }
    }
}

/**
 * The site a save prompt is about: the page's domain, or the app's package
 * when there is none. [insecure] adds the http warning; [site] is what the
 * prompt's "Never" blocks.
 */
internal data class SaveSite(val site: String, val insecure: Boolean)
