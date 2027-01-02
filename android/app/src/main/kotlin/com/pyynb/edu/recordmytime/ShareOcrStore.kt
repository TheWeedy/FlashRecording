package com.pyynb.edu.recordmytime

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import java.io.File

object ShareOcrStore {
    const val ACTION_UPDATED = "com.pyynb.edu.recordmytime.SHARE_UPDATED"
    const val WEB_FAILURE = "Webpage capture failed. Retry or open Live Web."
    const val FAILURE_PREVIEW = "Background OCR failed. Try updating OCR."
    const val PENDING_PREVIEW_ZH = "正在后台识别文字…"
    const val PENDING_PREVIEW_EN = "Recognizing text in background…"

    data class Job(
        val itemId: String,
        val kind: String,
        val localPath: String,
        val title: String,
        val markdownPath: String,
        val attempts: Int,
        val originalUrl: String,
    )

    fun restorePending(context: Context): Boolean =
        File(context.filesDir, ".recordmytime_restore").exists()

    fun open(context: Context, createTable: Boolean = true): SQLiteDatabase? {
        if (restorePending(context)) return null
        val file = context.getDatabasePath("record_my_time.db")
        if (!file.exists()) return null
        val db = SQLiteDatabase.openDatabase(
            file.path, null,
            SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.NO_LOCALIZED_COLLATORS,
        )
        if (createTable) ensureTable(db)
        return db
    }

    fun ensureTable(db: SQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS share_ocr_jobs(" +
                "item_id TEXT PRIMARY KEY," +
                "state INTEGER NOT NULL DEFAULT 0," +
                "attempts INTEGER NOT NULL DEFAULT 0," +
                "next_at INTEGER NOT NULL DEFAULT 0)"
        )
    }

    fun pendingLabel(context: Context): String =
        if (context.resources.configuration.locales[0]?.language == "zh") PENDING_PREVIEW_ZH else PENDING_PREVIEW_EN

    fun storedPath(context: Context, path: String): String {
        if (path.isBlank()) return ""
        val file = File(path)
        if (!file.isAbsolute) return path.replace('\\', '/')
        return try {
            val base = context.filesDir.canonicalFile
            val relative = file.canonicalFile.relativeTo(base)
            if (relative.path.isEmpty() || relative.path.startsWith("..")) path
            else relative.path.replace(File.separatorChar, '/')
        } catch (_: Exception) {
            path
        }
    }

    fun resolvePath(context: Context, path: String): File {
        if (path.isBlank()) return File(path)
        val file = File(path)
        return if (file.isAbsolute) file
        else File(context.filesDir, path.replace('/', File.separatorChar))
    }

    fun insertItemRow(
        context: Context,
        db: SQLiteDatabase,
        id: String,
        title: String,
        kind: String,
        mimeType: String,
        localPath: String,
        markdownPath: String,
        preview: String,
        sizeBytes: Long,
        createdAtIso: String,
        originalUrl: String,
    ) {
        val cv = ContentValues().apply {
            put("id", id)
            put("title", title)
            put("kind", kind)
            put("mime_type", mimeType)
            put("original_url", originalUrl)
            put("local_path", storedPath(context, localPath))
            put("markdown_path", storedPath(context, markdownPath))
            put("plain_text_preview", preview)
            put("size_bytes", sizeBytes)
            put("created_at", createdAtIso)
            put("updated_at", createdAtIso)
        }
        db.insertOrThrow("file_items", null, cv)
        db.delete("deleted_records", "record_key = ?", arrayOf("file_item:$id"))
    }

    fun enqueueItem(db: SQLiteDatabase, itemId: String) {
        val cv = ContentValues().apply {
            put("item_id", itemId)
            put("state", 0)
            put("attempts", 0)
            put("next_at", 0)
        }
        db.insertWithOnConflict("share_ocr_jobs", null, cv, SQLiteDatabase.CONFLICT_IGNORE)
    }

    fun enqueueMissingLegacy(db: SQLiteDatabase) {
        db.execSQL(
            "INSERT OR IGNORE INTO share_ocr_jobs(item_id, state, attempts, next_at) " +
                "SELECT id, 0, 0, 0 FROM file_items " +
                "WHERE kind IN ('image', 'pdf') AND COALESCE(markdown_path, '') = '' " +
                "AND local_path <> '' AND archived_at IS NULL AND COALESCE(plain_text_preview, '') <> ?",
            arrayOf<Any>(FAILURE_PREVIEW),
        )
    }

    fun retryItem(context: Context, itemId: String): Boolean {
        if (restorePending(context) || !ShareOcrWriteGate.beginWrite()) return false
        try {
            val db = open(context) ?: return false
            db.use {
                it.beginTransaction()
                try {
                    it.execSQL("DELETE FROM share_ocr_jobs WHERE item_id = ?", arrayOf(itemId))
                    enqueueItem(it, itemId)
                    it.execSQL(
                        "UPDATE file_items SET plain_text_preview = ?, updated_at = ? " +
                            "WHERE id = ? AND COALESCE(markdown_path, '') = '' AND plain_text_preview = ?",
                        arrayOf<Any>(pendingLabel(context), ShareImportPolicy.isoFromEpoch(System.currentTimeMillis()), itemId, FAILURE_PREVIEW),
                    )
                    it.setTransactionSuccessful()
                } finally {
                    it.endTransaction()
                }
            }
            return true
        } finally {
            ShareOcrWriteGate.endWrite()
        }
    }

    fun resetInterrupted(db: SQLiteDatabase) {
        db.execSQL("UPDATE share_ocr_jobs SET state = 0 WHERE state = 1")
    }

