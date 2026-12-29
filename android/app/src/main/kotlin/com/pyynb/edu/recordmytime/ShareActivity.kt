package com.pyynb.edu.recordmytime

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.widget.Toast
import java.io.File
import java.io.FileInputStream
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class ShareActivity : Activity() {
    companion object {
        private const val TOKEN_EXTRA = "com.pyynb.edu.recordmytime.extra.SHARE_TOKEN"
        private val worker = Executors.newSingleThreadExecutor()
        private val sequence = AtomicInteger(0)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
        overridePendingTransition(0, 0)
        handle(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handle(intent)
    }

    private fun handle(source: Intent?) {
        val action = source?.action
        if (source == null || (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE)) {
            finishSilently()
            return
        }
        val prefs = getSharedPreferences("share_handoff_tokens", Context.MODE_PRIVATE)
        val token = source.getStringExtra(TOKEN_EXTRA) ?: UUID.randomUUID().toString().also {
            source.putExtra(TOKEN_EXTRA, it)
        }
        if (prefs.getBoolean(token, false)) {
            finishSilently()
            return
        }
        prefs.edit().putBoolean(token, true).commit()
        val uris = extractUris(source)
        val text = source.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            ?: extractClipText(source)
        val type = source.type
        worker.execute {
            var added = 0
            var ocrCount = 0
            var failed = 0
            var fallbackToUi = false
            try {
                val db = ShareOcrStore.open(applicationContext)
                if (db == null) {
                    fallbackToUi = true
                } else {
                    db.use { database ->
                        ShareOcrStore.ensureTable(database)
                        val prepared = mutableListOf<PreparedItem>()
                        for (uri in uris) {
                            try {
                                prepared.add(copyAndDescribe(uri, type))
                            } catch (_: Exception) {
                                failed++
                            }
                        }
                        val cleanText = text?.trim().orEmpty()
                        var textItem: PreparedItem? = null
                        if (cleanText.isNotEmpty() && (uris.isEmpty() || prepared.isEmpty())) {
                            try {
                                val id = nextId()
                                val title = ShareImportPolicy.titleFromText(cleanText)
                                val file = File(ShareOcrStore.knowledgeDir(applicationContext, "text"), "$id.md")
                                file.writeText("# $title\n\n$cleanText", Charsets.UTF_8)
                                textItem = PreparedItem(
                                    id, title, "text", "text/markdown", file.absolutePath, file.absolutePath,
                                    NativeOcrEngine.preview(cleanText), file.length(), false,
                                )
                            } catch (_: Exception) {
                                failed++
                            }
                        }
                        database.beginTransaction()
                        try {
                            val createdAt = ShareImportPolicy.isoFromEpoch(System.currentTimeMillis())
                            for (item in prepared) {
                                ShareOcrStore.insertItemRow(
                                    database, item.id, item.title, item.kind, item.mime, item.localPath,
                                    item.markdownPath, item.preview, item.size, createdAt,
                                )
                                if (item.needsOcr) ShareOcrStore.enqueueItem(database, item.id)
                            }
                            textItem?.let { item ->
                                ShareOcrStore.insertItemRow(
                                    database, item.id, item.title, item.kind, item.mime, item.localPath,
                                    item.markdownPath, item.preview, item.size, createdAt,
                                )
                            }
                            database.setTransactionSuccessful()
                        } finally {
                            database.endTransaction()
                        }
                        added = prepared.size + (if (textItem != null) 1 else 0)
                        ocrCount = prepared.count { it.needsOcr }
                    }
                    ShareOcrScheduler.kick(applicationContext)
                    ShareOcrStore.notifyChanged(applicationContext, null, added = added, failed = failed)
                }
            } catch (_: Exception) {
                if (added == 0 && ocrCount == 0) failed++
            } finally {
                runOnUiThread {
                    if (!isFinishing) {
                        if (fallbackToUi) {
                            Toast.makeText(applicationContext, localized("请先打开一次应用后再分享", "Open RecordMyTime once before sharing"),
                                Toast.LENGTH_LONG).show()
                            val launch = Intent(this, MainActivity::class.java).setAction(Intent.ACTION_MAIN)
                            startActivity(launch)
                        } else {
                            val msg = when {
                                failed > 0 && added > 0 -> localized("已添加 $added 项，$failed 项导入失败",
                                    "Added $added item(s), $failed failed")
                                failed > 0 -> localized("导入失败，请重试", "Could not import shared content")
                                ocrCount > 0 -> localized("已添加 $added 项，正在后台识别文字…",
                                    "Added $added item(s), OCR running in background…")
                                else -> localized("已添加 $added 项到文件", "Added $added item(s) to Files")
                            }
                            Toast.makeText(applicationContext, msg, Toast.LENGTH_SHORT).show()
                        }
                        finishSilently()
                    }
                }
            }
        }
    }

    private fun copyAndDescribe(uri: Uri, fallbackType: String?): PreparedItem {
        require(uri.scheme == "content") { "Only content URIs are supported" }
        val resolver = contentResolver
        val rawName = runCatching {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) c.getString(0) else null
            }
        }.getOrNull()
        val mime = runCatching { resolver.getType(uri) }.getOrNull() ?: fallbackType.orEmpty()
        val id = nextId()
        val initialName = ShareImportPolicy.cleanName(rawName, mime)
        val dir = ShareOcrStore.knowledgeDir(applicationContext, "files")
        val initialFile = File(dir, "${id}_tmp")
        resolver.openInputStream(uri).use { input ->
            requireNotNull(input) { "Cannot open shared stream" }
            initialFile.outputStream().use { output -> input.copyTo(output) }
        }
        try {
            val header = ByteArray(32)
            val read = FileInputStream(initialFile).use { it.read(header) }.coerceAtLeast(0)
            val detected = ShareImportPolicy.detect(mime, initialName, header.copyOf(read))
            val cleanBase = ShareImportPolicy.cleanName(rawName, detected.mime)
            val dot = cleanBase.lastIndexOf('.')
            val stem = if (dot > 0 && cleanBase.length - dot <= 6) cleanBase.substring(0, dot) else cleanBase
            val finalName = "${id}_${stem.take(120)}${detected.extension}"
            val target = File(dir, finalName)
            if (!initialFile.renameTo(target)) {
                initialFile.copyTo(target, overwrite = true)
                initialFile.delete()
            }
            val preview: String
            var markdownPath = ""
            val title: String
            var size = target.length()
            when (detected.kind) {
                "image", "pdf" -> {
                    title = cleanBase
                    preview = ShareOcrStore.pendingLabel(applicationContext)
                }
                "text" -> {
                    title = cleanBase
                    markdownPath = target.absolutePath
                    val content = target.readText(Charsets.UTF_8)
                    preview = NativeOcrEngine.preview(content)
                    size = target.length()
                }
                "video" -> {
                    title = cleanBase
                    preview = "Video file"
                }
                else -> {
                    title = cleanBase
                    preview = "File"
                }
            }
            return PreparedItem(id, title, detected.kind, detected.mime, target.absolutePath, markdownPath, preview, size, detected.kind == "image" || detected.kind == "pdf")
        } catch (e: Exception) {
            initialFile.delete()
            throw e
        }
    }

    private data class PreparedItem(
        val id: String, val title: String, val kind: String, val mime: String,
        val localPath: String, val markdownPath: String, val preview: String, val size: Long,
        val needsOcr: Boolean,
    )

    private fun extractUris(intent: Intent): List<Uri> {
        val out = linkedSetOf<Uri>()
        @Suppress("DEPRECATION")
        if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.addAll(it) }
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.add(it) }
        }
        val clip = intent.clipData
        if (clip != null) for (i in 0 until clip.itemCount) {
            clip.getItemAt(i)?.uri?.let { out.add(it) }
        }
        return out.toList()
    }

    private fun extractClipText(intent: Intent): String? {
        val clip = intent.clipData ?: return null
        for (i in 0 until clip.itemCount) {
            val value = clip.getItemAt(i)?.text?.toString()?.trim()
            if (!value.isNullOrEmpty()) return value
        }
        return null
    }

    private fun nextId(): String = "${System.currentTimeMillis()}${sequence.getAndIncrement() % 1000}"

    private fun isChinese() = resources.configuration.locales[0]?.language == "zh"
    private fun localized(zh: String, en: String) = if (isChinese()) zh else en

    private fun finishSilently() {
        finish()
        overridePendingTransition(0, 0)
    }
}
