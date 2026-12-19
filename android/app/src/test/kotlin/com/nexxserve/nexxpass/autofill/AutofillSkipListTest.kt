package com.nexxserve.nexxpass.autofill

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Guards the rules preventing autofill and false save prompts on OS setup
 * wizards, device-credential screens, system surfaces, and non-credential apps.
 */
class AutofillSkipListTest {

    @Test
    fun `the device credential prompt and lock setup screens are skipped`() {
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
                "com.android.settings",
                "com.android.settings.password.ChooseLockPassword"
            )
        )
        assertTrue(
            AutofillSkipList.shouldSkip(
                "com.android.settings",
                "com.android.settings.password.SetupChooseLockPassword"
            )
        )
        assertTrue(
            AutofillSkipList.shouldSkip(
                "com.android.settings",
                "com.android.settings.biometrics.fingerprint.FingerprintEnroll"
            )
        )
        assertTrue(
            AutofillSkipList.shouldSkip(
                "com.android.settings",
                "com.android.settings.IccLockSettings"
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
    fun `android setup wizards and system packages are skipped`() {
        assertTrue(AutofillSkipList.shouldSkip("com.android.keyguard", null))
        assertTrue(AutofillSkipList.shouldSkip("com.android.systemui", null))
        assertTrue(AutofillSkipList.shouldSkip("com.google.android.setupwizard", null))
        assertTrue(AutofillSkipList.shouldSkip("com.android.setupwizard", null))
        assertTrue(AutofillSkipList.shouldSkip("com.sec.android.app.setupwizard", null))
        assertTrue(AutofillSkipList.shouldSkip("com.vendor.oem.setupwizard", null))
        assertTrue(AutofillSkipList.shouldSkip("com.google.android.contacts", null))
        assertTrue(AutofillSkipList.shouldSkip("com.samsung.android.app.contacts", null))
        assertTrue(AutofillSkipList.shouldSkip("com.sec.android.app.launcher", null))
    }

    @Test
    fun `settings suppresses save prompts while non-credential screens are not blanket-skipped`() {
        assertFalse(
            AutofillSkipList.shouldSkip("com.android.settings", "com.android.settings.Settings")
        )
        assertFalse(AutofillSkipList.shouldSkip("com.android.settings", ""))
        assertTrue(
            AutofillSkipList.shouldSkipSave("com.android.settings", "com.android.settings.Settings")
        )
        assertTrue(
            AutofillSkipList.shouldSkipSave("com.samsung.android.settings", null)
        )
    }

    @Test
    fun `identity saves are suppressed in messaging and notes apps while logins still save`() {
        assertTrue(
            AutofillSkipList.shouldSkipSave("com.Slack", null, "identity")
        )
        assertTrue(
            AutofillSkipList.shouldSkipSave("com.whatsapp", null, "identity")
        )
        assertTrue(
            AutofillSkipList.shouldSkipSave("com.google.android.gm", null, "identity")
        )
        assertFalse(
            AutofillSkipList.shouldSkipSave("com.Slack", null, "login")
        )
        assertFalse(
            AutofillSkipList.shouldSkipSave("com.google.android.gms", null, "login")
        )
        assertFalse(
            AutofillSkipList.shouldSkipSave("com.osp.app.signin", null, "login")
        )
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
        assertFalse(AutofillSkipList.shouldSkipSave("com.example.shop", null, "login"))
        assertFalse(AutofillSkipList.shouldSkipSave("com.example.shop", null, "identity"))
    }

    @Test
    fun `user excluded packages are skipped for both fill and save`() {
        val excluded = setOf("com.mybank.mobile", "org.noisy.chat")
        assertTrue(AutofillSkipList.shouldSkip("com.mybank.mobile", null, excluded))
        assertTrue(AutofillSkipList.shouldSkip("COM.MYBANK.MOBILE", "MainActivity", excluded))
        assertTrue(AutofillSkipList.shouldSkipSave("org.noisy.chat", null, "login", excluded))
        assertFalse(AutofillSkipList.shouldSkip("com.example.shop", null, excluded))
    }

    @Test
    fun `normalizePackageName validates and lowercases package ids`() {
        assertTrue(AutofillSkipList.normalizePackageName(" Com.Example.Bank ") == "com.example.bank")
        assertTrue(AutofillSkipList.normalizePackageName("invalid") == null)
        assertTrue(AutofillSkipList.normalizePackageName("  ") == null)
        assertTrue(AutofillSkipList.normalizePackageName("com..bad") == null)
    }
}
