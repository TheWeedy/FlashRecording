package com.pyynb.edu.recordmytime

import android.app.NotificationManager
import android.content.Context
import android.os.Build

/** Same legacy SharedPreferences store and keys as ReminderCategory in Dart.
 * Read on delivery too: alarms can outlive the Flutter engine or a settings change.
 */
object NotificationPreferences {
    private const val TASK = "notifications_task"
    private const val PLANNER = "notifications_planner"
    private const val BEDTIME = "notifications_bedtime"

    private fun enabled(c: Context, key: String) =
        c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getBoolean("flutter.$key", true)

    fun planner(c: Context) = enabled(c, PLANNER)
    fun bedtime(c: Context) = enabled(c, BEDTIME)

    fun refresh(c: Context, key: String) {
        when (key) {
            TASK -> if (!enabled(c, TASK)) {
                // Include untagged task reminders from earlier app versions.
                val nm = c.getSystemService(NotificationManager::class.java) ?: return
                for (notice in nm.activeNotifications) {
                    if (notice.tag == "task" || (Build.VERSION.SDK_INT >= 26 &&
                            notice.notification.channelId == "task_reminders_high_priority_v2")) {
                        nm.cancel(notice.tag, notice.id)
                    }
                }
            }
            PLANNER -> PlannerAlarm.refresh(c)
            BEDTIME -> BedtimeReminder.schedule(c, restoreNote = true)
            else -> error("Unknown notification category")
        }
    }
}
