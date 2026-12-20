package com.pyynb.edu.recordmytime

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapRegionDecoder
import android.graphics.Rect
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.FloatBuffer
import kotlin.math.roundToInt

// The detector stays in ML Kit. Re-read only the requested horizontal lines.
// A serial background queue bounds native inference to one session per batch.
object PaddleLines {
    fun register(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "recordmytime/ocr", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()).setMethodCallHandler { call, reply ->
            if (call.method != "read") {
                reply.notImplemented()
            } else {
                try {
                    val path = requireNotNull(call.argument<String>("path"))
                    val boxes = requireNotNull(call.argument<List<List<Int>>>("boxes"))
                    require(boxes.size in 1..128)
                    reply.success(read(context, path, boxes))
                } catch (e: Exception) {
                    reply.error("ocr", e.javaClass.simpleName, null)
                } catch (e: LinkageError) {
                    reply.error("runtime", "ONNX unavailable", null)
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun read(context: Context, path: String, boxes: List<List<Int>>): List<Any?> {
        val decoder = requireNotNull(BitmapRegionDecoder.newInstance(path, false))
        try {
            val env = OrtEnvironment.getEnvironment()
            val model = context.assets.open("ppocrv5_rec.onnx").use { it.readBytes() }
            return OrtSession.SessionOptions().use { options ->
                options.setIntraOpNumThreads(2)
                env.createSession(model, options).use { session ->
                    val dict = listOf("") + session.metadata.customMetadata.getValue("character")
                        .split('\n') + listOf(" ")
                    boxes.map { box ->
                        val r = Rect(box[0], box[1], box[2], box[3])
                        val pad = r.height() / 12
                        r.inset(-pad, -pad)
                        if (!r.intersect(0, 0, decoder.width, decoder.height) ||
                            r.height() < 5 || r.width() < 4 || r.width() > 32 * r.height() ||
                            r.width().toLong() * r.height() > 2000000) return@map null
                        val crop = decoder.decodeRegion(r, null) ?: return@map null
                        try {
                            predict(env, session, dict, crop)
                        } finally {
                            crop.recycle()
                        }
                    }
                }
            }
        } finally {
            decoder.recycle()
        }
    }

    private fun predict(env: OrtEnvironment, session: OrtSession, dict: List<String>,
                        crop: Bitmap): Map<String, Any>? {
        val w = (48.0 * crop.width / crop.height).roundToInt().coerceIn(1, 1536)
        val stride = maxOf(320, (w + 31) / 32 * 32)
        val scaled = Bitmap.createScaledBitmap(crop, w, 48, true)
        val pixels = IntArray(w * 48)
        scaled.getPixels(pixels, 0, w, 0, 0, w, 48)
        if (scaled !== crop) scaled.recycle()
        val plane = stride * 48
        val data = FloatArray(plane * 3)
        for (i in pixels.indices) {
            val offset = i / w * stride + i % w
            for (c in 0..2) {
                // PaddleOCR expects normalized BGR, with zero right padding.
                data[c * plane + offset] = ((pixels[i] ushr (8 * c)) and 255) / 127.5f - 1f
            }
        }
        val shape = longArrayOf(1, 3, 48, stride.toLong())
        OnnxTensor.createTensor(env, FloatBuffer.wrap(data), shape).use { input ->
            session.run(mapOf(session.inputNames.first() to input)).use { result ->
                val tensor = result[0] as OnnxTensor
                require(tensor.info.shape.last() == dict.size.toLong())
                val scores = tensor.floatBuffer
                val text = StringBuilder()
                var previous = 0
                var total = 0.0
                var count = 0
                while (scores.remaining() >= dict.size) {
                    var best = 0
                    var probability = scores.get()
                    for (i in 1 until dict.size) {
                        val p = scores.get()
                        if (p > probability) {
                            best = i
                            probability = p
                        }
                    }
                    if (best != 0 && best != previous) {
                        text.append(dict[best])
                        total += probability
                        count++
                    }
                    previous = best
                }
                return if (count == 0) null else mapOf("text" to text.toString(), "score" to total / count)
            }
        }
    }
}
