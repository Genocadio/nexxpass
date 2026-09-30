package com.nexxserve.nexxpass.autofill

/**
 * Process-wide flag: an autofill unlock/save activity is in the foreground.
 *
 * The Flutter app's lifecycle observer would otherwise lock the vault when
 * [AutofillAuthActivity] pauses [MainActivity]. Password managers must keep
 * the session open until the user returns to the login field.
 */
object AutofillSession {
    @Volatile
    var active: Boolean = false

    /**
     * True when the most recent fill request came from browser compatibility
     * mode, where password values in the structure can be obfuscated.
     *
     * The fill request itself holds the flag, but the response rebuilt after
     * an in-popup unlock (`AutofillAuthActivity`) no longer has access to it,
     * so the flag is carried here for that rebuild.
     */
    @Volatile
    var isCompatMode: Boolean = false
}
