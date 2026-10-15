package com.nexxserve.nexxpass.autofill

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.drawable.Drawable
import android.util.Log
import android.view.View
import android.widget.ImageView
import android.widget.TextView
import com.nexxserve.nexxpass.R

/**
 * The app that triggered an autofill request: its package, the label the user
 * knows it by, and its icon.
 *
 * Every confirmation this popup raises is really a statement about the
 * relationship between *that* app and a saved credential — "this login came
 * from Spotify", "match this form against example.com". Until now neither
 * popup said which app that was: a native capture (no web domain) named
 * nothing at all, and a browser capture named only the domain, so opening a
 * bank through a browser indirection looks exactly like being in the bank's
 * own app. Showing the source app is what makes the match visible.
 *
 * The identity comes from [PackageManager] and is never guessed. A package
 * that cannot be resolved keeps its own name as the label rather than having a
 * brand inferred from a label fragment — guessing is what
 * `AutofillMatchTarget.packageFor` already does for *matching*, and it is the
 * reason `docs/autofill-review.md` P1-4 calls app identity unreliable. The
 * display must not repeat the guess it is meant to clarify.
 */
data class AppIdentity(
    val packageName: String,
    val label: String,
    val icon: Drawable?,
) {
    companion object {
        private const val TAG = "AppIdentity"

        /**
         * Argument key carrying the calling package through the save pipeline
         * — into the queued capture, and therefore into the confirmation
         * payload — so the dialog can name the app that captured it.
         *
         * Display-only: the capture already carries `package`, which is
         * `AutofillMatchTarget.packageFor(...)` and is deliberately empty for
         * a web capture. This is the raw package, always present, and
         * `_saveCredential` in Dart reads its arguments by name and ignores
         * everything else.
         */
        const val ARG_SOURCE_PACKAGE = "uiSourcePackage"

        /**
         * Resolves the app behind [packageName], or `null` when there is no
         * meaningful app to name: a blank package, or our own — which would
         * only appear if a request came from inside NexxPass and would read as
         * the vault matching against itself.
         */
        fun resolve(context: Context, packageName: String): AppIdentity? {
            if (packageName.isBlank() || packageName == context.packageName) return null

            val pm = context.packageManager
            // `var`: Kotlin's definite-assignment analysis will not accept one
            // `val` assigned from both the `try` and the `catch`.
            var label: String
            var icon: Drawable?
            try {
                val info = pm.getApplicationInfo(packageName, 0)
                label = pm.getApplicationLabel(info).toString()
                icon = pm.getApplicationIcon(info)
            } catch (e: PackageManager.NameNotFoundException) {
                // Uninstalled since the capture, or never resolvable: name it
                // by its own package and fall back to Android's generic icon.
                Log.w(TAG, "Unresolved source package $packageName: ${e.message}")
                label = packageName
                icon = context.getDrawable(android.R.drawable.sym_def_app_icon)
            }
            return AppIdentity(packageName, label, icon)
        }
    }
}

/**
 * Fills the `autofill_app_identity` row with [identity], or collapses it when
 * there is no app to name so the surrounding popup never shows an empty gap.
 *
 * Shared by the save-confirmation dialog and the suggestion picker so both
 * name the app the same way.
 */
fun View.bindAppIdentity(identity: AppIdentity?) {
    if (identity == null) {
        visibility = View.GONE
        return
    }
    visibility = View.VISIBLE
    findViewById<ImageView>(R.id.autofill_app_icon).setImageDrawable(identity.icon)
    findViewById<TextView>(R.id.autofill_app_label).text = identity.label
    findViewById<TextView>(R.id.autofill_app_package).text = identity.packageName
}
