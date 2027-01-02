package com.pyynb.edu.recordmytime

import android.app.*
import android.content.*
import android.database.sqlite.SQLiteDatabase
import android.graphics.*
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.text.TextUtils
import android.view.*
import android.widget.*
import org.json.JSONObject
import java.time.*
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeFormatterBuilder
import java.util.concurrent.Executors

class HabitPopup : Activity() {
    companion object {
        private val io=Executors.newSingleThreadExecutor()
        private val stamp=DateTimeFormatterBuilder().appendInstant(3).toFormatter()
    }
    private data class Record(val uid:String,val habit:JSONObject,val log:JSONObject) {
        private val legacy=habit.optInt("legacyGoal")
        val goal=log.optInt("target",if(!log.has("unit") && legacy>0 && log.optInt("count")>=legacy)
            legacy else habit.optInt("goal",1)).coerceAtLeast(1)
        val amount=habit.optInt("amount",1).coerceIn(1,goal)
        val unit=habit.optString("unit")
        val next get()=minOf(goal,count+amount)
        val count=log.optInt("count")
    }
    private var journal:AlertDialog?=null
    private var generation=0
    private fun dp(n:Int)=(n*resources.displayMetrics.density+.5f).toInt()
    private fun bg(hex:String,r:Int)=GradientDrawable().apply{
        setColor(Color.parseColor(hex));cornerRadius=dp(r).toFloat()
    }
    private fun label(value:String,size:Int,hex:String="#EEEEEE")=TextView(this).apply{
        text=value;textSize=size.toFloat();gravity=Gravity.CENTER
        setTextColor(Color.parseColor(hex));setTypeface(Typeface.DEFAULT,Typeface.BOLD)
    }
    private fun toast(message:String)=Toast.makeText(this,message,Toast.LENGTH_SHORT).show()
    override fun onCreate(state:Bundle?){
        super.onCreate(state)
        showCard(intent)
    }
    override fun onNewIntent(next:Intent){
        super.onNewIntent(next);setIntent(next);showCard(next)
    }
    override fun onDestroy(){generation++;journal?.dismiss();super.onDestroy()}
    private fun read(db:SQLiteDatabase,id:Int,day:String):Record {
        return db.rawQuery("""SELECT d.id,d.body,l.body FROM plan_keys k
            JOIN plan_definitions d ON k.plan_id=d.id
            LEFT JOIN plan_checkins l ON l.plan_id=d.id AND l.day=? WHERE k.id=?""",
            arrayOf(day,id.toString())).use {
            check(it.moveToFirst())
            val h=JSONObject(it.getString(1))
            check(h.getBoolean("habit") && !h.optBoolean("archived") && day>=h.getString("start") &&
                (h.optString("end").isEmpty() || day<=h.getString("end")) &&
                PlannerAlarm.scheduledDay(h,LocalDate.parse(day)))
            Record(it.getString(0),h,JSONObject(it.getString(2)?:"{}"))
        }
    }
    private fun database()=SQLiteDatabase.openDatabase(getDatabasePath("record_my_time.db").path,null,
        SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.NO_LOCALIZED_COLLATORS)
    private fun showCard(request:Intent){
        if(ShareOcrStore.restorePending(this)){toast("正在恢复数据，请稍后重试");finish();return}
        val token=++generation
        journal?.dismiss()
        val id=request.getIntExtra("id",-1)
        val day=request.getStringExtra("day")?:return finish()
        val time=request.getIntExtra("time",0)
        val root=FrameLayout(this).apply{
            fitsSystemWindows=true
            setOnClickListener{finish()}
        }
        setContentView(root)
        io.execute {
            val rec=runCatching{database().use{read(it,id,day)}}.getOrNull()
            runOnUiThread {
                if(token!=generation || isFinishing)return@runOnUiThread
                if(rec==null){toast("习惯已删除或日期已调整");finish();return@runOnUiThread}
                val card=LinearLayout(this).apply{
                    orientation=LinearLayout.VERTICAL;gravity=Gravity.CENTER_HORIZONTAL
                    background=bg("#242424",20);isClickable=true
                    setPadding(dp(18),dp(8),dp(18),dp(18))
                }
                val scroll=ScrollView(this).apply{addView(card)}
                root.addView(scroll,FrameLayout.LayoutParams(
                    (resources.displayMetrics.widthPixels-dp(20)).coerceAtMost(dp(460)),-2,Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
                ).apply{bottomMargin=dp(12)})
                scroll.alpha=0f
                scroll.translationY=dp(64).toFloat()
                scroll.animate().translationY(0f).alpha(1f).setDuration(260)
                    .setInterpolator(android.view.animation.DecelerateInterpolator()).start()
                val header=LinearLayout(this).apply{gravity=Gravity.CENTER_VERTICAL}
                val date=LocalDate.parse(day)
                val name=when(date){LocalDate.now()->"今天";LocalDate.now().minusDays(1)->"昨天";else->date.format(DateTimeFormatter.ofPattern("M月d日"))}
                val clock=LocalTime.ofSecondOfDay(time*60L).format(DateTimeFormatter.ofPattern("HH:mm"))
                header.addView(label("$name，$clock",16,"#7292FF").apply{gravity=Gravity.START or Gravity.CENTER_VERTICAL},LinearLayout.LayoutParams(0,dp(44),1f))
                header.addView(label("×",27,"#A6A6A8").apply{contentDescription="关闭";setOnClickListener{finish()}},dp(44),dp(44))
                card.addView(header,-1,-2)
                val dial=FrameLayout(this)
                var progress=rec.count.coerceIn(0,rec.goal).toFloat()/rec.goal
                val arc=object:View(this){
                    val pen=Paint(Paint.ANTI_ALIAS_FLAG).apply{style=Paint.Style.STROKE;strokeCap=Paint.Cap.ROUND;strokeWidth=dp(7).toFloat()}
                    override fun onDraw(canvas:Canvas){
                        val r=minOf(width/2f,height*.54f)-dp(6)
                        val box=RectF(width/2f-r,dp(6).toFloat(),width/2f+r,dp(6)+2*r)
                        pen.color=Color.parseColor("#404040");canvas.drawArc(box,145f,250f,false,pen)
                        if(progress>0f){pen.color=Color.parseColor("#6086FF");canvas.drawArc(box,145f,250f*progress,false,pen)}
                    }
                }
                dial.addView(arc)
                val center=LinearLayout(this).apply{orientation=LinearLayout.VERTICAL;gravity=Gravity.CENTER}
                center.addView(label(rec.habit.optString("icon","🙂"),22).apply{background=bg("#A3E996",22)},dp(40),dp(40))
                center.addView(label(rec.habit.getString("title"),15).apply{
                    maxLines=2;ellipsize=TextUtils.TruncateAt.END;setPadding(0,dp(8),0,0)
                },dp(145),-2)
                if(rec.goal>1)center.addView(label("${rec.count} / ${rec.goal} ${rec.unit}",12,"#A9BFFF"))
                dial.addView(center,FrameLayout.LayoutParams(-1,-2,Gravity.CENTER).apply{topMargin=dp(8)})
                card.addView(dial,-1,dp(175))
                val buttons=LinearLayout(this)
                val later=label("稍后提醒",16,"#CACACA").apply{background=bg("#303030",10)}
                val done=label(if(rec.count>=rec.goal)"已完成" else if(rec.goal>1)"打卡 +${rec.next-rec.count} ${rec.unit}" else "完成",16,"#7292FF").apply{background=bg("#282F40",10)}
                buttons.addView(later,LinearLayout.LayoutParams(0,dp(48),1f).apply{marginEnd=dp(10)})
                buttons.addView(done,LinearLayout.LayoutParams(0,dp(48),1f))
                card.addView(buttons,-1,-2)
                later.isEnabled=rec.count<rec.goal
                if(!later.isEnabled)later.alpha=.4f
                later.setOnClickListener{
                    runCatching{PlannerAlarm.later(this,id,day)}.onSuccess{toast("已设置 10 分钟后提醒");finish()}.onFailure{toast("提醒已失效，请在应用中检查")}
                }
                fun save(note:String?,mood:Int?){
                    later.isEnabled=false;done.isEnabled=false
                    io.execute{
                        val result=runCatching{write(id,day,rec,note,mood)}
                        runOnUiThread{
                            if(generation!=token || isFinishing)return@runOnUiThread
                            if(result.isSuccess){
                                val count=rec.next
                                done.text=if(count>=rec.goal)"✓ 已完成" else "✓ 已打卡"
                                if(rec.goal>1)(center.getChildAt(2) as TextView).text="$count / ${rec.goal} ${rec.unit}"
                                android.animation.ValueAnimator.ofFloat(progress,count.toFloat()/rec.goal).apply{
                                    duration=360
                                    addUpdateListener{
                                        progress=it.animatedValue as Float
                                        arc.invalidate()
                                    }
                                    start()
                                }
                                center.scaleX=.88f
                                center.scaleY=.88f
                                center.animate().scaleX(1f).scaleY(1f).setDuration(320)
                                    .setInterpolator(android.view.animation.OvershootInterpolator()).start()
                                scroll.animate().setStartDelay(520).setDuration(180)
                                    .translationY(dp(64).toFloat()).alpha(0f)
                                    .withEndAction{if(token==generation && !isFinishing)finish()}.start()
                            }
                            else{toast("记录已变化或保存失败，请重新查看");showCard(request)}
                        }
                    }
                }
                done.setOnClickListener{
                    if(rec.count>=rec.goal)finish()
                    else if(rec.next==rec.goal && rec.habit.optBoolean("askLog"))ask(rec,::save)
                    else save(null,null)
                }
            }
        }
    }
    private fun ask(rec:Record,save:(String?,Int?)->Unit){
        val body=LinearLayout(this).apply{orientation=LinearLayout.VERTICAL;setPadding(dp(16),0,dp(16),0)}
        val faces=LinearLayout(this)
        var mood=rec.log.optInt("mood",-1)
        fun highlight(){for(i in 0 until faces.childCount)faces.getChildAt(i).alpha=if(mood<0||i==mood)1f else .4f}
        listOf("😢","🙁","😐","🙂","😄").forEachIndexed{i,face->
            faces.addView(label(face,22).apply{setOnClickListener{mood=if(mood==i)-1 else i;highlight()}},LinearLayout.LayoutParams(0,dp(48),1f))
        }
        highlight()
        val note=EditText(this).apply{hint="记录一下心得吧";setText(rec.log.optString("note"));maxLines=5}
        body.addView(faces);body.addView(note)
        journal=AlertDialog.Builder(this).setTitle("打卡日志").setView(body).setNegativeButton("取消",null)
            .setPositiveButton("保存"){_,_->save(note.text.toString(),mood)}.show()
    }
    private fun write(id:Int,day:String,old:Record,note:String?,mood:Int?){
        check(!ShareOcrStore.restorePending(this)) { "正在恢复数据，请稍后重试" }
        check(ShareOcrWriteGate.beginWrite()) { "正在恢复数据，请稍后重试" }
        try {
            database().use{db->
                db.beginTransaction()
                try{
                    val current=read(db,id,day)
                    check(current.uid==old.uid && current.count==old.count && current.goal==old.goal && current.amount==old.amount && current.unit==old.unit && current.count<current.goal)
                    val log=current.log.put("count",current.next).put("unit",current.unit)
                    if(current.next==current.goal)log.put("target",current.goal)
                    if(note!=null)log.put("note",note) else if(!log.has("note"))log.put("note","")
                    if(mood!=null){if(mood<0)log.remove("mood") else log.put("mood",mood)}
                    val key="${current.uid}:$day"
                    db.delete("deleted_records","record_key=?",arrayOf("planner_checkin:$key"))
                    db.execSQL("INSERT OR REPLACE INTO plan_checkins(id,plan_id,day,body,updated_at) VALUES(?,?,?,?,?)",
                        arrayOf(key,current.uid,day,log.toString(),stamp.format(Instant.now())))
                    db.setTransactionSuccessful()
                }finally{db.endTransaction()}
            }
            getSharedPreferences("popup_changes",MODE_PRIVATE).edit().putBoolean("changed",true).apply()
            if(old.next==old.goal)runCatching{PlannerAlarm.completed(this,id,day)}
        } finally {
            ShareOcrWriteGate.endWrite()
        }
    }
}
