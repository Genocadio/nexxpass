package com.nexxserve.nexxpass.autofill

import android.app.Activity
import android.content.Context
import android.view.ContextThemeWrapper
import android.view.LayoutInflater
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import androidx.appcompat.app.AlertDialog
import com.google.android.material.dialog.MaterialAlertDialogBuilder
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
 * 22dp corners, white (obsidian in dark) surface, 18sp bold title, obsidian
 * text buttons.
 *
 * The password field is `res/layout/unlock_password_field.xml` — the same
 * outlined `TextField` shape (12dp corners, 1dp stroke / 2dp focused,
 * `surfaceContainerHighest` fill, visibility toggle) the in-app unlock screen
 * draws. It forces `importantForAutofill=NO` so the system never offers to
 * fill or save the *master password* itself.
 */
object UnlockUi {

    /**
     * Build (but do not show) the master-password dialog.
     *
     * @param positiveLabel "Unlock" or "Verify" — what the confirm button says.
     * @param message Optional context line above the field ("Biometric unlock
     *   failed", "Create passkey for X on Y", …). Shown only when non-blank.
     * @param onSubmit Invoked on the UI thread with the entered password when
     *   the user taps the positive button; the caller owns running the unlock
     *   on a background executor and re-showing / dismissing as needed. The
     *   dialog auto-dismisses on a non-empty submission.
     * @param onCancel Invoked when the user backs out (negative button or
     *   system back / outside tap).
     */
    fun buildPasswordDialog(
        activity: Activity,
        title: String,
        positiveLabel: String,
        message: String?,
        onSubmit: (String) -> Unit,
        onCancel: () -> Unit,
    ): AlertDialog {
        val dialogContext = ContextThemeWrapper(activity, R.style.Theme_NexxPass_UnlockDialog)
        val density = activity.resources.displayMetrics.density
        fun dp(value: Int): Int = (value * density).toInt()

        val inputLayout = LayoutInflater.from(dialogContext)
            .inflate(R.layout.unlock_password_field, null, false) as TextInputLayout
        inputLayout.hint = "Master password"
        val input = inputLayout.findViewById<TextInputEditText>(R.id.unlock_password_input)

        // AppCompat's alert dialog insets a custom view into a plain
        // FrameLayout, so wrap the field in the usual padded container.
        val container = FrameLayout(dialogContext).apply {
            setPadding(dp(24), dp(12), dp(24), 0)
            addView(
                inputLayout,
                FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.WRAP_CONTENT,
                ),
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
        // Wire the positive button manually so an empty field never dismisses
        // the dialog (the user just sees the hint, no bounce-back to a
        // half-open ceremony).
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.setOnClickListener {
                val password = input.text?.toString().orEmpty()
                if (password.isBlank()) {
                    inputLayout.error = "Enter your master password"
                    return@setOnClickListener
                }
                inputLayout.error = null
                input.text?.clear()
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
        return dialog
    }
}
