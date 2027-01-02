package com.pyynb.edu.recordmytime

import android.app.*
import android.content.*
import android.net.Uri
import android.os.Build
import org.json.JSONObject
import java.time.*

class PlannerAlarm: BroadcastReceiver() {
    companion object {
        private const val CHANNEL="planner_reminders_v1"
        private const val FIRE="com.pyynb.edu.recordmytime.PLANNER_FIRE"
        private fun prefs(c:Context)=c.getSharedPreferences("planner_alarms",Context.MODE_PRIVATE)
        private fun pending(c:Context,id:Int,day:String?=null,snooze:Boolean=false)=PendingIntent.getBroadcast(c,id,
            Intent(c,PlannerAlarm::class.java).setAction(FIRE).setData(Uri.parse(if(snooze)"planner://later/$id" else "planner://reminder/$id")).putExtra("day",day),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        private fun cancelAlarms(c:Context,id:Int) {
            val a=c.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            a.cancel(pending(c,id))
            a.cancel(pending(c,id,snooze=true))
        }
        fun refresh(c: Context) {
            // Keep the rules, including edits made while muted. Only alarms
            // and snoozes are transient; never replay reminders in the past.
            val enabled = NotificationPreferences.planner(c)
            for ((key, raw) in prefs(c).all) {
                val id = key.toIntOrNull() ?: continue
                if (!enabled) cancelAlarms(c, id)
                else if (raw is String) schedule(c, id, JSONObject(raw))
            }
            if (!enabled) {
                // Fired one-shot matrix alarms no longer have a rule.
                val nm = c.getSystemService(NotificationManager::class.java) ?: return
                for (notice in nm.activeNotifications) {
                    if (notice.tag == "planner") nm.cancel("planner", notice.id)
                }
            }
        }
        fun update(c:Context,id:Int,raw:String?):Boolean {
            val key=id.toString()
            cancelAlarms(c,id)
            (c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel("planner",id)
            if(raw==null){prefs(c).edit().remove(key).apply();return true}
            prefs(c).edit().putString(key,raw).apply()
            return schedule(c,id,JSONObject(raw))
        }
        fun later(c:Context,id:Int,day:String) {
            check(NotificationPreferences.planner(c))
            check(prefs(c).contains(id.toString()))
            val alarm=c.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val at=System.currentTimeMillis()+600000L
            val p=pending(c,id,day,true)
            if(Build.VERSION.SDK_INT<31 || alarm.canScheduleExactAlarms()){
                try { alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP,at,p);return } catch(_:SecurityException){}
            }
            alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP,at,p)
        }
        fun completed(c:Context,id:Int,day:String) {
            val raw=prefs(c).getString(id.toString(),null)?:return
            val rule=JSONObject(raw)
            if(rule.optBoolean("habit")) update(c,id,rule.put("skip",day).toString())
        }
        fun scheduledDay(rule:JSONObject, day:LocalDate):Boolean {
            val interval=rule.optInt("intervalDays").coerceIn(0,365)
            if(interval>=2) {
                val elapsed=day.toEpochDay()-LocalDate.parse(rule.getString("start")).toEpochDay()
                return elapsed>=0 && elapsed%interval==0L
            }
            val days=rule.getJSONArray("week")
            return (0 until days.length()).any{days.getInt(it)==day.dayOfWeek.value}
        }
        private fun schedule(c:Context,id:Int,r:JSONObject):Boolean {
            if (!NotificationPreferences.planner(c)) return true
            val now=ZonedDateTime.now()
            val time=LocalTime.ofSecondOfDay(r.getInt("reminder")*60L)
            val habit=r.getBoolean("habit")
            val start=LocalDate.parse(r.getString(if(habit)"start" else "due"))
            val boundary=if(habit) r.optInt("boundaryHour",0) else 0
            val today=if(now.hour<boundary) now.toLocalDate().minusDays(1) else now.toLocalDate()
            val first=if(habit && start<today)today else start
            val horizon=if(habit) r.optInt("intervalDays").coerceIn(7,365) else 0
            for(i in 0..horizon){
                val day=first.plusDays(i.toLong())
                if(habit){
                    if(r.optString("end").isNotEmpty() && day>LocalDate.parse(r.getString("end")))return true
                    if(!scheduledDay(r,day))continue
                    if(day.toString()==r.optString("skip"))continue
                }
                val deliveryDay=if(time.hour<boundary)day.plusDays(1) else day
                val at=deliveryDay.atTime(time).atZone(now.zone)
                if(!at.isAfter(now))continue
                val a=c.getSystemService(Context.ALARM_SERVICE) as AlarmManager
                val p=pending(c,id,day.toString())
                if(Build.VERSION.SDK_INT<31 || a.canScheduleExactAlarms()){
                    try{a.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP,at.toInstant().toEpochMilli(),p);return true}catch(_:SecurityException){}
                }
                a.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP,at.toInstant().toEpochMilli(),p)
                return false
            }
            return true
        }
    }
    override fun onReceive(c:Context,intent:Intent){
        if(intent.action!=FIRE){
            refresh(c)
            return
        }
        if (!NotificationPreferences.planner(c)) return
        val id=intent.data?.lastPathSegment?.toIntOrNull()?:return
        val raw=prefs(c).getString(id.toString(),null)?:return
        val r=JSONObject(raw)
        val nm=c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val builder=if(Build.VERSION.SDK_INT>=26){
            nm.createNotificationChannel(NotificationChannel(CHANNEL,"计划提醒",NotificationManager.IMPORTANCE_HIGH))
            Notification.Builder(c,CHANNEL)
        }else Notification.Builder(c)
        val now=ZonedDateTime.now()
        val day=intent.getStringExtra("day") ?: now.toLocalDate().minusDays(if(now.hour<r.optInt("boundaryHour")) 1L else 0L).toString()
        val open=if(r.getBoolean("habit")) Intent(c,HabitPopup::class.java)
            .setData(Uri.parse("planner://check/$id/$day"))
            .putExtra("id",id).putExtra("day",day)
            .putExtra("time",if(intent.data?.host=="later") now.hour*60+now.minute else r.getInt("reminder"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS)
            else Intent(c,MainActivity::class.java).setAction(MatrixWidget.OPEN)
                .putExtra("matrixAction","task:$id")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        builder.setContentIntent(PendingIntent.getActivity(c,id,open,PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        try{nm.notify("planner",id,builder.setSmallIcon(R.drawable.ic_notification).setContentTitle(r.getString("title"))
            .setContentText(if(r.getBoolean("habit"))"该打卡了" else "四象限任务到时间了").setCategory(Notification.CATEGORY_REMINDER)
            .setPriority(Notification.PRIORITY_HIGH).setAutoCancel(true).build())}catch(_:SecurityException){}
        if(intent.data?.host=="later")return
        if(r.getBoolean("habit"))schedule(c,id,r) else prefs(c).edit().remove(id.toString()).apply()
    }
}
