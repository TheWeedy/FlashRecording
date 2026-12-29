package com.pyynb.edu.recordmytime

import android.content.Context
import android.graphics.Point
import android.graphics.Rect
import android.net.Uri
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.japanese.JapaneseTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.util.concurrent.ConcurrentHashMap

class SafeOcrChannel(private val context: Context) : MethodChannel.MethodCallHandler {
    private val channelName = "recordmytime/share_ocr"
    private val instances = ConcurrentHashMap<String, com.google.mlkit.vision.text.TextRecognizer>()

    fun register(messenger: BinaryMessenger): MethodChannel {
        val channel = MethodChannel(messenger, channelName, StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue())
        channel.setMethodCallHandler(this)
        return channel
    }

    fun close() {
        for ((_, recognizer) in instances) runCatching { recognizer.close() }
        instances.clear()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "vision#startTextRecognizer" -> start(call, result)
                "vision#closeTextRecognizer" -> {
                    val id = call.argument<String>("id")
                    if (id != null) instances.remove(id)?.let { runCatching { it.close() } }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("native_ocr_error", e.javaClass.simpleName + ": " + (e.message ?: ""), null)
        } catch (e: LinkageError) {
            result.error("native_ocr_runtime", e.javaClass.simpleName, null)
        }
    }

    private fun start(call: MethodCall, result: MethodChannel.Result) {
        val imageData = call.argument<Map<String, Any?>>("imageData")
        val script = call.argument<Int>("script")
        val id = call.argument<String>("id")
        if (imageData == null || script == null || id == null) {
            result.error("native_ocr_args", "Missing imageData/script/id", null)
            return
        }
        val path = imageData["path"] as? String
        if (imageData["type"] != "file" || path.isNullOrEmpty()) {
            result.error("native_ocr_input", "Only file inputs are supported", null)
            return
        }
        val recognizer = synchronized(instances) {
            instances.getOrPut(id) { createRecognizer(script) }
        }
        if (recognizer == null) {
            result.error("native_ocr_script", "Unsupported script $script", null)
            return
        }
        val input = try {
            InputImage.fromFilePath(context, Uri.fromFile(File(path)))
        } catch (e: Exception) {
            result.error("native_ocr_decode", e.message, null)
            return
        }
        recognizer.process(input)
            .addOnSuccessListener { text ->
                try {
                    result.success(toJson(text))
                } catch (e: Exception) {
                    result.error("native_ocr_serialize", e.message, null)
                }
            }
            .addOnFailureListener { e -> result.error("native_ocr_failed", e.message ?: e.toString(), null) }
    }

    private fun createRecognizer(script: Int): com.google.mlkit.vision.text.TextRecognizer? = when (script) {
        0 -> TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        1 -> TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
        3 -> TextRecognition.getClient(JapaneseTextRecognizerOptions.Builder().build())
        else -> null
    }

    private fun rectJson(rect: Rect?): Map<String, Double> = mapOf(
        "left" to (rect?.left ?: 0).toDouble(),
        "top" to (rect?.top ?: 0).toDouble(),
        "right" to (rect?.right ?: 0).toDouble(),
        "bottom" to (rect?.bottom ?: 0).toDouble(),
    )

    private fun pointsJson(points: Array<Point>?): List<Map<String, Int>> =
        points?.map { mapOf("x" to it.x, "y" to it.y) } ?: emptyList()

    private fun languagesJson(value: String?): List<String> = if (value.isNullOrEmpty()) emptyList() else listOf(value)

    private fun toJson(text: Text): Map<String, Any?> = mapOf(
        "text" to text.text,
        "blocks" to text.textBlocks.map { block ->
            mapOf(
                "text" to block.text,
                "rect" to rectJson(block.boundingBox),
                "points" to pointsJson(block.cornerPoints),
                "recognizedLanguages" to languagesJson(block.recognizedLanguage),
                "confidence" to null,
                "angle" to null,
                "lines" to block.lines.map { line ->
                    mapOf(
                        "text" to line.text,
                        "rect" to rectJson(line.boundingBox),
                        "points" to pointsJson(line.cornerPoints),
                        "recognizedLanguages" to languagesJson(line.recognizedLanguage),
                        "confidence" to line.confidence?.toDouble(),
                        "angle" to line.angle?.toDouble(),
                        "elements" to line.elements.map { element ->
                            mapOf(
                                "text" to element.text,
                                "rect" to rectJson(element.boundingBox),
                                "points" to pointsJson(element.cornerPoints),
                                "recognizedLanguages" to languagesJson(element.recognizedLanguage),
                                "confidence" to element.confidence?.toDouble(),
                                "angle" to element.angle?.toDouble(),
                                "symbols" to element.symbols.map { symbol ->
                                    mapOf(
                                        "text" to symbol.text,
                                        "rect" to rectJson(symbol.boundingBox),
                                        "points" to pointsJson(symbol.cornerPoints),
                                        "recognizedLanguages" to languagesJson(symbol.recognizedLanguage),
                                        "confidence" to symbol.confidence?.toDouble(),
                                        "angle" to symbol.angle?.toDouble(),
                                    )
                                },
                            )
                        },
                    )
                },
            )
        },
    )
}