    fun nextDue(db: SQLiteDatabase, now: Long, online: Boolean): Job? {
        val eligible = if (online) "" else "AND COALESCE(f.kind, '') <> 'web' "
        while (true) {
            val row = db.rawQuery(
                "SELECT j.item_id, f.kind, f.local_path, f.title, COALESCE(f.markdown_path,''), j.attempts, f.archived_at, f.original_url " +
                    "FROM share_ocr_jobs j LEFT JOIN file_items f ON f.id = j.item_id " +
                    "WHERE j.state = 0 AND j.next_at <= ? ${eligible}ORDER BY j.next_at ASC, j.rowid ASC LIMIT 1",
                arrayOf(now.toString()),
            ).use { c ->
                if (!c.moveToFirst()) null else {
                    val id = c.getString(0)
                    Pair(
                        Job(id, c.getString(1) ?: "", c.getString(2) ?: "", c.getString(3) ?: "",
                            c.getString(4) ?: "", c.getInt(5), c.getString(7).orEmpty()),
                        c.getString(6) != null || c.getString(1) == null,
                    )
                }
            } ?: return null
            val job = row.first
            val invalid = row.second || job.markdownPath.isNotEmpty() || when (job.kind) {
                "web" -> job.originalUrl.isBlank()
                "pdf", "image" -> job.localPath.isEmpty()
                else -> true
            }
            if (invalid) {
                removeJob(db, job.itemId)
                continue
            }
            return job
        }
    }

    fun markRunning(db: SQLiteDatabase, itemId: String) {
        db.execSQL("UPDATE share_ocr_jobs SET state = 1 WHERE item_id = ?", arrayOf(itemId))
    }

    fun markRetry(db: SQLiteDatabase, itemId: String, attempts: Int, nextAt: Long) {
        db.execSQL(
            "UPDATE share_ocr_jobs SET state = 0, attempts = ?, next_at = ? WHERE item_id = ?",
            arrayOf(attempts, nextAt, itemId),
        )
    }

    fun markFailed(context: Context, db: SQLiteDatabase, itemId: String, attempts: Int) {
        db.execSQL(
            "UPDATE share_ocr_jobs SET state = 3, attempts = ?, next_at = 0 WHERE item_id = ?",
            arrayOf(attempts, itemId),
        )
        db.execSQL(
            "UPDATE file_items SET plain_text_preview = CASE WHEN kind = 'web' THEN ? ELSE ? END, updated_at = ? " +
                "WHERE id = ? AND COALESCE(markdown_path, '') = ''",
            arrayOf(WEB_FAILURE, FAILURE_PREVIEW, ShareImportPolicy.isoFromEpoch(System.currentTimeMillis()), itemId),
        )
    }

    fun removeJob(db: SQLiteDatabase, itemId: String) {
        db.execSQL("DELETE FROM share_ocr_jobs WHERE item_id = ?", arrayOf(itemId))
    }

    data class PendingSummary(val count: Int, val earliestNextAt: Long, val onlyWeb: Boolean = false)

    fun pendingSummary(db: SQLiteDatabase, online: Boolean): PendingSummary {
        db.rawQuery(
            "SELECT COUNT(*), MIN(j.next_at), MIN(CASE WHEN COALESCE(f.kind,'') <> 'web' THEN j.next_at END) " +
                "FROM share_ocr_jobs j LEFT JOIN file_items f ON f.id = j.item_id WHERE j.state = 0",
            null,
        ).use { c ->
            c.moveToFirst()
            val onlyWeb = c.isNull(2)
            val nextAt = c.getLong(if (online || onlyWeb) 1 else 2)
            return PendingSummary(c.getInt(0), nextAt, onlyWeb)
        }
    }

    fun knowledgeDir(context: Context, child: String): File {
        val dir = File(File(context.filesDir, "knowledge"), child)
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    fun complete(
        context: Context,
        db: SQLiteDatabase,
        item: Job,
        markdown: String,
        preview: String,
        heading: String,
        updateTitle: Boolean,
    ) {
        // Publish only a complete file. A concurrent Live Web capture or manual
        // PDF refresh must win, even if it finishes while the worker is parsing.
        val dir = knowledgeDir(context, if (item.kind == "web") "web_markdown" else "text")
        val file = File.createTempFile("capture-", ".md", dir)
        var published = false
        try {
            file.writeText(markdown, Charsets.UTF_8)
            val cv = ContentValues().apply {
                put("markdown_path", storedPath(context, file.absolutePath))
                put("plain_text_preview", preview)
                put("updated_at", ShareImportPolicy.isoFromEpoch(System.currentTimeMillis()))
                if (item.kind == "web") put("size_bytes", file.length())
            }
            db.beginTransaction()
            try {
                val changed = db.update("file_items", cv,
                    "id = ? AND kind = ? AND archived_at IS NULL AND COALESCE(markdown_path,'') = '' " +
                        "AND original_url = ? AND local_path = ?",
                    arrayOf(item.itemId, item.kind, item.originalUrl, item.localPath))
                if (changed == 1 && updateTitle && heading.isNotBlank()) {
                    db.update("file_items", ContentValues().apply { put("title", heading) },
                        "id = ? AND title = ? AND ai_title_generated_at IS NULL",
                        arrayOf(item.itemId, item.title))
                }
                removeJob(db, item.itemId)
                db.setTransactionSuccessful()
                published = changed == 1
            } finally {
                db.endTransaction()
            }
        } finally {
            if (!published) file.delete()
        }
    }

    fun notifyChanged(context: Context, itemId: String? = null, added: Int = 0, failed: Int = 0) {
        val intent = android.content.Intent(ACTION_UPDATED)
            .setPackage(context.packageName)
            .putExtra("id", itemId ?: "")
            .putExtra("added", added)
            .putExtra("failed", failed)
        context.sendBroadcast(intent)
    }
}
