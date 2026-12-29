package com.pyynb.edu.recordmytime

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

object ShareOcrScheduler {
    private const val JOB_ID = 4701
    private const val PREFS = "share_ocr_scheduler"
    private val lock = Any()
    @Volatile var running = false
        private set

    fun kick(context: Context) {
        synchronized(lock) {
            if (!running) scheduleLocked(context.applicationContext, 0L)
        }
    }

    private fun scheduleLocked(context: Context, delayMs: Long) {
        val js = context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler ?: return
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val id = (prefs.getInt("next_id", JOB_ID) + 1).let { if (it == JOB_ID || it < JOB_ID + 1) JOB_ID + 1 else it }
        prefs.edit().putInt("next_id", id).apply()
        val delay = delayMs.coerceAtLeast(1L)
        val builder = JobInfo.Builder(id, ComponentName(context, ShareOcrJobService::class.java))
            .setMinimumLatency(delay)
            .setOverrideDeadline(delay + 30_000L)
            .setBackoffCriteria(10_000L, JobInfo.BACKOFF_POLICY_EXPONENTIAL)
            .setPersisted(true)
            .setRequiresCharging(false)
            .setRequiresDeviceIdle(false)
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_NONE)
        runCatching { js.schedule(builder.build()) }
            .recoverCatching {
                builder.setPersisted(false)
                js.schedule(builder.build())
            }
    }

    internal fun onBatchFinished(context: Context, remaining: ShareOcrStore.PendingSummary?) {
        synchronized(lock) {
            running = false
            if (remaining != null && remaining.count > 0) {
                val delay = (remaining.earliestNextAt - System.currentTimeMillis()).coerceAtLeast(0L)
                scheduleLocked(context.applicationContext, delay)
            }
        }
    }

    internal fun tryStart(): Boolean = synchronized(lock) {
        if (running) false else {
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
    private val finished = AtomicBoolean(false)
    private lateinit var parameters: JobParameters

    override fun onStartJob(params: JobParameters): Boolean {
        parameters = params
        stopRequested.set(false)
        finished.set(false)
        if (!ShareOcrScheduler.tryStart()) {
            jobFinished(params, false)
            return false
        }
        executor.execute {
            var remaining: ShareOcrStore.PendingSummary? = null
            try {
                remaining = runBatch(applicationContext)
            } catch (_: Exception) {
            } finally {
                finishOnce(false)
                ShareOcrScheduler.onBatchFinished(applicationContext, remaining)
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        stopRequested.set(true)
        return false
    }

    private fun finishOnce(reschedule: Boolean) {
        if (finished.compareAndSet(false, true)) {
            runCatching { jobFinished(parameters, reschedule) }
        }
    }

    private fun runBatch(context: Context): ShareOcrStore.PendingSummary? {
        val db = ShareOcrStore.open(context) ?: return null
        val started = SystemClock.elapsedRealtime()
        val engine = NativeOcrEngine()
        var summary: ShareOcrStore.PendingSummary? = null
        try {
            ShareOcrStore.resetInterrupted(db)
            ShareOcrStore.enqueueMissingLegacy(db)
            var processed = 0
            while (!stopRequested.get() && processed < 200 && SystemClock.elapsedRealtime() - started < 8 * 60_000L) {
                val now = System.currentTimeMillis()
                val job = ShareOcrStore.nextDue(db, now) ?: break
                ShareOcrStore.markRunning(db, job.itemId)
                processed++
                val file = File(job.localPath)
                if (!file.exists()) {
                    ShareOcrStore.markFailed(context, db, job.itemId, maxAttempts)
                    ShareOcrStore.notifyChanged(context, job.itemId, failed = 1)
                    continue
                }
                try {
                    if (job.kind == "image") {
                        val result = engine.recognizeImage(context, file)
                        val (md, heading, preview) = NativeOcrEngine.imageMarkdown(result, job.title, job.title, job.localPath)
                        val mdPath = ShareOcrStore.writeMarkdownAtomic(context, job.itemId, md)
                        ShareOcrStore.completeOcr(db, job, mdPath, preview, heading, updateTitle = true)
                    } else {
                        val result = engine.recognizePdf(file) { stopRequested.get() }
                        val (md, heading, preview) = NativeOcrEngine.pdfMarkdown(result, job.title, job.localPath)
                        val mdPath = ShareOcrStore.writeMarkdownAtomic(context, job.itemId, md)
                        ShareOcrStore.completeOcr(db, job, mdPath, preview, heading, updateTitle = false)
                    }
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
            summary = ShareOcrStore.pendingSummary(db)
        } finally {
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
