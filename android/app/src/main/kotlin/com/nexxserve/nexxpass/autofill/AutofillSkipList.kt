package com.nexxserve.nexxpass.autofill

/**
 * Screens where NexxPass must never offer a credential, however much the screen
 * looks like a login form.
 *
 * The system's own device-credential prompt is the case that matters.  "Confirm
 * your PIN" is implemented as a real `textPassword` `EditText`, so every field
 * heuristic in [LoginFormParser] matches it — correctly, by its own rules — but
 * it is the *device* lock, not a login.  Offering a saved website password there
 * invites the user to type a vault credential into the lock screen, and the fill
 * would go somewhere the vault can never mean.
 *
 * Observed on API 37 as
 * `com.android.settings.password.ConfirmLockPassword$InternalActivity` exposing
 * `com.android.settings:id/password_entry` with `password="true"`.
 *
 * Deliberately free of `android.*` so the rule is unit-testable on the JVM.
 */
internal object AutofillSkipList {

    /** Packages that exist only to hold the device credential. */
    private val DEVICE_CREDENTIAL_PACKAGES = setOf("com.android.keyguard")

    /**
     * Fragments of the system's own credential-confirmation activities.
     *
     * Matched against the activity class name rather than the package, because
     * these live inside otherwise ordinary apps: the prompt above is part of
     * `com.android.settings`, which is also the real Settings app.
     */
    private val DEVICE_CREDENTIAL_ACTIVITIES = listOf(
        "ConfirmLockPassword",
        "ConfirmLockPattern",
        "ConfirmDeviceCredential",
        "ConfirmCredential",
        "Keyguard",
    )

    /**
     * True when [packageName]/[activityClassName] is the OS asking for the device
     * credential (or is a keyguard surface), so nothing should be offered.
     */
    fun shouldSkip(packageName: String, activityClassName: String?): Boolean {
        if (packageName in DEVICE_CREDENTIAL_PACKAGES) return true
        val className = activityClassName ?: return false
        if (className.isEmpty()) return false
        return DEVICE_CREDENTIAL_ACTIVITIES.any { className.contains(it, ignoreCase = true) }
    }
}
