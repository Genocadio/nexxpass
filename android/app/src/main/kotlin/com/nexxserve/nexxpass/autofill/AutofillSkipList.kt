package com.nexxserve.nexxpass.autofill

/**
 * Screens where NexxPass must never offer a credential or prompt to save,
 * however much the screen looks like a login or identity form.
 *
 * Two layers:
 *  1. [shouldSkip] blocks **both fill and save** on OS setup wizards, device
 *     lock/PIN setup and confirmation prompts, keyguard, SystemUI, launchers,
 *     package/permission installers, and Contacts/Dialer apps.
 *  2. [shouldSkipSave] additionally suppresses **save prompts** on screens
 *     where saving is almost always noise — notably Android Settings (Wi-Fi,
 *     Hotspot, VPN, SIM PIN) and Identity saves inside messaging/calendar/notes
 *     apps where two fields like Name + Email belong to another person.
 *
 * Deliberately free of `android.*` so every rule is unit-testable on the JVM.
 */
internal object AutofillSkipList {

    /** Packages where NexxPass must neither fill nor prompt to save. */
    private val SKIP_PACKAGES = setOf(
        // Device credential / System UI
        "com.android.keyguard",
        "com.android.systemui",
        // Android Setup Wizards & device restore/migration
        "com.google.android.setupwizard",
        "com.android.setupwizard",
        "com.sec.android.app.setupwizard",
        "com.samsung.android.app.setupwizard",
        "com.samsung.android.app.smartswitch",
        "com.sec.android.easyMover",
        "com.android.provision",
        "com.google.android.apps.restore",
        "com.google.android.apps.pixelmigrate",
        "com.miui.setupwizard",
        "com.oneplus.setupwizard",
        // System permission & package installer dialogs
        "com.android.permissioncontroller",
        "com.google.android.permissioncontroller",
        "com.android.packageinstaller",
        "com.google.android.packageinstaller",
        // Home launchers
        "com.sec.android.app.launcher",
        "com.google.android.apps.nexuslauncher",
        "com.android.launcher3",
        "com.miui.home",
        "com.oneplus.launcher",
        // Contacts & Dialer (editing other people's contacts is not a vault login/identity)
        "com.android.contacts",
        "com.google.android.contacts",
        "com.samsung.android.app.contacts",
        "com.android.dialer",
        "com.google.android.dialer",
        "com.samsung.android.dialer",
    )

    /**
     * Packages where NexxPass should never attach `SaveInfo` (e.g. Wi-Fi,
     * Hotspot, VPN, or Private DNS dialogs inside Android Settings).
     *
     * Note: real Google and Samsung account sign-ins run in
     * `com.google.android.gms` / `com.osp.app.signin`, not `com.android.settings`.
     */
    private val SKIP_SAVE_PACKAGES = setOf(
        "com.android.settings",
        "com.samsung.android.settings",
    )

    /**
     * Packages where Identity (`name` + `email`/`phone`) save prompts are
     * suppressed because those fields typically describe recipients, invitees,
     * or notes rather than the user's own saved identity.
     */
    private val SKIP_IDENTITY_SAVE_PACKAGES = setOf(
        "com.google.android.apps.messaging",
        "com.samsung.android.messaging",
        "com.whatsapp",
        "org.telegram.messenger",
        "com.Slack",
        "com.discord",
        "com.google.android.calendar",
        "com.samsung.android.calendar",
        "com.google.android.keep",
        "com.samsung.android.app.notes",
        "com.google.android.gm",
    )

    /**
     * Fragments of OS device-credential, lock-setup, biometric-enrollment,
     * SIM-lock, and setup-wizard activities.
     *
     * Matched against the activity class name rather than the package, because
     * these often live inside `com.android.settings` or OEM system packages.
     */
    private val SKIP_ACTIVITY_FRAGMENTS = listOf(
        "ConfirmLockPassword",
        "ConfirmLockPattern",
        "ConfirmDeviceCredential",
        "ConfirmCredential",
        "ChooseLockPassword",
        "ChooseLockPattern",
        "ChooseLockGeneric",
        "SetupChooseLock",
        "Keyguard",
        "IccLock",
        "BiometricEnroll",
        "FingerprintEnroll",
        "FaceEnroll",
        "SetupWizard",
    )

    /**
     * Normalizes a user-supplied Android package name (`trim` + `lowercase`).
     * Returns `null` if blank or clearly not a valid dot-separated package id.
     */
    fun normalizePackageName(raw: String): String? {
        val cleaned = raw.trim().lowercase()
        if (cleaned.isEmpty() || !cleaned.contains('.')) return null
        if (!PACKAGE_NAME_REGEX.matches(cleaned)) return null
        return cleaned
    }

    private val PACKAGE_NAME_REGEX = Regex("^[a-z][a-z0-9_]*(\\.[a-z][a-z0-9_]*)+$")

    /**
     * True when [packageName]/[activityClassName] must be skipped completely
     * (no autofill suggestions and no save prompt).
     */
    fun shouldSkip(
        packageName: String,
        activityClassName: String?,
        userExcludedPackages: Set<String> = emptySet(),
    ): Boolean {
        val normalizedPkg = packageName.trim().lowercase()
        if (normalizedPkg.isNotEmpty() && userExcludedPackages.any { it.equals(normalizedPkg, ignoreCase = true) }) {
            return true
        }
        if (packageName in SKIP_PACKAGES) return true
        if (packageName.contains(".setupwizard", ignoreCase = true)) return true
        val className = activityClassName ?: return false
        if (className.isEmpty()) return false
        return SKIP_ACTIVITY_FRAGMENTS.any { className.contains(it, ignoreCase = true) }
    }

    /**
     * True when NexxPass must not attach `SaveInfo` or process a save request
     * for [packageName]/[activityClassName] and [formKind] (`"login"`, `"card"`,
     * or `"identity"`).
     */
    fun shouldSkipSave(
        packageName: String,
        activityClassName: String?,
        formKind: String = "login",
        userExcludedPackages: Set<String> = emptySet(),
    ): Boolean {
        if (shouldSkip(packageName, activityClassName, userExcludedPackages)) return true
        if (packageName in SKIP_SAVE_PACKAGES) return true
        if (formKind == "identity" && packageName in SKIP_IDENTITY_SAVE_PACKAGES) return true
        return false
    }
}
