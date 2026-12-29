package com.pyynb.edu.recordmytime

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import androidx.exifinterface.media.ExifInterface
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

class OcrTransientException(message: String, cause: Throwable? = null) : Exception(message, cause)
class OcrCancelledException : Exception("OCR cancelled")

class NativeOcrEngine {
    private val chinese: com.google.mlkit.vision.text.TextRecognizer by lazy {
        TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
    }
    private val latin: com.google.mlkit.vision.text.TextRecognizer by lazy {
        TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    }

    data class Line(
        val text: String,
        val left: Float,
        val top: Float,
        val right: Float,
        val bottom: Float,
    ) {
        val height: Float get() = max(1f, bottom - top)
    }

    data class ImageResult(
        val parts: List<String>,
        val width: Int,
        val height: Int,
        val tileCount: Int,
        val engine: String,
    ) {
        val hasText: Boolean get() = parts.isNotEmpty()
    }

    data class PdfResult(
        val pageSections: List<String>,
        val plainParts: List<String>,
        val pageCount: Int,
        val failures: List<String>,
        val width: Int,
        val height: Int,
    ) {
        val hasText: Boolean get() = plainParts.isNotEmpty()
    }

    fun close() {
        runCatching { chinese.close() }
        runCatching { latin.close() }
    }

    fun recognizeImage(context: Context, file: File): ImageResult {
        val started = System.currentTimeMillis()
        val decoded = decodeUpright(file)
        if (decoded == null) {
            val raw = recognizeUriDirect(context, file)
            if (raw.isNotEmpty()) return ImageResult(listOf(raw), 0, 0, 1, "ML Kit (file fallback)")
            throw OcrTransientException("Could not decode image: ${file.name}")
        }
        try {
            val result = recognizeBitmap(decoded)
            return ImageResult(result.parts, decoded.width, decoded.height, result.tileCount, "${result.engine} (${System.currentTimeMillis() - started} ms)")
        } finally {
            decoded.recycle()
        }
    }

    private fun recognizeBitmap(bmp: Bitmap): TileRun {
        val first = runTiles(bmp)
        if (first.parts.isNotEmpty()) return first
        if (first.hadFailure) throw OcrTransientException(first.errors.joinToString(" | ").take(300))
        val enhanced = enhanceContrast(bmp) ?: return TileRun(emptyList(), first.tileCount, "ML Kit", false, emptyList())
        try {
            val second = runTiles(enhanced, singlePassFull = true)
            if (second.parts.isNotEmpty()) {
                return TileRun(second.parts, first.tileCount, "ML Kit (contrast)", second.hadFailure, second.errors)
            }
            if (second.hadFailure) throw OcrTransientException(second.errors.joinToString(" | ").take(300))
            return TileRun(emptyList(), first.tileCount, "ML Kit", false, emptyList())
        } finally {
            if (enhanced !== bmp) enhanced.recycle()
        }
    }

    private class Tile(val bitmap: Bitmap, val top: Int, val scale: Float)

    private class TileRun(
        val parts: List<String>,
        val tileCount: Int,
        val engine: String,
        val hadFailure: Boolean,
        val errors: List<String>,
    ) {
        val hasText: Boolean get() = parts.isNotEmpty()
    }

