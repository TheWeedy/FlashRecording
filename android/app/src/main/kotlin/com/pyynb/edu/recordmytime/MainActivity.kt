package com.pyynb.edu.recordmytime

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val photos by lazy { NotePhotos(this) }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == NotePhotos.REQUEST) photos.complete(resultCode, data)
        else super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onResume() {
        super.onResume()
        val state=getSharedPreferences("popup_changes",MODE_PRIVATE)
        if(state.getBoolean("changed",false)) {
            widgets?.invokeMethod("habitChanged",null)
            state.edit().remove("changed").apply()
        }
    }
    private var widgets: MethodChannel? = null
    private var pendingWidgetAction: String? = null
    private fun takeWidgetIntent(i:Intent?) {
        if(i?.action != MatrixWidget.OPEN) return
        pendingWidgetAction = i.getStringExtra("matrixAction")
        i.removeExtra("matrixAction")
    }
    override fun onNewIntent(intent:Intent) {
        super.onNewIntent(intent)
        if(intent.action == MatrixWidget.OPEN) {
            takeWidgetIntent(intent)
            widgets?.invokeMethod("available",null)
        }
    }
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        PaddleLines.register(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        takeWidgetIntent(intent)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "recordmytime/notePhotos")
            .setMethodCallHandler { call, reply ->
                if (call.method == "pick") photos.pick(reply) else reply.notImplemented()
            }
        widgets = MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"recordmytime/matrixWidget").also { channel ->
            channel.setMethodCallHandler { call,result ->
                when(call.method){
                    "consume" -> {result.success(pendingWidgetAction); pendingWidgetAction=null}
                    "refresh" -> {MatrixWidget.render(this); result.success(null)}
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.pyynb.edu.recordmytime/notification_settings",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "plannerAlarm" -> {
                    try { result.success(PlannerAlarm.update(this,call.argument<Int>("id")!!,call.argument<String>("rule"))) } catch(e:Exception){result.error("alarm",e.message,null)}
                }
                "openNotificationSettings" -> {
                    openNotificationSettings()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun openNotificationSettings() {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                .setData(Uri.parse("package:$packageName"))
        }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
    }
}
