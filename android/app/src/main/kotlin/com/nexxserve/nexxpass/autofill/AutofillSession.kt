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
}