    private fun runTiles(source: Bitmap, singlePassFull: Boolean = false): TileRun {
        val w = source.width
        val h = source.height
        if (w <= 0 || h <= 0) return TileRun(emptyList(), 0, "ML Kit", true, listOf("empty bitmap"))
        val isLong = !singlePassFull && (h > 4096 || h.toDouble() / w > 4.0)
        var scale = 1f
        if (w < 800 && h >= w && h <= w * 5) scale = min(2f, 1080f / w)
        scale = min(scale, 2560f / w)
        if (singlePassFull) scale = min(scale, 4096f / h)

        val tiles = mutableListOf<Tile>()
        if (!isLong && scale == 1f) {
            tiles.add(Tile(source, 0, 1f))
        } else {
            val tileSrcHeight = (2400f / scale).roundToInt().coerceIn(256, h)
            val overlapSrc = (200f / scale).roundToInt().coerceIn(32, max(32, tileSrcHeight / 3))
            var top = 0
            while (top < h) {
                val sh = min(tileSrcHeight, h - top)
                var slice = Bitmap.createBitmap(source, 0, top, w, sh)
                val tw = (w * scale).roundToInt().coerceAtLeast(1)
                val th = (sh * scale).roundToInt().coerceAtLeast(1)
                if (tw != slice.width || th != slice.height) {
                    val resized = Bitmap.createScaledBitmap(slice, tw, th, true)
                    if (resized !== slice) slice.recycle()
                    slice = resized
                }
                tiles.add(Tile(slice, top, scale))
                if (top + sh >= h) break
                top += tileSrcHeight - overlapSrc
            }
        }

        val chineseLines = mutableListOf<Line>()
        val latinLines = mutableListOf<Line>()
        val rawChineseByTile = sortedMapOf<Int, String>()
        val rawLatinByTile = sortedMapOf<Int, String>()
        val tileHasChinese = mutableSetOf<Int>()
        val errors = mutableListOf<String>()
        var chineseFailures = 0
        var latinFailures = 0

        try {
            for ((index, tile) in tiles.withIndex()) {
                val input = InputImage.fromBitmap(tile.bitmap, 0)
                try {
                    val text = Tasks.awaitCompat(chinese.process(input), 60)
                    val raw = text.text.trim()
                    if (hasLettersOrDigits(raw)) rawChineseByTile[index] = raw
                    val found = extractLines(text, tile, chineseLines)
                    if (found > 0) tileHasChinese.add(index)
                } catch (e: Exception) {
                    chineseFailures++
                    errors.add("zh tile $index: ${e.javaClass.simpleName}")
                }
            }
            for ((index, tile) in tiles.withIndex()) {
                val input = InputImage.fromBitmap(tile.bitmap, 0)
                try {
                    val text = Tasks.awaitCompat(latin.process(input), 60)
                    val raw = text.text.trim()
                    if (hasLettersOrDigits(raw)) rawLatinByTile[index] = raw
                    val found = extractLines(text, tile, latinLines)
                    if (found > 0 && chineseLines.isEmpty()) tileHasChinese.add(index)
                } catch (e: Exception) {
                    latinFailures++
                    errors.add("en tile $index: ${e.javaClass.simpleName}")
                }
            }
        } finally {
            for (tile in tiles) {
                if (tile.bitmap !== source) tile.bitmap.recycle()
            }
        }

        val merged = mutableListOf<Line>()
        val sortedChinese = chineseLines.sortedWith(compareBy({ it.top }, { it.left }))
        for (line in sortedChinese) {
            if (merged.none { overlaps(it, line, .45f, .6f) && similarText(it.text, line.text) }) {
                merged.add(line)
            }
        }
        val chineseWasEmpty = merged.isEmpty()
        for (line in latinLines.sortedWith(compareBy({ it.top }, { it.left }))) {
            val overlap = merged.firstOrNull { overlaps(it, line, .45f, .55f) }
            if (overlap != null) {
                if (!chineseWasEmpty) continue
            }
            if (!chineseWasEmpty && !usefulLatin(line.text)) continue
            if (merged.none { overlaps(it, line, .45f, .6f) && similarText(it.text, line.text) }) {
                merged.add(line)
            }
        }

        val parts = paragraphs(merged, w).toMutableList()
        if (parts.isEmpty() || tileCountMissingRaw(tiles.size, tileHasChinese, rawChineseByTile, rawLatinByTile)) {
            val rawParts = mutableListOf<Pair<Int, String>>()
            for (index in 0 until tiles.size) {
                if (tileHasChinese.contains(index)) continue
                val raw = (rawChineseByTile[index] ?: rawLatinByTile[index])?.trim().orEmpty()
                if (hasLettersOrDigits(raw)) rawParts.add(index to raw)
            }
            if (parts.isEmpty() && rawParts.isNotEmpty()) {
                return TileRun(rawParts.sortedBy { it.first }.map { it.second }.distinct(), tiles.size, "ML Kit", false, errors)
            }
            if (rawParts.isNotEmpty()) {
                val combined = parts.toMutableList()
                for ((_, raw) in rawParts.sortedBy { it.first }) {
                    val compact = raw.replace(Regex("\\s+"), " ").trim()
                    if (combined.none { it.replace(Regex("\\s+"), " ").contains(compact.take(30)) && compact.length >= 8 }) {
                        combined.add(compact)
                    }
                }
                return TileRun(combined, tiles.size, "ML Kit", false, errors)
            }
        }
        val allFailed = chineseFailures == tiles.size && latinFailures == tiles.size
        return TileRun(parts, tiles.size, "ML Kit", allFailed, errors)
    }

    private fun tileCountMissingRaw(size: Int, covered: Set<Int>, zh: Map<Int, String>, en: Map<Int, String>): Boolean {
        for (i in 0 until size) if (!covered.contains(i) && (zh.containsKey(i) || en.containsKey(i))) return true
        return false
    }

