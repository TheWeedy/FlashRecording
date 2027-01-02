package com.pyynb.edu.recordmytime

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterActivity() {
    private val photos by lazy { NotePhotos(this) }
    private var safeOcr: SafeOcrChannel? = null
    private var nativeShareChannel: MethodChannel? = null
    private var shareReceiverRegistered = false

    private val shareUpdateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action != ShareOcrStore.ACTION_UPDATED) return
            nativeShareChannel?.invokeMethod(
                "changed",
                mapOf(
                    "id" to (intent.getStringExtra("id") ?: ""),
                    "added" to intent.getIntExtra("added", 0),
                    "failed" to intent.getIntExtra("failed", 0),
                ),
            )
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == NotePhotos.REQUEST) photos.complete(resultCode, data)
        else super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onResume() {
        super.onResume()
        val state = getSharedPreferences("popup_changes", MODE_PRIVATE)
        if (state.getBoolean("changed", false)) {
            widgets?.invokeMethod("habitChanged", null)
            state.edit().remove("changed").apply()
        }
        if (!shareReceiverRegistered) {
            val filter = IntentFilter(ShareOcrStore.ACTION_UPDATED)
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(shareUpdateReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(shareUpdateReceiver, filter)
            }
            shareReceiverRegistered = true
        }
    }

    override fun onPause() {
        if (shareReceiverRegistered) {
            runCatching { unregisterReceiver(shareUpdateReceiver) }
            shareReceiverRegistered = false
        }
        super.onPause()
    }

    private var widgets: MethodChannel? = null
    private var pendingWidgetAction: String? = null
    private fun takeWidgetIntent(i: Intent?) {
        if (i?.action != MatrixWidget.OPEN) return
        pendingWidgetAction = i.getStringExtra("matrixAction")
        i.removeExtra("matrixAction")
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == MatrixWidget.OPEN) {
            takeWidgetIntent(intent)
            widgets?.invokeMethod("available", null)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        safeOcr = SafeOcrChannel(applicationContext).also {
            it.register(flutterEngine.dartExecutor.binaryMessenger)
        }
        PaddleLines.register(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        BedtimeReminder.schedule(applicationContext)
        takeWidgetIntent(intent)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "recordmytime/notePhotos")
            .setMethodCallHandler { call, reply ->
                if (call.method == "pick") photos.pick(reply) else reply.notImplemented()
            }
        nativeShareChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "recordmytime/native_share")
            .also { channel ->
                channel.setMethodCallHandler { call, result ->
                    when (call.method) {
                        "kick" -> {
                            ShareOcrScheduler.kick(applicationContext)
                            result.success(null)
                        }
                        "retry" -> {
                            val id = call.argument<String>("id")
                            if (id.isNullOrEmpty()) {
                                result.error("share_ocr", "Missing item id", null)
                            } else if (ShareOcrStore.retryItem(applicationContext, id)) {
                                ShareOcrScheduler.kick(applicationContext)
                                result.success(null)
                            } else {
                                result.error(
                                    "restore_busy",
                                    "Restoring data or another import is running. Try again shortly.",
                                    null,
                                )
                            }
                        }
                        else -> result.notImplemented()
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "recordmytime/bedtime")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "refresh" -> {
                        BedtimeWidget.refresh(this)
                        result.success(null)
                    }
                    "get" -> result.success(BedtimeWidget.times(this))
                    "save" -> try {
                        BedtimeWidget.save(
                            this, requireNotNull(call.argument<Int>("offWork")),
                            requireNotNull(call.argument<Int>("bedtime")),
                        )
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("bedtime", e.message, null)
                    }
                    "editNote" -> {
                        startActivity(Intent(this, BedtimeNoteActivity::class.java))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        widgets = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "recordmytime/matrixWidget").also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consume" -> { result.success(pendingWidgetAction); pendingWidgetAction = null }
                    "refresh" -> { MatrixWidget.render(this); result.success(null) }
                    else -> result.notImplemented()
                }
            }
        }
        // Waiting for share writers can take seconds. Keep pause and resume
        // ordered on one engine-managed queue, off the Android UI thread.
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "recordmytime/backup", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pause" -> result.success(ShareOcrScheduler.enterMaintenance(applicationContext))
                    "resume" -> {
                        ShareOcrScheduler.exitMaintenance(applicationContext)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.pyynb.edu.recordmytime/notification_settings",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "refreshNotifications" -> {
                    try {
                        NotificationPreferences.refresh(applicationContext, call.arguments as String)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("notifications", e.message, null)
                    }
                }
                "plannerAlarm" -> {
                    try { result.success(PlannerAlarm.update(this, call.argument<Int>("id")!!, call.argument<String>("rule"))) } catch (e: Exception) { result.error("alarm", e.message, null) }
                }
                "openNotificationSettings" -> {
                    openNotificationSettings()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        nativeShareChannel?.setMethodCallHandler(null)
        nativeShareChannel = null
        safeOcr?.close()
        safeOcr = null
        super.cleanUpFlutterEngine(flutterEngine)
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
