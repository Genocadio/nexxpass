package com.nexxserve.nexxpass

import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log

/**
 * BroadcastReceiver triggered by AlarmManager to clear sensitive clipboard entries
 * even if the NexxPass app process was terminated by the Android OS while in the background.
 */
class ClipboardClearReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        try {
            val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
            val desc = clipboard.primaryClipDescription
            val isOurClip = desc?.label?.toString() == "NexxPass"

            if (isOurClip) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    clipboard.clearPrimaryClip()
                } else {
                    clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
                }
                Log.i(TAG, "Cleared sensitive clipboard on AlarmManager broadcast")
            } else {
                Log.d(TAG, "Clipboard clear skipped: primary clip is not NexxPass")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error clearing sensitive clipboard in receiver", e)
        }
    }

    companion object {
        private const val TAG = "NexxPass.ClipboardClearReceiver"
        const val ACTION_CLEAR_CLIPBOARD = "com.nexxserve.nexxpass.ACTION_CLEAR_CLIPBOARD"
        const val ALARM_REQUEST_CODE = 4401
    }
}
