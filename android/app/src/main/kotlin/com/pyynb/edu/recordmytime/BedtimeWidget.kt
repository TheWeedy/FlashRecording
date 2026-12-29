package com.pyynb.edu.recordmytime

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.SystemClock
import android.widget.RemoteViews
import java.time.ZonedDateTime
import java.util.Locale

class BedtimeWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        refresh(context)
    }

    override fun onDisabled(context: Context) {
        context.getSystemService(AlarmManager::class.java).cancel(boundary(context))
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            CHANGE, Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_MY_PACKAGE_REPLACED,
            Intent.ACTION_LOCALE_CHANGED, AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED ->
                refresh(context)
            else -> super.onReceive(context, intent)
        }
    }

    companion object {
        private const val CHANGE = "com.pyynb.edu.recordmytime.BEDTIME_CHANGE"
        private const val LABEL_COLOR = 0xFFCBC9FF.toInt()
        private const val OVERTIME_COLOR = 0xFFFF7474.toInt()
        private const val YELLOW_3H = 0xFFFFD54F.toInt()
        private const val ORANGE_2H = 0xFFFFA726.toInt()
        private const val ORANGE_RED_1H = 0xFFFF5722.toInt()

        private fun boundary(c: Context) = PendingIntent.getBroadcast(
            c, 0, Intent(c, BedtimeWidget::class.java).setAction(CHANGE),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        private fun prefs(c: Context) =
            c.getSharedPreferences("bedtime_widget", Context.MODE_PRIVATE)

        fun times(c: Context): List<Int> = with(prefs(c)) {
            listOf(getInt("offWork", 18 * 60), getInt("bedtime", 23 * 60))
        }

        fun save(c: Context, start: Int, end: Int) {
            require(start in 0..1439 && end in 0..1439 && start != end)
            prefs(c).edit().putInt("offWork", start).putInt("bedtime", end).apply()
            refresh(c)
        }

        private fun elapsedBase(epochMillis: Long): Long =
            SystemClock.elapsedRealtime() + epochMillis - System.currentTimeMillis()

        fun refresh(c: Context) {
            BedtimeReminder.schedule(c)
            val manager = AppWidgetManager.getInstance(c)
            val ids = manager.getAppWidgetIds(ComponentName(c, BedtimeWidget::class.java))
            if (ids.isEmpty()) return
            val (start, end) = times(c)
            val now = ZonedDateTime.now()
            // SharedPreferences.getInstance() uses the legacy Flutter store.
            val late = c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getBoolean("flutter.late_rollover", false)
            val window = BedtimeWindow.at(now, start, end, if (late) 4 else 0)
            val refreshAt = BedtimeRules.nextWidgetRefresh(now, window).toInstant().toEpochMilli()
            val bedtimeEpoch = window.nextChange.toInstant().toEpochMilli()
            val stage = BedtimeRules.stage(now, window)
            val accent = when (stage) {
                BedtimeRules.STAGE_OVERTIME -> OVERTIME_COLOR
                BedtimeRules.STAGE_ORANGE_RED_1H -> ORANGE_RED_1H
                BedtimeRules.STAGE_ORANGE_2H -> ORANGE_2H
                BedtimeRules.STAGE_YELLOW_3H -> YELLOW_3H
                else -> null
            }
            val views = when (window.phase) {
                BedtimePhase.HIDDEN -> RemoteViews(c.packageName, R.layout.bedtime_empty)
                BedtimePhase.COUNTDOWN,
                BedtimePhase.OVERTIME -> RemoteViews(c.packageName, R.layout.bedtime_widget).apply {
                    val time = String.format(Locale.ROOT, "%02d:%02d", end / 60, end % 60)
                    val overtime = window.overtime
                    val label = c.getString(
                        if (overtime) R.string.bedtime_overtime else R.string.bedtime_until,
                        time,
                    )
                    setTextViewText(R.id.bedtime_label, label)
                    setTextColor(
                        R.id.bedtime_label,
                        accent ?: LABEL_COLOR,
                    )
                    setTextColor(
                        R.id.bedtime_clock,
                        accent ?: Color.WHITE,
                    )
                    // The launcher ticks the clock without waking the app every second.
                    setChronometerCountDown(R.id.bedtime_clock, !overtime)
                    val base = if (overtime) {
                        window.startedAt.toInstant().toEpochMilli()
                    } else {
                        bedtimeEpoch
                    }
                    setChronometer(R.id.bedtime_clock, elapsedBase(base), null, true)
                }
            }
            manager.updateAppWidget(ids, views)

            val alarm = c.getSystemService(AlarmManager::class.java)
            val pending = boundary(c)
            if (Build.VERSION.SDK_INT < 31 || alarm.canScheduleExactAlarms()) {
                try {
                    alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, refreshAt, pending)
                    return
                } catch (_: SecurityException) {
                    // Access may have changed since the check.
                }
            }
            alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, refreshAt, pending)
        }
    }
}
