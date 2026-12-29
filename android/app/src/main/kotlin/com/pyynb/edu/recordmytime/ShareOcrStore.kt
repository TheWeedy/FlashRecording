package com.pyynb.edu.recordmytime

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import java.io.File

object ShareOcrStore {
    const val ACTION_UPDATED = "com.pyynb.edu.recordmytime.SHARE_UPDATED"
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
    )

    fun open(context: Context, createTable: Boolean = true): SQLiteDatabase? {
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

    fun insertItemRow(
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
    ) {
        val cv = ContentValues().apply {
            put("id", id)
            put("title", title)
            put("kind", kind)
            put("mime_type", mimeType)
            put("original_url", "")
            put("local_path", localPath)
            put("markdown_path", markdownPath)
            put("plain_text_preview", preview)
            put("size_bytes", sizeBytes)
            put("created_at", createdAtIso)
            put("updated_at", createdAtIso)
        }
        db.insertWithOnConflict("file_items", null, cv, SQLiteDatabase.CONFLICT_REPLACE)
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

    fun retryItem(context: Context, itemId: String) {
        open(context)?.use { db ->
            db.beginTransaction()
            try {
                db.execSQL("DELETE FROM share_ocr_jobs WHERE item_id = ?", arrayOf(itemId))
                enqueueItem(db, itemId)
                db.execSQL(
                    "UPDATE file_items SET plain_text_preview = ?, updated_at = ? " +
                        "WHERE id = ? AND COALESCE(markdown_path, '') = '' AND plain_text_preview = ?",
                    arrayOf<Any>(pendingLabel(context), ShareImportPolicy.isoFromEpoch(System.currentTimeMillis()), itemId, FAILURE_PREVIEW),
                )
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
        }
    }

    fun resetInterrupted(db: SQLiteDatabase) {
        db.execSQL("UPDATE share_ocr_jobs SET state = 0 WHERE state = 1")
    }

    fun nextDue(db: SQLiteDatabase, now: Long): Job? {
        while (true) {
            val row = db.rawQuery(
                "SELECT j.item_id, f.kind, f.local_path, f.title, COALESCE(f.markdown_path,''), j.attempts, f.archived_at " +
                    "FROM share_ocr_jobs j LEFT JOIN file_items f ON f.id = j.item_id " +
                    "WHERE j.state = 0 AND j.next_at <= ? ORDER BY j.next_at ASC, j.rowid ASC LIMIT 1",
                arrayOf(now.toString()),
            ).use { c ->
                if (!c.moveToFirst()) null else {
                    val id = c.getString(0)
                    Pair(
                        Job(id, c.getString(1) ?: "", c.getString(2) ?: "", c.getString(3) ?: "",
                            c.getString(4) ?: "", c.getInt(5)),
                        c.getString(6) != null || c.getString(1) == null,
                    )
                }
            } ?: return null
            val job = row.first
            val invalid = row.second || job.localPath.isEmpty() ||
                (job.kind != "image" && job.kind != "pdf") || job.markdownPath.isNotEmpty()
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
            "UPDATE file_items SET plain_text_preview = ?, updated_at = ? " +
                "WHERE id = ? AND COALESCE(markdown_path, '') = ''",
            arrayOf(FAILURE_PREVIEW, ShareImportPolicy.isoFromEpoch(System.currentTimeMillis()), itemId),
        )
    }

    fun removeJob(db: SQLiteDatabase, itemId: String) {
        db.execSQL("DELETE FROM share_ocr_jobs WHERE item_id = ?", arrayOf(itemId))
    }

    data class PendingSummary(val count: Int, val earliestNextAt: Long)

    fun pendingSummary(db: SQLiteDatabase): PendingSummary {
        db.rawQuery("SELECT COUNT(*), COALESCE(MIN(next_at), 0) FROM share_ocr_jobs WHERE state = 0", null).use {
            if (it.moveToFirst()) return PendingSummary(it.getInt(0), it.getLong(1))
        }
        return PendingSummary(0, 0)
    }

    fun knowledgeDir(context: Context, child: String): File {
        val dir = File(File(context.filesDir, "knowledge"), child)
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    fun writeMarkdownAtomic(context: Context, itemId: String, content: String): String {
        val dir = knowledgeDir(context, "text")
        val target = File(dir, "$itemId.md")
        val temp = File(dir, "$itemId.md.tmp")
        temp.writeText(content, Charsets.UTF_8)
        if (!temp.renameTo(target)) {
            target.writeText(content, Charsets.UTF_8)
            temp.delete()
        }
        return target.absolutePath
    }

    fun completeOcr(
        db: SQLiteDatabase,
        item: Job,
        markdownPath: String,
        preview: String,
        heading: String,
        updateTitle: Boolean,
    ) {
        val now = ShareImportPolicy.isoFromEpoch(System.currentTimeMillis())
        val cv = ContentValues().apply {
            put("markdown_path", markdownPath)
            put("plain_text_preview", preview)
            put("updated_at", now)
        }
        db.update("file_items", cv, "id = ?", arrayOf(item.itemId))
        if (updateTitle && heading.isNotBlank()) {
            val titleCv = ContentValues().apply { put("title", heading) }
            db.update(
                "file_items", titleCv,
                "id = ? AND title = ? AND (ai_title_generated_at IS NULL)",
                arrayOf(item.itemId, item.title),
            )
        }
        removeJob(db, item.itemId)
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
