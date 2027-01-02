package com.pyynb.edu.recordmytime

import android.app.Activity
import android.app.AlertDialog
import android.app.PendingIntent
import android.appwidget.*
import android.content.*
import android.database.sqlite.SQLiteDatabase
import android.graphics.Color
import android.os.Bundle
import android.widget.RemoteViews
import org.json.JSONObject
import java.util.concurrent.Executors

class MatrixWidget : AppWidgetProvider() {
    override fun onUpdate(c: Context, m: AppWidgetManager, ids: IntArray) = repaint(c, ids)
    override fun onAppWidgetOptionsChanged(c: Context, m: AppWidgetManager, id: Int, opts: Bundle) = repaint(c, intArrayOf(id))
    private fun repaint(c: Context, ids: IntArray) {
        val pending = goAsync()
        render(c, ids) { pending.finish() }
    }
    override fun onDeleted(c: Context, ids: IntArray) {
        val edit = prefs(c).edit()
        ids.forEach { edit.remove(it.toString()) }
        edit.apply()
    }
    companion object {
        const val OPEN = "com.pyynb.edu.recordmytime.MATRIX"
        private val worker = Executors.newSingleThreadExecutor()
        private val quadrants = intArrayOf(R.id.matrix_q0,R.id.matrix_q1,R.id.matrix_q2,R.id.matrix_q3)
        private val rows = intArrayOf(R.id.matrix_rows0,R.id.matrix_rows1,R.id.matrix_rows2,R.id.matrix_rows3)
        fun prefs(c:Context) = c.getSharedPreferences("matrix_widgets",Context.MODE_PRIVATE)
        private data class Task(val id:Int,val q:Int,val title:String,val done:Boolean,val pin:Boolean,val due:String)
        private fun tasks(c:Context): List<Task> {
            if (ShareOcrStore.restorePending(c)) return emptyList()
            val file = c.getDatabasePath("record_my_time.db")
            if(!file.exists()) return emptyList()
            return SQLiteDatabase.openDatabase(file.path,null,SQLiteDatabase.OPEN_READONLY or SQLiteDatabase.NO_LOCALIZED_COLLATORS).use { db ->
                db.rawQuery("SELECT k.id,d.body FROM plan_keys k JOIN plan_definitions d ON d.id=k.plan_id",null).use { cursor ->
                    buildList {
                        while(cursor.moveToNext()){
                            val d = JSONObject(cursor.getString(1))
                            if(!d.optBoolean("habit")) add(Task(cursor.getInt(0),d.optInt("q"),d.optString("title"),d.optBoolean("done"),d.optBoolean("pin"),d.optString("due")))
                        }
                    }.sortedWith(compareBy<Task>{it.done}.thenByDescending{it.pin}.thenBy{it.due}.thenBy{it.id})
                }
            }
        }
        fun render(c:Context, ids:IntArray?=null, finish:()->Unit={}) {
            val app=c.applicationContext
            worker.execute {
                try {
                    val m=AppWidgetManager.getInstance(app)
                    val targets=ids ?: m.getAppWidgetIds(ComponentName(app,MatrixWidget::class.java))
                    if(targets.isNotEmpty()){
                        val data=runCatching{tasks(app)}.getOrNull()
                        for(id in targets){
                            val rv=RemoteViews(app.packageName,R.layout.matrix_widget)
                            fun click(view:RemoteViews,key:Int,action:String){
                                val intent=Intent(app,if(action=="options") MatrixOptions::class.java else MainActivity::class.java)
                                    .setAction(OPEN)
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                                    .putExtra("matrixAction",action).putExtra("widgetId",id)
                                view.setOnClickPendingIntent(key,PendingIntent.getActivity(app,"$id:$action".hashCode(),intent,PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
                            }
                            click(rv,R.id.matrix_title,"board");click(rv,R.id.matrix_add,"add");click(rv,R.id.matrix_menu,"options")
                            val opts=m.getAppWidgetOptions(id)
                            val landscape=app.resources.configuration.orientation==android.content.res.Configuration.ORIENTATION_LANDSCAPE
                            val h=opts.getInt(if(landscape) AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT else AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT,300)
                            val limit=(((h-42)/2-28)/24).coerceIn(1,12)
                            val show=prefs(app).getBoolean(id.toString(),false)
                            for(q in 0..3){
                                click(rv,quadrants[q],"quad:$q")
                                rv.removeAllViews(rows[q])
                                val visible=data.orEmpty().filter{it.q==q && (show || !it.done)}.take(limit)
                                fun row(text:String,action:String,muted:Boolean){
                                    val v=RemoteViews(app.packageName,R.layout.matrix_task)
                                    v.setTextViewText(R.id.matrix_task,text)
                                    v.setTextColor(R.id.matrix_task,Color.parseColor(if(muted) "#AAAAAA" else "#EEEEEE"))
                                    click(v,R.id.matrix_task,action)
                                    rv.addView(rows[q],v)
                                }
                                if(visible.isEmpty()) row(if(data==null) "打开查看" else "暂无任务","quad:$q",true)
                                visible.forEach{row((if(it.done) "✓ " else "")+it.title.ifBlank{"无标题"},"task:${it.id}",it.done)}
                            }
                            m.updateAppWidget(id,rv)
                        }
                    }
                } finally {finish()}
            }
        }
    }
}

class MatrixOptions: Activity() {
    override fun onCreate(state:Bundle?) {
        super.onCreate(state)
        val id=intent.getIntExtra("widgetId",-1)
        if(id<0){finish();return}
        val prefs=MatrixWidget.prefs(this)
        val show=prefs.getBoolean(id.toString(),false)
        AlertDialog.Builder(this).setTitle("四象限小部件")
            .setItems(arrayOf(if(show)"隐藏已完成任务" else "显示已完成任务","刷新小部件")){_,choice->
                if(choice==0) prefs.edit().putBoolean(id.toString(),!show).apply()
                MatrixWidget.render(this,intArrayOf(id))
                finish()
            }.setOnCancelListener{finish()}.show()
    }
}
