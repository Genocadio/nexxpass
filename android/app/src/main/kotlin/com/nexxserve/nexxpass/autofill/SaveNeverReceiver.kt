package com.nexxserve.nexxpass.autofill

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.net.Uri
import android.util.Log

/**
 * The save prompt's "Never" (Android 11+): adds the page's site, or the app,
 * to the blocklist, so NexxPass neither offers nor saves anything there
 * again. The receiver is not exported and is reached only through the
 * immutable PendingIntent built here, so no other app can add entries.
 */
class SaveNeverReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val site = intent.getStringExtra(EXTRA_SITE)?.trim().orEmpty()
        if (site.isEmpty()) return
        val appContext = context.applicationContext
        val pending = goAsync()
        // The bridge answers on the platform thread, so it is never waited
        // on from here.
        Thread {
            try {
                val engine = AutofillEngineManager.obtainEngine(appContext)
                // The bridge answers with the entry it stored, cleaned the
                // app's way; the local copy takes the same entry, so a
                // locked fill on this site is skipped too even when the
                // app's screen (which refreshes the copy) is not running.
                val entry = engine?.let {
                    AutofillEngineManager.queryBridge(
                        it,
                        "blockCaptureSite",
                        mapOf<String, Any?>("site" to site),
                    ) as? String
                }
                if (!entry.isNullOrEmpty()) AutofillPrefs.addBlockedSite(appContext, entry)
                Log.i(TAG, "never: blocked=${!entry.isNullOrEmpty()}")
            } catch (e: Exception) {
                Log.w(TAG, "never: ${e.javaClass.simpleName}")
            } finally {
                pending.finish()
            }
        }.start()
    }

    companion object {
        private const val TAG = "NexxPassAutofill"
        private const val NEVER_SCHEME = "nexxpass-never"
        private const val EXTRA_SITE = "com.nexxserve.nexxpass.EXTRA_NEVER_SITE"

        fun sender(context: Context, site: String): IntentSender {
            // The site is also the intent's data, so each site gets its own
            // PendingIntent instead of one whose extra the next site replaces.
            val intent = Intent(context, SaveNeverReceiver::class.java)
                .setData(Uri.fromParts(NEVER_SCHEME, site, null))
                .putExtra(EXTRA_SITE, site)
            return PendingIntent.getBroadcast(
                context,
                0,
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            ).intentSender
        }
    }
}