    private fun extractLines(text: Text, tile: Tile, into: MutableList<Line>): Int {
        var count = 0
        for (block in text.textBlocks) {
            for (line in block.lines) {
                val cleaned = line.text.replace(Regex("\\s+"), " ").trim()
                if (cleaned.isEmpty()) continue
                val r = line.boundingBox
                val left = (r?.left ?: 0) / tile.scale
                val top = tile.top + (r?.top ?: 0) / tile.scale
                val right = (r?.right ?: 0) / tile.scale
                val bottom = tile.top + (r?.bottom ?: 0) / tile.scale
                into.add(Line(cleaned, left, top, max(left + 1f, right), max(top + 1f, bottom)))
                count++
            }
        }
        return count
    }

    private fun recognizeUriDirect(context: Context, file: File): String {
        return try {
            val input = InputImage.fromFilePath(context, Uri.fromFile(file))
            val zh = Tasks.awaitCompat(chinese.process(input), 60).text.trim()
            if (hasLettersOrDigits(zh)) zh else Tasks.awaitCompat(latin.process(input), 60).text.trim()
        } catch (_: Exception) {
            ""
        }
    }

    fun recognizePdf(file: File, isCancelled: () -> Boolean): PdfResult {
        val sections = mutableListOf<String>()
        val plainParts = mutableListOf<String>()
        val failures = mutableListOf<String>()
        var pageCount = 0
        var width = 0
        var height = 0
        val pfd = try {
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        } catch (e: Exception) {
            throw OcrTransientException("Cannot open PDF", e)
        }
        pfd.use { fd ->
            val renderer = try {
                PdfRenderer(fd)
            } catch (e: Exception) {
                throw OcrTransientException("Cannot render PDF", e)
            }
            renderer.use { pdf ->
                pageCount = pdf.pageCount
                if (pageCount == 0) throw OcrTransientException("PDF has no pages")
                val maxPages = min(pageCount, 60)
                for (number in 1..maxPages) {
                    if (isCancelled()) throw OcrCancelledException()
                    val page = pdf.openPage(number)
                    var bmp: Bitmap? = null
                    try {
                        val scale = pdfRenderScale(page.width, page.height)
                        width = max(1, (page.width * scale).roundToInt())
                        height = max(1, (page.height * scale).roundToInt())
                        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                        Canvas(bitmap).drawColor(Color.WHITE)
                        bmp = bitmap
                        page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        val result = recognizeBitmap(bitmap)
                        val text = result.parts.joinToString("\n\n").trim()
                        val body = if (result.hasText) text else "No text was recognized on this page."
                        sections.add("## Page $number\n\n$body")
                        if (result.hasText) plainParts.add(text)
                    } catch (e: OcrCancelledException) {
                        throw e
                    } catch (e: Exception) {
                        failures.add("page $number: ${e.javaClass.simpleName}")
                        sections.add("## Page $number\n\nText recognition failed on this page.")
                    } finally {
                        runCatching { page.close() }
                        bmp?.recycle()
                    }
                }
            }
        }
        if (plainParts.isEmpty() && failures.isNotEmpty()) {
            throw OcrTransientException("PDF OCR failed: ${failures.first()}")
        }
        return PdfResult(sections, plainParts, pageCount, failures, width, height)
    }

    private fun pdfRenderScale(width: Int, height: Int): Double {
        if (width <= 0 || height <= 0) return 2.0
        return min(4.0, min(3600.0 / max(width, height), sqrt(9000000.0 / (width.toDouble() * height))))
            .coerceAtLeast(1.5)
    }

