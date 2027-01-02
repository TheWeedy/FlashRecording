package com.pyynb.edu.recordmytime

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.os.SystemClock
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

object ShareOcrScheduler {
    private const val JOB_ID = 4701
    private const val PREFS = "share_ocr_scheduler"
    private val lock = Any()
    private var kickedDuringBatch = false
    @Volatile private var paused = false
    @Volatile var running = false
        private set

    fun isPaused(): Boolean = paused

    fun enterMaintenance(context: Context): Boolean {
        val app = context.applicationContext
        synchronized(lock) {
            if (running || paused) return false
            paused = true
            val js = app.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler
            if (js != null) {
                val component = ComponentName(app, ShareOcrJobService::class.java)
                for (job in js.allPendingJobs) {
                    if (job.service == component) js.cancel(job.id)
                }
            }
        }
        // Wait for an in-flight ShareActivity import to finish its DB/file
        // writes. If it cannot be drained, abort the restore instead of
        // switching underneath an active native writer.
        if (!ShareOcrWriteGate.pause()) {
            // Pending jobs were cancelled before draining the write gate.
            // A timed-out pause does not get a resume call from Flutter.
            exitMaintenance(app)
            return false
        }
        return true
    }

    fun exitMaintenance(context: Context) {
        ShareOcrWriteGate.resume()
        synchronized(lock) {
            paused = false
            scheduleLocked(context.applicationContext, 0L)
        }
    }

    fun kick(context: Context) {
        synchronized(lock) {
            if (paused) return
            if (running) kickedDuringBatch = true else scheduleLocked(context.applicationContext, 0L)
        }
    }

    private fun scheduleLocked(context: Context, delayMs: Long, network: Boolean = false) {
        val js = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler ?: return
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val id = (prefs.getInt("next_id", JOB_ID) + 1).let { if (it == JOB_ID || it < JOB_ID + 1) JOB_ID + 1 else it }
        prefs.edit().putInt("next_id", id).apply()
        val delay = delayMs.coerceAtLeast(1L)
        val builder = JobInfo.Builder(id, ComponentName(context, ShareOcrJobService::class.java))
            .setMinimumLatency(delay)
            .setBackoffCriteria(10_000L, JobInfo.BACKOFF_POLICY_EXPONENTIAL)
            .setPersisted(true)
            .setRequiresCharging(false)
            .setRequiresDeviceIdle(false)
            .setRequiredNetworkType(if (network) JobInfo.NETWORK_TYPE_ANY else JobInfo.NETWORK_TYPE_NONE)
        if (!network) builder.setOverrideDeadline(delay + 30_000L)
        runCatching { js.schedule(builder.build()) }
            .recoverCatching {
                builder.setPersisted(false)
                js.schedule(builder.build())
            }
    }

    internal fun onBatchFinished(context: Context, remaining: ShareOcrStore.PendingSummary?) {
        synchronized(lock) {
            running = false
            if (kickedDuringBatch) {
                kickedDuringBatch = false
                scheduleLocked(context.applicationContext, 0L)
            } else if (remaining != null && remaining.count > 0) {
                val delay = (remaining.earliestNextAt - System.currentTimeMillis()).coerceAtLeast(0L)
                scheduleLocked(context.applicationContext, delay, remaining.onlyWeb)
            }
        }
    }

    internal fun tryStart(): Boolean = synchronized(lock) {
        if (running || paused) false else {
            running = true
            true
        }
    }
}

class ShareOcrJobService : JobService() {
    companion object {
        private val executor = Executors.newSingleThreadExecutor()
        private val maxAttempts = 5
        private val backoffMs = longArrayOf(15_000L, 45_000L, 120_000L, 300_000L, 600_000L)
    }

    private val stopRequested = AtomicBoolean(false)
    @Volatile private var parameters: JobParameters? = null

