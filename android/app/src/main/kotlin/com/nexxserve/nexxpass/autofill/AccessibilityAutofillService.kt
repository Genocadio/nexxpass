package com.nexxserve.nexxpass.autofill

import android.accessibilityservice.AccessibilityService
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent

/**
 * Fill fallback for apps the autofill service cannot see.
 *
 * `AutofillService` only receives what the app exposes as virtual views. An app
 * that draws its own form — a canvas, a Compose/WebView hybrid, a game — offers
 * the framework nothing, and the user gets no dropdown at all. The accessibility
 * tree does describe those fields, so this service watches for a form, notes
 * where its fields are, and offers the same record picker the autofill path
 * uses.
 *
 * ## What this deliberately does not do
 *
 * It never reads a field's contents, never screenshots, and never decides which
 * record to fill on its own: the user always picks from the vault, and only then
 * is a value written. It also does nothing while NexxPass itself is in the
 * foreground, so it cannot observe its own vault.
 */
class AccessibilityAutofillService : AccessibilityService() {

    /** When the currently offered form was detected. */
    private var detectedAt = 0L

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        createChannel()
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        AccessibilityFormQueue.clear()
        super.onDestroy()
    }

    override fun onUnbind(intent: Intent?): Boolean {
        if (instance === this) instance = null
        AccessibilityFormQueue.clear()
        return super.onUnbind(intent)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val pkg = event?.packageName?.toString() ?: return
        if (pkg == SELF_PACKAGE) return
        if (event.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
            event.eventType != AccessibilityEvent.TYPE_VIEW_FOCUSED
        ) {
            return
        }
        val root = rootInActiveWindow ?: return
        val snapshot = AccessibilitySnapshotReader.snapshot(root) ?: return
        val form = AccessibilityFormParser.parse(snapshot, pkg)
        if (form == null) {
            AccessibilityFormQueue.clear()
            return
        }
        val sameForm = AccessibilityFormQueue.peek() == form
        AccessibilityFormQueue.publish(form)
        detectedAt = System.currentTimeMillis()
        if (!sameForm) {
            // A first offer per form only: re-posting on every keystroke would
            // make the notification vibrate continuously while the user types.
            offer(form)
        }
    }

    override fun onInterrupt() {
        AccessibilityFormQueue.clear()
    }

    private fun offer(form: AccessibilityForm) {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (System.currentTimeMillis() - detectedAt > FORM_TTL_MS) return
        val noun = if (form.formKind == "card") "card" else "login"
        val notification = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("NexxPass can fill this $noun")
            .setContentText("Tap to choose from your vault")
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setOngoing(false)
            .setAutoCancel(true)
            .setContentIntent(pickerIntent(form))
            .build()
        manager.notify(NOTIFICATION_ID, notification)
    }
    private fun pickerIntent(form: AccessibilityForm): PendingIntent {
        val intent = Intent(this, AutofillSearchActivity::class.java).apply {
            putExtra(AutofillSearchActivity.EXTRA_ACCESSIBILITY_PICK, true)
            putExtra(AutofillSearchActivity.EXTRA_ACCESSIBILITY_FORM, form.formKind)
            putExtra(AutofillSearchActivity.EXTRA_ACCESSIBILITY_PACKAGE, form.packageName)
            // The picker activity is exported so the framework's PendingIntent
            // can reach it, which also means any app can launch it. A random
            // token only this process knows is what tells a genuine pick apart
            // from a forged one.
            putExtra(AutofillSearchActivity.EXTRA_ACCESSIBILITY_TOKEN, currentToken())
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return PendingIntent.getActivity(
            this,
            form.packageName.hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    PendingIntent.FLAG_IMMUTABLE
                } else {
                    0
                },
        )
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                "Autofill offer",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Offers to fill a form NexxPass cannot see through autofill"
                setShowBadge(false)
            }
        )
    }

    companion object {
        private const val TAG = "AccessibilityFill"
        private const val CHANNEL_ID = "nexxpass_accessibility_fill"
        private const val NOTIFICATION_ID = 4201

        /**
         * How long a detected form stays offerable. Long enough for the user to
         * tap the notification and pick a record; short enough that a form left
         * open overnight is not filled against a layout that has since changed.
         */
        private const val FORM_TTL_MS = 5 * 60 * 1000L

        /**
         * The app's own package. A11y events for NexxPass arrive here too, and
         * reacting to them would mean the fallback watching the vault screens
         * that list every record it holds.
         */
        const val SELF_PACKAGE = "com.nexxserve.nexxpass"

        /**
         * The running service, for the picker to write through.
         *
         * The service instance is the only thing that can hold live
         * `AccessibilityNodeInfo` handles, and the picker is a separate
         * activity, so the two have to meet somewhere. Holding the instance
         * rather than the node is the part that matters: nodes are re-acquired
         * per fill, so nothing here keeps a stale handle alive.
         */
        @Volatile
        private var instance: AccessibilityAutofillService? = null

        @Volatile
        private var token: String? = null

        /** The running service, or null when the user has not granted it. */
        fun current(): AccessibilityAutofillService? = instance

        /**
         * A per-process nonce proving a pick came from this service.
         *
         * Random rather than fixed: the activity is exported, so a fixed value
         * would be a constant that any app could read out of the source and
         * replay to list the vault.
         */
        fun currentToken(): String = token ?: java.util.UUID.randomUUID()
            .toString()
            .also { token = it }

        /**
         * Whether the user has already granted this service. The picker uses it
         * to explain itself rather than silently doing nothing.
         */
        fun isEnabled(context: Context): Boolean {
            val enabled = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            ).orEmpty()
            return enabled.split(':').any {
                it.endsWith("/${AccessibilityAutofillService::class.java.name}", ignoreCase = true)
            }
        }
    }
}
