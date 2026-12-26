package com.nexxserve.nexxpass

import android.app.Activity
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.PersistableBundle
import android.os.SystemClock
import android.util.Log

/**
 * Sensitive clipboard writes and their timed clear (in-process handler plus
 * an `AlarmManager` wake-up to [ClipboardClearReceiver]), for the
 * `com.nexxserve.nexxpass/platform` channel.
 */
internal class ClipboardChannelHandler(
    private val activity: Activity,
    private val mainHandler: Handler,
) {
    private companion object {
        // Same tag as before the split, so log filters keep matching.
        const val TAG = "NexxPass.MainActivity"
    }

    private var clipboardClearRunnable: Runnable? = null

    // Writes to the clipboard with ClipDescription.EXTRA_IS_SENSITIVE so the
    // value is hidden from previews and insensitive consumers on Android 13+
    // (Google Pixel) and Samsung One UI (API 26+).
    // If [timeoutMs] is provided, schedules:
    // 1. In-process Handler callback for instant wipe while the app remains alive.
    // 2. AlarmManager exact wakeup alarm to ClipboardClearReceiver to ensure wipe
    //    even if the Android OS kills this process while backgrounded.
    fun setSensitiveClip(text: String, timeoutMs: Long? = null) {
        cancelScheduledClipboardClear()

        val clip = ClipData.newPlainText("NexxPass", text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            clip.description.extras = PersistableBundle().apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                }
                putBoolean("android.content.extra.IS_SENSITIVE", true)
            }
        }
        val clipboard = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(clip)

        if (timeoutMs != null && timeoutMs > 0) {
            val r = Runnable {
                clearSensitiveClip()
            }
            clipboardClearRunnable = r
            mainHandler.postDelayed(r, timeoutMs)

            scheduleAlarmManagerClear(timeoutMs)
        }
    }

    private fun scheduleAlarmManagerClear(timeoutMs: Long) {
        val alarmManager = activity.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        val intent = Intent(activity, ClipboardClearReceiver::class.java).apply {
            action = ClipboardClearReceiver.ACTION_CLEAR_CLIPBOARD
        }
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getBroadcast(
            activity,
            ClipboardClearReceiver.ALARM_REQUEST_CODE,
            intent,
            flags
        )
        val triggerAt = SystemClock.elapsedRealtime() + timeoutMs

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (alarmManager.canScheduleExactAlarms()) {
                    alarmManager.setExactAndAllowWhileIdle(
                        AlarmManager.ELAPSED_REALTIME_WAKEUP,
                        triggerAt,
                        pendingIntent
                    )
                } else {
                    Log.w(TAG, "Cannot schedule exact alarm (permission not granted); falling back to setAndAllowWhileIdle")
                    alarmManager.setAndAllowWhileIdle(
                        AlarmManager.ELAPSED_REALTIME_WAKEUP,
                        triggerAt,
                        pendingIntent
                    )
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                alarmManager.setExactAndAllowWhileIdle(
                    AlarmManager.ELAPSED_REALTIME_WAKEUP,
                    triggerAt,
                    pendingIntent
                )
            } else {
                alarmManager.setExact(
                    AlarmManager.ELAPSED_REALTIME_WAKEUP,
                    triggerAt,
                    pendingIntent
                )
            }
        } catch (se: SecurityException) {
            Log.w(TAG, "SecurityException scheduling exact alarm; falling back to setAndAllowWhileIdle: ${se.message}")
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    alarmManager.setAndAllowWhileIdle(
                        AlarmManager.ELAPSED_REALTIME_WAKEUP,
                        triggerAt,
                        pendingIntent
                    )
                } else {
                    alarmManager.set(
                        AlarmManager.ELAPSED_REALTIME_WAKEUP,
                        triggerAt,
                        pendingIntent
                    )
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to schedule fallback clipboard clear alarm", e)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Unexpected error scheduling clipboard clear alarm", e)
        }
    }

    private fun cancelScheduledClipboardClear() {
        clipboardClearRunnable?.let { mainHandler.removeCallbacks(it) }
        clipboardClearRunnable = null

        try {
            val alarmManager = activity.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            val intent = Intent(activity, ClipboardClearReceiver::class.java).apply {
                action = ClipboardClearReceiver.ACTION_CLEAR_CLIPBOARD
            }
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_NO_CREATE
            }
            val pendingIntent = PendingIntent.getBroadcast(
                activity,
                ClipboardClearReceiver.ALARM_REQUEST_CODE,
                intent,
                flags
            )
            if (pendingIntent != null) {
                alarmManager.cancel(pendingIntent)
                pendingIntent.cancel()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to cancel clipboard clear alarm", e)
        }
    }

    // Clears the primary clip natively using clearPrimaryClip() (API 28+).
    // This removes the clip cleanly without leaving an empty string entry
    // in Samsung One UI clipboard history or triggering an empty preview on Pixel.
    fun clearSensitiveClip() {
        cancelScheduledClipboardClear()

        try {
            val clipboard = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val desc = clipboard.primaryClipDescription
            if (desc?.label?.toString() == "NexxPass") {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    clipboard.clearPrimaryClip()
                } else {
                    clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
                }
            }
        } catch (_: Exception) {}
    }

}
