package com.pyynb.edu.recordmytime

import java.time.Duration
import java.time.ZonedDateTime

// Standalone JVM regression checks; no Android device or test dependencies required.
fun main() {
    val day = ZonedDateTime.parse("2026-12-21T00:00:00+08:00[Asia/Shanghai]")
    for (hour in listOf(0, 4)) {
        for ((start, end) in listOf(1080 to 1380, 1070 to 30, 1080 to 0, 1080 to 240, 0 to 1)) {
            val duration = (end - start + 1440) % 1440
            val cutoff = minOf(1440, duration + (hour * 60 - end + 1440) % 1440)
            for (minute in 0..1439) {
                val now = day.plusMinutes(minute.toLong())
                val window = BedtimeWindow.at(now, start, end, hour)
                val elapsed = (minute - start + 1440) % 1440
                check(window.active == (elapsed < duration))
                check(window.overtime == (elapsed in duration until cutoff))
                val next = if (window.active) duration else if (window.overtime) cutoff else 1440
                check(window.nextChange == now.plusMinutes((next - elapsed).toLong()))
                if (window.overtime) check(window.startedAt == now.minusMinutes((elapsed - duration).toLong()))
            }
        }
    }
    check(runCatching { BedtimeWindow.at(day, 0, 0, 4) }.isFailure)
    check(runCatching { BedtimeWindow.at(day, -1, 100, 4) }.isFailure)
    check(runCatching { BedtimeWindow.at(day, 100, 1440, 4) }.isFailure)
    val late = BedtimeWindow.at(day.plusHours(23).plusMinutes(30), 1080, 1380, 4)
    check(late.phase == BedtimePhase.OVERTIME)
    check(late.startedAt == day.withHour(23))
    check(late.nextChange == day.plusDays(1).withHour(4))
    check(BedtimeWindow.at(late.nextChange, 1080, 1380, 4).phase == BedtimePhase.HIDDEN)
    val spring = ZonedDateTime.parse("2026-03-07T22:00:00-05:00[America/New_York]")
    val fall = ZonedDateTime.parse("2026-10-31T22:00:00-04:00[America/New_York]")
    for ((now, hours) in listOf(spring to 4L, fall to 6L)) {
        check(Duration.between(now, BedtimeWindow.at(now, 1080, 180, 4).nextChange).toHours() == hours)
    }
    println("14400 minute boundaries, invalid inputs and DST checks passed")
}
