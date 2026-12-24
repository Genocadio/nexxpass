package com.nexxserve.nexxpass.autofill

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PersistableBundle
import android.os.SystemClock
import android.util.Log
import com.nexxserve.nexxpass.ClipboardClearReceiver

/**
 * Copies a 2FA code after an autofill pick, marked sensitive (hidden from
 * clipboard previews and keyboards' clipboard history), and clears it after
 * the app's clipboard timeout through [ClipboardClearReceiver], which only
 * clears a clip labelled "NexxPass", so a later copy of the person's own is
 * left alone. The same contract `MainActivity` uses for in-app copies.
 */
@androidx.annotation.RequiresApi(Build.VERSION_CODES.O)
internal object AutofillClipboard {
    private const val TAG = "AutofillClipboard"

    fun copySensitive(context: Context, text: String, clearAfterMs: Long) {
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        val clip = ClipData.newPlainText("NexxPass", text)
        clip.description.extras = PersistableBundle().apply {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
            putBoolean("android.content.extra.IS_SENSITIVE", true)
        }
        clipboard.setPrimaryClip(clip)
        if (clearAfterMs > 0) scheduleClear(context, clearAfterMs)
    }

    private fun scheduleClear(context: Context, afterMs: Long) {
        val alarm = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        val intent = Intent(context, ClipboardClearReceiver::class.java)
            .setAction(ClipboardClearReceiver.ACTION_CLEAR_CLIPBOARD)
        val pending = PendingIntent.getBroadcast(
            context,
            ClipboardClearReceiver.ALARM_REQUEST_CODE,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val at = SystemClock.elapsedRealtime() + afterMs
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !alarm.canScheduleExactAlarms()) {
                alarm.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, pending)
            } else {
                alarm.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, pending)
            }
        } catch (e: Exception) {
            Log.w(TAG, "could not schedule clipboard clear: ${e.javaClass.simpleName}")
        }
    }
}