    private fun decodeUpright(file: File): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) > 5000 ||
            bounds.outWidth.toLong() * bounds.outHeight.toLong() / ((sample * 2L) * (sample * 2L)) > 32_000_000L) {
            sample *= 2
        }
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val raw = BitmapFactory.decodeFile(file.absolutePath, opts) ?: return null
        val rotation = runCatching {
            ExifInterface(file.absolutePath).rotationDegrees
        }.getOrDefault(0)
        if (rotation == 0) return raw
        val matrix = Matrix().apply { postRotate(rotation.toFloat()) }
        val rotated = Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, matrix, true)
        if (rotated !== raw) raw.recycle()
        return rotated
    }

    private fun enhanceContrast(source: Bitmap): Bitmap? {
        val targetW = when {
            source.width < 1200 -> 1400
            source.width > 2400 -> 2000
            else -> source.width
        }.coerceAtMost((4096f * source.width / max(1, source.height)).roundToInt())
        val targetH = (targetW.toFloat() * source.height / source.width).roundToInt().coerceAtLeast(1)
        val scaled = if (targetW == source.width && targetH == source.height) {
            source.copy(Bitmap.Config.ARGB_8888, false)
        } else {
            Bitmap.createScaledBitmap(source, targetW, targetH, true)
        } ?: return null
        val contrast = 1.4f
        val offset = (-0.5f * (contrast - 1f) * 255f).toInt() + 12
        val cm = ColorMatrix(floatArrayOf(
            contrast, 0f, 0f, 0f, offset.toFloat(),
            0f, contrast, 0f, 0f, offset.toFloat(),
            0f, 0f, contrast, 0f, offset.toFloat(),
            0f, 0f, 0f, 1f, 0f,
        ))
        val paint = Paint().apply { colorFilter = ColorMatrixColorFilter(cm) }
        val out = Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888)
        Canvas(out).apply {
            drawColor(Color.WHITE)
            drawBitmap(scaled, 0f, 0f, paint)
        }
        if (scaled !== source) scaled.recycle()
        return out
    }

    companion object {
        private val whitespace = Regex("\\s+")
        private val alnum = Regex("[\\p{L}\\p{N}]", RegexOption.IGNORE_CASE)

        fun isoNow(): String = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS", Locale.ROOT).format(Date())

        fun preview(value: String): String {
            val compact = value.replace(whitespace, " ").trim()
            return if (compact.length <= 180) compact else "${compact.substring(0, 180)}..."
        }

        fun quote(value: String): String = JSONObject.quote(value)

        fun hasLettersOrDigits(value: String): Boolean = value.any { it.isLetterOrDigit() }

        fun joinLines(previous: String, current: String): String {
            val left = previous.trimEnd()
            val right = current.trimStart()
            if (left.isEmpty()) return right
            if (right.isEmpty()) return left
            if (left.endsWith('-') && left.lastOrNull()?.let { it in 'a'..'z' || it in 'A'..'Z' } == true &&
                (right.first() in 'a'..'z' || right.first() in 'A'..'Z')) {
                return left.dropLast(1) + right
            }
            val a = left.last()
            val b = right.first()
            val cjk = { c: Char -> (c in '\u3400'..'\u9fff') || (c in '\u3040'..'\u30ff') }
            if (cjk(a) || cjk(b)) return left + right
            if ("([（「『《".contains(left.last()) || ",.!?;:)]}，。！？；：）】》」』".contains(right.first())) return left + right
            return "$left $right"
        }

        fun paragraphs(lines: List<Line>, imageWidth: Int): List<String> {
            val ordered = lines.sortedWith(compareBy({ it.top }, { it.left }))
            val deduped = mutableListOf<Line>()
            for (line in ordered) {
                if (deduped.none { overlaps(it, line, .45f, .6f) && similarText(it.text, line.text) }) deduped.add(line)
            }
            if (deduped.isEmpty()) return emptyList()
            val heights = deduped.map { it.height }.sorted()
            val median = heights[heights.size / 2].coerceAtLeast(8f)
            val out = mutableListOf<String>()
            var current = deduped.first().text
            var previous = deduped.first()
            for (line in deduped.drop(1)) {
                val gap = line.top - previous.bottom
                val prevChar = previous.text.trimEnd().lastOrNull()
                val prevEnds = prevChar != null && charArrayOf('。', '！', '？', '!', '?', '；', ';').contains(prevChar)
                val indent = line.left - previous.left
                val newPara = gap < -median * .5f ||
                    gap > median * 1.8f + 12f ||
                    (prevEnds && gap > median * .7f) ||
                    (indent > max(36f, imageWidth * .08f) && (prevEnds || gap > median))
                if (newPara) {
                    out.add(current.trim())
                    current = line.text
                } else {
                    current = joinLines(current, line.text)
                }
                previous = line
            }
            out.add(current.trim())
            return out.map {
                val trimmed = it.trim()
                if (Regex("^\\d{1,3}[.．、]\\s*(?=[\\u3400-\\u9fffA-Za-z])").containsMatchIn(trimmed)) {
                    trimmed.replaceFirst(Regex("^(\\d{1,3})[.．、]\\s*"), "$1. ")
                } else trimmed
            }.filter { it.isNotEmpty() }
        }

        fun overlaps(a: Line, b: Line, hr: Float, vr: Float): Boolean {
            val ow = min(a.right, b.right) - max(a.left, b.left)
            val oh = min(a.bottom, b.bottom) - max(a.top, b.top)
            if (ow <= 0 || oh <= 0) return false
            return ow / min(max(1f, a.right - a.left), max(1f, b.right - b.left)) > hr &&
                oh / min(a.height, b.height) > vr
        }

        private fun dedupeKey(value: String) = value.lowercase().replace(Regex("[\\s\\p{P}]"), "")

        fun similarText(a: String, b: String): Boolean {
            val x = dedupeKey(a)
            val y = dedupeKey(b)
            if (x == y) return true
            if (x.length < 6 || y.length < 6) return false
            if (min(x.length, y.length) >= max(x.length, y.length) * .85 && (x.contains(y) || y.contains(x))) return true
            val limit = 2
            if (kotlin.math.abs(x.length - y.length) > limit) return false
            val prev = IntArray(y.length + 1) { it }
            for (i in 1..x.length) {
                val cur = IntArray(y.length + 1) { i }
                for (j in 1..y.length) {
                    cur[j] = minOf(cur[j - 1] + 1, prev[j] + 1, prev[j - 1] + (if (x[i - 1] == y[j - 1]) 0 else 1))
                }
                if (cur.minOrNull()!! > limit) return false
                System.arraycopy(cur, 0, prev, 0, prev.size)
            }
            return prev.last() <= limit
        }

        private val modelToken = Regex("^(?:[A-Za-z]{1,6}[-_]?\\d{3,}[A-Za-z]{0,3}|\\d+(?:\\.\\d+)?(?:[kMG]?Hz|[mk]?W|m?V|m?A))$", RegexOption.IGNORE_CASE)

        fun usefulLatin(line: String): Boolean {
            val compact = line.replace(" ", "")
            if (Regex("https?://|www\\.|@[A-Za-z0-9._-]+").containsMatchIn(line)) return true
            if (compact.any { it in '\u3400'..'\u9fff' || it in '\u3040'..'\u30ff' }) return false
            if (modelToken.matches(compact)) return true
            val letters = compact.count { it in 'A'..'Z' || it in 'a'..'z' }
            val digits = compact.count { it.isDigit() }
            val valid = letters + digits
            if (valid < 4) return false
            return letters.toDouble() / valid >= .55
        }

        fun headline(parts: List<String>, fallback: String): String {
            for (part in parts.take(8)) {
                val t = part.trim()
                val len = t.codePointCount(0, t.length)
                if (len < 2 || len > 42) continue
                if (!t.any { it.isLetter() }) continue
                if (Regex("^\\d{1,2}[:：]\\d{2}").containsMatchIn(t)) continue
                return t
            }
            return fallback
        }

        fun imageMarkdown(result: ImageResult, title: String, originalTitle: String, filePath: String): Triple<String, String, String> {
            val heading = if (result.hasText) headline(result.parts, originalTitle) else title
            val body = if (!result.hasText) "No text was recognized in this image." else {
                val idx = result.parts.indexOf(heading)
                result.parts.filterIndexed { i, _ -> i != idx }.joinToString("\n\n").ifEmpty { result.parts.joinToString("\n\n") }
            }
            val status = if (result.hasText) "recognized" else "empty"
            val plain = result.parts.joinToString("\n\n").ifEmpty { body }
            val md = """
---
title: ${quote(heading)}
source_file: ${quote(filePath)}
captured_at: ${isoNow()}
image_size: ${result.width}x${result.height}
ocr_tiles: ${result.tileCount}
ocr_engine: ${quote(result.engine)}
ocr_status: $status
scripts: [chinese, latin]
tags: []
---

# $heading

$body
""".trimStart()
            return Triple(md, heading, preview(plain))
        }

        fun pdfMarkdown(result: PdfResult, originalTitle: String, filePath: String): Triple<String, String, String> {
            val body = if (result.pageSections.isEmpty()) "No text was recognized in this PDF." else result.pageSections.joinToString("\n\n")
            val failureBlock = if (result.failures.isEmpty()) "" else "\n\n> OCR warnings: ${result.failures.joinToString(" | ")}"
            val plain = if (result.hasText) result.plainParts.joinToString("\n\n") else body
            val md = """
---
title: ${quote(originalTitle)}
source_file: ${quote(filePath)}
captured_at: ${isoNow()}
page_count: ${result.pageCount}
pdf_capture_mode: page_image_ocr
ocr_status: ${if (result.hasText) "recognized" else "empty"}
scripts: [chinese, latin]
tags: []
---

# $originalTitle

$body$failureBlock
"""
            return Triple(md, originalTitle, preview(plain))
        }
    }
}

private object Tasks {
    fun <T> awaitCompat(task: com.google.android.gms.tasks.Task<T>, seconds: Long): T =
        com.google.android.gms.tasks.Tasks.await(task, seconds, TimeUnit.SECONDS)
}
