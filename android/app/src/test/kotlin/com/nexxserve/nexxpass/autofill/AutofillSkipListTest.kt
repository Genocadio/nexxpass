package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Guards the rule "never offer a credential on the OS device-credential prompt".
 *
 * The prompt is a real `textPassword` field, so the field heuristics match it by
 * design; only this screen-level check keeps a vault password out of the device
 * lock screen.
 */
class AutofillSkipListTest {

    @Test
    fun `the device credential prompt is skipped`() {
        // Observed verbatim on API 37 when Settings asked to confirm the PIN
        // before adding a fingerprint.
        assertTrue(
            AutofillSkipList.shouldSkip(
                "com.android.settings",
                "com.android.settings.password.ConfirmLockPassword\$InternalActivity"
            )
        )
        assertTrue(
            AutofillSkipList.shouldSkip(
                "com.android.settings",
                "com.android.settings.password.ConfirmLockPattern"
            )
        )
        assertTrue(
            AutofillSkipList.shouldSkip(
                "com.android.settings",
                "com.android.settings.ConfirmDeviceCredentialActivity"
            )
        )
        assertTrue(
            AutofillSkipList.shouldSkip(
                "com.android.systemui",
                "com.android.systemui.keyguard.KeyguardHostView"
            )
        )
    }

    @Test
    fun `keyguard packages are skipped even without a class name`() {
        assertTrue(AutofillSkipList.shouldSkip("com.android.keyguard", null))
    }

    @Test
    fun `ordinary apps are not skipped`() {
        assertFalse(
            AutofillSkipList.shouldSkip(
                "com.android.chrome",
                "com.google.android.apps.chrome.Main"
            )
        )
        assertFalse(
            AutofillSkipList.shouldSkip(
                "com.example.shop",
                "com.example.shop.LoginActivity"
            )
        )
        assertFalse(AutofillSkipList.shouldSkip("com.example.shop", null))
    }

    @Test
    fun `the settings app itself is not skipped`() {
        // Only the credential-confirmation activities inside it are, never the
        // package as a whole.
        assertFalse(AutofillSkipList.shouldSkip("com.android.settings", "com.android.settings.Settings"))
        assertFalse(
            AutofillSkipList.shouldSkip(
                "com.android.settings",
                "com.android.settings.biometrics.fingerprint.FingerprintEnroll"
            )
        )
        assertFalse(AutofillSkipList.shouldSkip("com.android.settings", ""))
    }
}