    override fun onStartJob(params: JobParameters): Boolean {
        if (!ShareOcrScheduler.tryStart()) return false
        parameters = params
        stopRequested.set(false)
        executor.execute {
            var remaining: ShareOcrStore.PendingSummary? = null
            try {
                remaining = runBatch(applicationContext)
            } catch (_: Exception) {
            } finally {
                if (!stopRequested.get()) runCatching { jobFinished(params, remaining == null) }
                parameters = null
                ShareOcrScheduler.onBatchFinished(applicationContext, remaining)
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        if (params.jobId == parameters?.jobId) stopRequested.set(true)
        return false
    }

    private fun runBatch(context: Context): ShareOcrStore.PendingSummary? {
        if (ShareOcrStore.restorePending(context)) {
            return ShareOcrStore.PendingSummary(1, System.currentTimeMillis() + 15_000L)
        }
        val db = ShareOcrStore.open(context) ?: return ShareOcrStore.PendingSummary(0, 0)
        val started = SystemClock.elapsedRealtime()
        val engine = NativeOcrEngine()
        val parser = SharedDocumentParser(context)
        var summary: ShareOcrStore.PendingSummary? = null
        try {
            ShareOcrStore.resetInterrupted(db)
            ShareOcrStore.enqueueMissingLegacy(db)
            // Offline web captures wait for a network instead of exhausting
            // retries or preventing unrelated local OCR from running.
            val online = runCatching {
                context.getSystemService(ConnectivityManager::class.java)?.activeNetwork != null
            }.getOrDefault(true)
            var processed = 0
            while (!stopRequested.get() && !ShareOcrScheduler.isPaused() && processed < 200 && SystemClock.elapsedRealtime() - started < 8 * 60_000L) {
                val now = System.currentTimeMillis()
                val job = ShareOcrStore.nextDue(db, now, online) ?: break
                ShareOcrStore.markRunning(db, job.itemId)
                processed++
                val file = ShareOcrStore.resolvePath(context, job.localPath)
                if (job.kind != "web" && !file.isFile) {
                    ShareOcrStore.markFailed(context, db, job.itemId, maxAttempts)
                    ShareOcrStore.notifyChanged(context, job.itemId, failed = 1)
                    continue
                }
                try {
                    val (md, heading, preview) = when (job.kind) {
                        "web" -> {
                            val capture = parser.parse("web", job.originalUrl) as Map<*, *>
                            Triple(capture["markdown"] as String, capture["title"] as String, capture["preview"] as String)
                        }
                        "pdf" -> {
                            val pages = try {
                                (parser.parse("pdf", file.absolutePath) as List<*>).map { it as String }
                            } catch (_: Exception) {
                                emptyList() // Unsupported text encoding: still try the platform renderer.
                            }
                            val result = engine.recognizePdf(file, pages) { stopRequested.get() }
                            NativeOcrEngine.pdfMarkdown(result, job.title, file.absolutePath)
                        }
                        "image" -> {
                            val result = engine.recognizeImage(context, file)
                            NativeOcrEngine.imageMarkdown(result, job.title, job.title, file.absolutePath)
                        }
                        else -> error("Unsupported task")
                    }
                    if (stopRequested.get()) throw OcrCancelledException()
                    ShareOcrStore.complete(context, db, job, md, preview, heading,
                        updateTitle = job.kind == "image" || (job.kind == "web" && job.title == android.net.Uri.parse(job.originalUrl).host))
                    ShareOcrStore.notifyChanged(context, job.itemId)
                } catch (_: OcrCancelledException) {
                    ShareOcrStore.markRetry(db, job.itemId, job.attempts, System.currentTimeMillis())
                    stopRequested.set(true)
                } catch (e: Exception) {
                    val attempts = job.attempts + 1
                    if (attempts >= maxAttempts) {
                        ShareOcrStore.markFailed(context, db, job.itemId, attempts)
                        ShareOcrStore.notifyChanged(context, job.itemId, failed = 1)
                    } else {
                        val delay = backoffMs[(attempts - 1).coerceIn(0, backoffMs.lastIndex)]
                        ShareOcrStore.markRetry(db, job.itemId, attempts, System.currentTimeMillis() + delay)
                    }
                }
            }
            ShareOcrStore.resetInterrupted(db)
            summary = ShareOcrStore.pendingSummary(db, online)
        } finally {
            parser.close()
            runCatching { db.close() }
            runCatching { engine.close() }
        }
        return summary
    }
}

class ShareOcrBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED -> ShareOcrScheduler.kick(context)
        }
    }
}
