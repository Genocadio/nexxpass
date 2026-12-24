package com.nexxserve.nexxpass.autofill

import android.app.Activity
import android.content.Context
import android.view.ContextThemeWrapper
import android.view.Gravity
import android.view.LayoutInflater
import android.view.View
import android.view.inputmethod.InputMethodManager
import android.widget.LinearLayout
import androidx.appcompat.app.AlertDialog
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.progressindicator.CircularProgressIndicator
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import com.nexxserve.nexxpass.R

/**
 * The single Material-styled master-password dialog used whenever another
 * app pulls NexxPass up (autofill fill, autofill save, passkey ceremony).
 *
 * It is themed with `Theme.NexxPass.UnlockDialog`, which is Material 3 and
 * derived from the same obsidian seed as the Flutter app, so the popup reads
 * as the same product as the app instead of the old indigo AppCompat dialog:
 * 12dp corners (the app's overlay radius), white (obsidian in dark) surface, 18sp bold title, obsidian
 * text buttons.
 *
 * The password field is `res/layout/unlock_password_field.xml` — the same
 * outlined `TextField` shape (8dp corners, 1dp stroke / 2dp focused,
 * `surfaceContainerHighest` fill, visibility toggle) the in-app unlock screen
 * draws. It forces `importantForAutofill=NO` so the system never offers to
 * fill or save the *master password* itself.
 *
 * A submission never wipes the field: the dialog enters a **pending** state
 * instead — field frozen, buttons disabled, indeterminate spinner — so the
 * wait reads as "unlocking", not as the box having bounced back empty for
 * another round of typing. The caller settles that state with either
 * [PasswordDialog.dismiss] (unlocked) or [PasswordDialog.showError] (retry).
 */
object UnlockUi {

    /**
     * Handle to a visible password dialog, driving its states:
     * idle → pending (applied by the dialog itself on a valid submission) →
     * either dismissed on success or [showError] to hand it back for a retry.
     */
    class PasswordDialog(
        private val activity: Activity,
        val dialog: AlertDialog,
        private val inputLayout: TextInputLayout,
        private val input: TextInputEditText,
        private val progress: CircularProgressIndicator,
    ) {
        fun show() = dialog.show()

        fun isShowing(): Boolean = dialog.isShowing

        fun dismiss() = dialog.dismiss()

        /**
         * Hand the dialog back to the user after a failed attempt: spinner off,
         * field and buttons live again, [message] shown as the field error.
         * The typed password is kept (and selected) so a single mistyped
         * character is edited in place instead of retyped from nothing.
         */
        fun showError(message: String) {
            if (!dialog.isShowing) return
            progress.visibility = View.GONE
            inputLayout.isEnabled = true
            inputLayout.error = message
            dialog.setCancelable(true)
            dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.isEnabled = true
            dialog.getButton(AlertDialog.BUTTON_NEGATIVE)?.isEnabled = true
            input.requestFocus()
            input.selectAll()
            input.post {
                val imm = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
                imm?.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
            }
        }
    }

    /**
     * Build (but do not show) the master-password dialog.
     *
     * @param positiveLabel "Unlock" or "Verify" — what the confirm button says.
     * @param message Optional context line above the field ("Biometric unlock
     *   failed", "Create passkey for X on Y", …). Shown only when non-blank.
     * @param onSubmit Invoked on the UI thread with the entered password when
     *   the user taps the positive button — by then the dialog is already in
     *   its pending state (frozen field, spinner, disabled buttons). The
     *   caller owns running the unlock on a background executor and settling
     *   the dialog with [PasswordDialog.dismiss] or [PasswordDialog.showError];
     *   an empty submission never dismisses or leaves the idle state.
     * @param onCancel Invoked when the user backs out (negative button or
     *   system back / outside tap). Not reachable while pending.
     */
    fun buildPasswordDialog(
        activity: Activity,
        title: String,
        positiveLabel: String,
        message: String?,
        onSubmit: (String) -> Unit,
        onCancel: () -> Unit,
    ): PasswordDialog {
        val dialogContext = ContextThemeWrapper(activity, R.style.Theme_NexxPass_UnlockDialog)
        val density = activity.resources.displayMetrics.density
        fun dp(value: Int): Int = (value * density).toInt()

        val inputLayout = LayoutInflater.from(dialogContext)
            .inflate(R.layout.unlock_password_field, null, false) as TextInputLayout
        inputLayout.hint = "Master password"
        val input = inputLayout.findViewById<TextInputEditText>(R.id.unlock_password_input)

        val progress = CircularProgressIndicator(dialogContext).apply {
            isIndeterminate = true
            indicatorSize = dp(28)
            trackThickness = dp(3)
            visibility = View.GONE
        }

        // AppCompat's alert dialog insets the custom view into a plain
        // FrameLayout, so wrap the field (and the pending spinner under it)
        // in the usual padded container.
        val container = LinearLayout(dialogContext).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), dp(12), dp(24), 0)
            addView(
                inputLayout,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ),
            )
            addView(
                progress,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply {
                    gravity = Gravity.CENTER_HORIZONTAL
                    topMargin = dp(16)
                },
            )
        }

        val builder = MaterialAlertDialogBuilder(dialogContext)
            .setTitle(title)
            .setView(container)
            .setCancelable(true)
            .setNegativeButton("Cancel") { _, _ -> onCancel() }
            .setPositiveButton(positiveLabel, null) // wired below so it can validate
            .setOnCancelListener { onCancel() }

        if (!message.isNullOrBlank()) {
            builder.setMessage(message)
        }

        val dialog = builder.create()
        val handle = PasswordDialog(activity, dialog, inputLayout, input, progress)

        // Wire the positive button manually so an empty field never dismisses
        // the dialog (the user just sees the hint, no bounce-back to a
        // half-open ceremony). A valid submission freezes the dialog in its
        // pending state instead of clearing the field under the user.
        dialog.setOnShowListener {
            dialog.window?.decorView?.filterTouchesWhenObscured = true
            dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.setOnClickListener {
                val password = input.text?.toString().orEmpty()
                if (password.isBlank()) {
                    inputLayout.error = "Enter your master password"
                    return@setOnClickListener
                }
                inputLayout.error = null
                inputLayout.isEnabled = false
                progress.visibility = View.VISIBLE
                dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.isEnabled = false
                dialog.getButton(AlertDialog.BUTTON_NEGATIVE)?.isEnabled = false
                dialog.setCancelable(false)
                dialog.window?.decorView?.announceForAccessibility("Unlocking…")
                onSubmit(password)
            }
            // Bring up the keyboard straight away: this popup exists to be
            // typed into, and it floats over another app where no field has
            // focus of its own.
            input.requestFocus()
            input.post {
                val imm = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
                imm?.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
            }
        }
        return handle
    }
}
