package com.nexxserve.nexxpass.autofill

/**
 * Decides what the framework should watch in order to offer a save.
 *
 * The framework shows its "save this password?" UI purely on the strength of the
 * `SaveInfo` attached to a fill response — it does not ask the service whether
 * saving makes sense first. So a fill response may only carry `SaveInfo` when the
 * screen really has a password field to save. Attaching it for a username-only
 * screen (an email newsletter box, a search-by-email field, a chat username) is
 * what made NexxPass ask to save credentials on ordinary text fields.
 *
 * Generic over the id type so the rules can be unit-tested on the JVM with plain
 * strings instead of `AutofillId`s.
 */
internal object AutofillSavePlan {

    /**
     * Ids for a save: [required] must have changed for the framework to offer the
     * save, [optional] are carried along as extra values worth storing.
     */
    data class Plan<T>(val required: List<T>, val optional: List<T>)

    /**
     * Returns `null` when the screen has no password field, meaning no `SaveInfo`
     * should be attached at all.
     *
     * The password is the required id because it is the thing a login actually
     * submits; a username only counts as an optional extra. In a two-step login
     * the username was typed on an earlier screen and is recovered from the
     * `SaveRequest` contexts, so nothing is lost by not tracking it here.
     */
    fun <T> of(passwordIds: List<T>, usernameIds: List<T>): Plan<T>? {
        val passwords = passwordIds.distinct()
        if (passwords.isEmpty()) return null
        val required = passwords.first()
        val optional = (passwords.drop(1) + usernameIds).distinct().filter { it != required }
        return Plan(required = listOf(required), optional = optional)
    }
}
