package com.pyynb.edu.recordmytime

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import java.time.ZonedDateTime

class BedtimeReminder : BroadcastReceiver() {
    companion object {
        const val ACTION_FIRE = "com.pyynb.edu.recordmytime.BEDTIME_REMINDER_FIRE"
        const val ACTION_NOTE_EXPIRE = "com.pyynb.edu.recordmytime.BEDTIME_NOTE_EXPIRE"
        const val NOTE_NOTIFICATION_ID = 6590
        private const val REMINDER_CHANNEL = "bedtime_reminders_v1"
        private const val NOTE_CHANNEL = "bedtime_note_ongoing_v1"
        private const val PREFS = "bedtime_widget"
        private const val NOTE_EXPIRE_REQUEST = 6591

        private fun prefs(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        fun schedule(c: Context, restoreNote: Boolean = false) {
            val alarm = c.getSystemService(AlarmManager::class.java) ?: return
            val enabled = NotificationPreferences.bedtime(c)
            if (enabled) {
                val bedtime = BedtimeWidget.times(c).last()
                for (slot in BedtimeRules.reminderSlots(ZonedDateTime.now(), bedtime)) {
                    val pending = reminderPending(c, slot.hours)
                    atExactOrFallback(alarm, slot.triggerAt.toInstant().toEpochMilli(), pending)
                }
            } else {
                val nm = c.getSystemService(NotificationManager::class.java)
                for (hours in 1..3) {
                    alarm.cancel(reminderPending(c, hours))
                    nm?.cancel(6500 + hours)
                }
                nm?.cancel(NOTE_NOTIFICATION_ID)
            }
            // A muted note still expires at its original cutoff.
            val p = prefs(c)
            if (p.getBoolean("note_active", false)) {
                val endEpoch = p.getLong("note_end_epoch", 0L)
                if (endEpoch <= System.currentTimeMillis()) {
                    expireNote(c)
                } else {
                    atExactOrFallback(alarm, endEpoch, noteExpirePending(c))
                    if (enabled && restoreNote) showNoteNotification(c)
                }
            } else {
                alarm.cancel(noteExpirePending(c))
            }
        }

        fun setNote(c: Context, text: String, endMinute: Int, endEpoch: Long, active: Boolean) {
            require(endMinute in 0..1439)
            prefs(c).edit()
                .putString("note_text", text)
                .putInt("note_end_minute", endMinute)
                .putLong("note_end_epoch", endEpoch)
                .putBoolean("note_active", active)
                .apply()
            val alarm = c.getSystemService(AlarmManager::class.java)
            if (active) {
                showNoteNotification(c)
                if (alarm != null) {
                    atExactOrFallback(alarm, endEpoch, noteExpirePending(c))
                }
            } else {
                alarm?.cancel(noteExpirePending(c))
                (c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                    .cancel(NOTE_NOTIFICATION_ID)
            }
        }

        fun expireNote(c: Context) {
            prefs(c).edit().putBoolean("note_active", false).apply()
            (c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .cancel(NOTE_NOTIFICATION_ID)
        }

        fun noteText(c: Context) = prefs(c).getString("note_text", "").orEmpty()
        fun noteEndMinute(c: Context) = prefs(c).getInt("note_end_minute", 120)
        fun noteEndEpoch(c: Context) = prefs(c).getLong("note_end_epoch", 0L)
        fun noteActive(c: Context) = prefs(c).getBoolean("note_active", false)

        private fun reminderPending(c: Context, hours: Int) = PendingIntent.getBroadcast(
            c, 6300 + hours,
            Intent(c, BedtimeReminder::class.java)
                .setAction(ACTION_FIRE)
                .setData(Uri.parse("bedtime://reminder/$hours"))
                .putExtra("hours", hours),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        private fun noteExpirePending(c: Context) = PendingIntent.getBroadcast(
            c, NOTE_EXPIRE_REQUEST,
            Intent(c, BedtimeReminder::class.java)
                .setAction(ACTION_NOTE_EXPIRE)
                .setData(Uri.parse("bedtime://note_expire")),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        private fun atExactOrFallback(alarm: AlarmManager, atEpochMs: Long, pending: PendingIntent) {
            if (Build.VERSION.SDK_INT < 31 || alarm.canScheduleExactAlarms()) {
                try {
                    alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atEpochMs, pending)
                    return
                } catch (_: SecurityException) {
                }
            }
            alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atEpochMs, pending)
        }

        private fun ensureChannels(c: Context, nm: NotificationManager) {
            if (Build.VERSION.SDK_INT < 26) return
            nm.createNotificationChannel(
                NotificationChannel(REMINDER_CHANNEL, c.getString(R.string.bedtime_reminder_channel),
                    NotificationManager.IMPORTANCE_HIGH).apply {
                    enableVibration(true)
                }
            )
            nm.createNotificationChannel(
                NotificationChannel(NOTE_CHANNEL, c.getString(R.string.bedtime_note_channel),
                    NotificationManager.IMPORTANCE_LOW).apply {
                    setSound(null, null)
                    enableVibration(false)
                }
            )
        }

        private fun noteActivityIntent(c: Context, hours: Int = 0) = Intent(c, BedtimeNoteActivity::class.java)
            .setData(Uri.parse(if (hours > 0) "bedtime://note/$hours" else "bedtime://note_edit"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)

        private fun showReminderNotification(c: Context, hours: Int) {
            if (!NotificationPreferences.bedtime(c)) return
            val nm = c.getSystemService(NotificationManager::class.java) ?: return
            ensureChannels(c, nm)
            val text = c.getString(R.string.bedtime_reminder_text, hours)
            val pi = PendingIntent.getActivity(
                c, 6400 + hours, noteActivityIntent(c, hours),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(c, REMINDER_CHANNEL)
                else Notification.Builder(c)
            val notification = builder
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(c.getString(R.string.bedtime_name))
                .setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText(text))
                .setCategory(Notification.CATEGORY_REMINDER)
                .setPriority(Notification.PRIORITY_HIGH)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setAutoCancel(true)
                .setContentIntent(pi)
                .build()
            try {
                nm.notify(6500 + hours, notification)
            } catch (_: SecurityException) {
            }
        }

        fun showNoteNotification(c: Context) {
            if (!NotificationPreferences.bedtime(c)) return
            val nm = c.getSystemService(NotificationManager::class.java) ?: return
            ensureChannels(c, nm)
            val text = noteText(c).trim().ifEmpty { c.getString(R.string.bedtime_note_empty) }
            val pi = PendingIntent.getActivity(
                c, 6410, noteActivityIntent(c),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(c, NOTE_CHANNEL)
                else Notification.Builder(c)
            val notification = builder
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(c.getString(R.string.bedtime_note_title))
                .setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText(text))
                .setCategory(Notification.CATEGORY_STATUS)
                .setPriority(Notification.PRIORITY_LOW)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setOngoing(true)
                .setAutoCancel(false)
                .setOnlyAlertOnce(true)
                .setContentIntent(pi)
                .build()
            try {
                nm.notify(NOTE_NOTIFICATION_ID, notification)
            } catch (_: SecurityException) {
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_FIRE -> {
                val hours = intent.getIntExtra("hours", 0)
                if (hours in 1..3) showReminderNotification(context, hours)
                schedule(context)
            }
            ACTION_NOTE_EXPIRE -> expireNote(context)
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_MY_PACKAGE_REPLACED ->
                schedule(context, restoreNote = intent.action == Intent.ACTION_BOOT_COMPLETED)
        }
    }
}
