package com.pyynb.edu.recordmytime

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Reuse the app's HTML/Markdown and selectable PDF parsers without launching
 * an Activity, opening another database, or registering UI/sync plugins.
 * Only the serial JobService worker waits for the result. */
internal class SharedDocumentParser(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null

    fun parse(method: String, source: String): Any {
        check(Looper.myLooper() != Looper.getMainLooper())
        val done = CountDownLatch(1)
        var output: Any? = null
        main.post {
            try {
                val parser = channel ?: start()
                parser.invokeMethod(method, source, object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        output = result
                        done.countDown()
                    }
                    override fun error(code: String, message: String?, details: Any?) = done.countDown()
                    override fun notImplemented() = done.countDown()
                })
            } catch (_: Exception) {
                done.countDown()
            }
        }
        if (!done.await(90, TimeUnit.SECONDS)) {
            close()
            throw OcrTransientException("Document parser timeout")
        }
        return output ?: throw OcrTransientException("Could not parse $method")
    }

    private fun start(): MethodChannel {
        val worker = FlutterEngine(context, null, false)
        engine = worker
        val path = FlutterInjector.instance().flutterLoader().findAppBundlePath()
        worker.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(path, "parseSharedDocument"))
        return MethodChannel(worker.dartExecutor.binaryMessenger, "recordmytime/document_parser")
            .also { channel = it }
    }

    fun close() {
        main.post {
            channel = null
            engine?.destroy()
            engine = null
        }
    }
}
