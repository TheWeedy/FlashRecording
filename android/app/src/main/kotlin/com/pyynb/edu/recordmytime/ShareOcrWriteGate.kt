package com.pyynb.edu.recordmytime

import android.os.SystemClock

/**
 * Mutual exclusion between native share-import workers and backup restore.
 * Pause flips the gate closed immediately and waits for active writers to
 * finish; if they do not finish before the timeout, pause fails and the
 * restore must abort without switching files/database.
 */
object ShareOcrWriteGate {
    private val monitor = Object()
    private var paused = false
    private var active = 0

    fun beginWrite(): Boolean = synchronized(monitor) {
        if (paused) return false
        active++
        true
    }

    fun endWrite() {
        synchronized(monitor) {
            if (active > 0) active--
            if (active == 0) monitor.notifyAll()
        }
    }

    fun pause(timeoutMs: Long = 8000L): Boolean {
        synchronized(monitor) {
            paused = true
            val deadline = SystemClock.elapsedRealtime() + timeoutMs
            while (active > 0) {
                val remaining = deadline - SystemClock.elapsedRealtime()
                if (remaining <= 0) {
                    paused = false
                    monitor.notifyAll()
                    return false
                }
                try {
                    monitor.wait(remaining)
                } catch (_: InterruptedException) {
                    paused = false
                    monitor.notifyAll()
                    return false
                }
            }
            return true
        }
    }

    fun resume() {
        synchronized(monitor) {
            paused = false
            monitor.notifyAll()
        }
    }
}
