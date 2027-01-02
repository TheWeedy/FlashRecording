package com.pyynb.edu.recordmytime

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.util.Log
import android.widget.Toast
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors

class ShareActivity : Activity() {
    companion object {
        private const val TOKEN_EXTRA = "com.pyynb.edu.recordmytime.extra.SHARE_TOKEN"
        private val worker = Executors.newSingleThreadExecutor()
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
        val text = source.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        val subject = source.getCharSequenceExtra(Intent.EXTRA_SUBJECT)?.toString()
            ?: source.getCharSequenceExtra(Intent.EXTRA_TITLE)?.toString()
        val clipText = extractClipText(source).orEmpty()
        val link = ShareImportPolicy.link(text, subject) ?: ShareImportPolicy.link(clipText, subject)
            ?: ShareImportPolicy.link(subject.orEmpty())
        val cleanText = text.ifEmpty { clipText }
        val type = source.type
        val explicitStream = source.hasExtra(Intent.EXTRA_STREAM)
        worker.execute {
            if (!ShareOcrWriteGate.beginWrite()) {
                runOnUiThread {
                    if (!isFinishing) {
                        Toast.makeText(applicationContext, localized("正在恢复数据，请稍后重试", "Restoring data, please try again shortly"), Toast.LENGTH_SHORT).show()
                        finishSilently()
                    }
                }
                return@execute
            }
            var gateReleased = false
            fun releaseGate() {
                if (!gateReleased) {
                    gateReleased = true
                    ShareOcrWriteGate.endWrite()
                }
            }
            try {
            var added = 0
            var pendingCount = 0
            var failed = 0
            var fallbackToUi = false
            var committed = false
            var transactionOutcomeUncertain = false
            val ownedFiles = linkedSetOf<String>()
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
                                val item = copyAndDescribe(uri, type)
                                prepared.add(item)
                                if (item.localPath.isNotBlank()) ownedFiles.add(item.localPath)
                            } catch (_: Exception) {
                                failed++
                            }
                        }
                        val useLink = link != null && ShareImportPolicy.preferLink(
                            type, action == Intent.ACTION_SEND_MULTIPLE, explicitStream,
                            prepared.map { it.kind }, prepared.singleOrNull()?.title, subject,
                            urlOnly = cleanText == link.url,
                        )
                        if (useLink && link != null) {
                            // Only discard our just-staged thumbnail, never a provider's source.
                            prepared.forEach { File(it.localPath).delete() }
                            prepared.clear()
                            prepared.add(PreparedItem(
                                nextId(), link.title, "web", "text/markdown", "", "",
                                localized("正在后台解析网页…", "Capturing webpage…"), 0L, true, link.url,
                            ))
                        } else if (prepared.isEmpty() && cleanText.isNotEmpty()) {
                            val id = nextId()
                            val title = ShareImportPolicy.titleFromText(cleanText)
                            val file = File(ShareOcrStore.knowledgeDir(applicationContext, "text"), "$id.md")
                            if (!file.createNewFile()) throw IOException("Target already exists")
                            try {
                                file.writeText("# $title\n\n$cleanText", Charsets.UTF_8)
                            } catch (error: Exception) {
                                file.delete()
                                throw error
                            }
                            ownedFiles.add(file.absolutePath)
                            prepared.add(PreparedItem(
                                id, title, "text", "text/markdown", file.absolutePath, file.absolutePath,
                                NativeOcrEngine.preview(cleanText), file.length(), false,
                            ))
                        }
                        require(prepared.isNotEmpty())
                        database.beginTransaction()
                        var markedSuccessful = false
                        try {
                            val createdAt = ShareImportPolicy.isoFromEpoch(System.currentTimeMillis())
                            for (item in prepared) {
                                ShareOcrStore.insertItemRow(
                                    applicationContext, database, item.id, item.title, item.kind, item.mime, item.localPath,
                                    item.markdownPath, item.preview, item.size, createdAt, item.originalUrl,
                                )
                                if (item.needsProcessing) ShareOcrStore.enqueueItem(database, item.id)
                            }
                            database.setTransactionSuccessful()
                            markedSuccessful = true
                        } finally {
                            try {
                                database.endTransaction()
                                if (markedSuccessful) {
                                    committed = true
                                    ownedFiles.clear()
                                }
                            } catch (error: Exception) {
                                // The commit outcome is unknown; keep every copied file
                                // in place rather than risk deleting a committed file.
                                transactionOutcomeUncertain = true
                                throw error
                            }
                        }
                        added = prepared.size
                        pendingCount = prepared.count { it.needsProcessing }
                    }
                    releaseGate()
                    ShareOcrScheduler.kick(applicationContext)
                    ShareOcrStore.notifyChanged(applicationContext, null, added = added, failed = failed)
                }
            } catch (_: Exception) {
                if (added == 0 && pendingCount == 0) failed++
                if (!committed && !transactionOutcomeUncertain && ownedFiles.isNotEmpty()) {
                    try {
                        val remaining = ShareImportCleanup.cleanupOwnedFiles(
                            filesDir = applicationContext.filesDir,
                            paths = ownedFiles,
                            referenceState = reference@{ _, storedPath ->
                                val checkDb = ShareOcrStore.open(applicationContext, createTable = false)
                                    ?: return@reference ShareImportCleanup.ReferenceState.UNKNOWN
                                try {
                                    var found = false
                                    checkDb.use { db ->
                                        db.rawQuery(
                                            "SELECT local_path, markdown_path FROM file_items",
                                            null,
                                        ).use { cursor ->
                                            while (!found && cursor.moveToNext()) {
                                                for (column in 0..1) {
                                                    val value = if (cursor.isNull(column)) "" else cursor.getString(column)
                                                    if (ShareImportCleanup.referencesPath(value, storedPath)) {
                                                        found = true
                                                        break
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    if (found) ShareImportCleanup.ReferenceState.REFERENCED
                                    else ShareImportCleanup.ReferenceState.UNREFERENCED
                                } catch (_: Exception) {
                                    ShareImportCleanup.ReferenceState.UNKNOWN
                                }
                            },
                        )
                        if (remaining.isNotEmpty()) {
                            Log.w("ShareActivity", "Preserved ${remaining.size} unverified shared-import file(s)")
                        }
                    } catch (_: Exception) {
                        // Cleanup is best effort; preserving files is safer than
                        // deleting a file that may be referenced.
                    }
                }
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
                                pendingCount > 0 -> localized("已添加 $added 项，正在后台解析…",
                                    "Added $added item(s), processing in background…")
                                else -> localized("已添加 $added 项到文件", "Added $added item(s) to Files")
                            }
                            Toast.makeText(applicationContext, msg, Toast.LENGTH_SHORT).show()
                        }
                        finishSilently()
                    }
                }
            }
            } finally {
                releaseGate()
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
        val initialFile = File.createTempFile("incoming-", ".tmp", dir)
        var createdTarget: File? = null
        try {
            resolver.openInputStream(uri).use { input ->
                requireNotNull(input) { "Cannot open shared stream" }
                initialFile.outputStream().use { output -> input.copyTo(output) }
            }
            val header = ByteArray(1024)
            val read = FileInputStream(initialFile).use { it.read(header) }.coerceAtLeast(0)
            val detected = ShareImportPolicy.detect(mime, initialName, header.copyOf(read))
            val cleanBase = ShareImportPolicy.cleanName(rawName, detected.mime)
            val dot = cleanBase.lastIndexOf('.')
            val stem = if (dot > 0 && cleanBase.length - dot <= 6) cleanBase.substring(0, dot) else cleanBase
            val displayName = if (detected.kind in setOf("image", "pdf")) "$stem${detected.extension}" else cleanBase
            val finalName = "${id}_${stem.take(120)}${detected.extension}"
            val target = File(dir, finalName)
            ShareImportFiles.placeNewFile(initialFile, target)
            createdTarget = target
            val preview: String
            var markdownPath = ""
            val title: String
            var size = target.length()
            when (detected.kind) {
                "image", "pdf" -> {
                    title = displayName
                    preview = ShareOcrStore.pendingLabel(applicationContext)
                }
                "text" -> {
                    title = displayName
                    markdownPath = target.absolutePath
                    val content = target.readText(Charsets.UTF_8)
                    preview = NativeOcrEngine.preview(content)
                    size = target.length()
                }
                "video" -> {
                    title = displayName
                    preview = "Video file"
                }
                else -> {
                    title = displayName
                    preview = "File"
                }
            }
            return PreparedItem(id, title, detected.kind, detected.mime, target.absolutePath, markdownPath, preview, size, detected.kind == "image" || detected.kind == "pdf")
        } catch (e: Exception) {
            initialFile.delete()
            createdTarget?.delete()
            throw e
        }
    }

    private data class PreparedItem(
        val id: String, val title: String, val kind: String, val mime: String,
        val localPath: String, val markdownPath: String, val preview: String, val size: Long,
        val needsProcessing: Boolean, val originalUrl: String = "",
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
        // EXTRA_STREAM contains the payload. ClipData can repeat it and add preview URIs.
        if (out.isNotEmpty() && intent.action != Intent.ACTION_SEND_MULTIPLE) return out.toList()
        val clip = intent.clipData
        if (clip != null) for (i in 0 until clip.itemCount) {
            clip.getItemAt(i)?.uri?.takeIf { it.scheme == "content" }?.let { out.add(it) }
        }
        return out.toList()
    }

    private fun extractClipText(intent: Intent): String? {
        val clip = intent.clipData ?: return null
        var firstText: String? = null
        for (i in 0 until clip.itemCount) {
            val item = clip.getItemAt(i)
            val uri = item.uri
            if (uri?.scheme == "https" || uri?.scheme == "http") return uri.toString()
            val value = item.text?.toString()?.trim()
            if (!value.isNullOrEmpty()) {
                if (ShareImportPolicy.link(value) != null) return value
                if (firstText == null) firstText = value
            }
        }
        return firstText
    }

    private fun nextId(): String = UUID.randomUUID().toString()

    private fun isChinese() = resources.configuration.locales[0]?.language == "zh"
    private fun localized(zh: String, en: String) = if (isChinese()) zh else en

    private fun finishSilently() {
        finish()
        overridePendingTransition(0, 0)
    }
}
