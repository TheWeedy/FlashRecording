package com.pyynb.edu.recordmytime

import java.time.Duration
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZonedDateTime

object BedtimeRules {
    const val STAGE_NORMAL = 0
    const val STAGE_YELLOW_3H = 1
    const val STAGE_ORANGE_2H = 2
    const val STAGE_ORANGE_RED_1H = 3
    const val STAGE_OVERTIME = 4

    internal fun stage(now: ZonedDateTime, window: BedtimeWindow): Int {
        if (window.overtime) return STAGE_OVERTIME
        if (!window.active) return STAGE_NORMAL
        val remainingSeconds = Duration.between(now, window.nextChange).seconds
        return when {
            remainingSeconds <= 3600L -> STAGE_ORANGE_RED_1H
            remainingSeconds <= 2 * 3600L -> STAGE_ORANGE_2H
            remainingSeconds <= 3 * 3600L -> STAGE_YELLOW_3H
            else -> STAGE_NORMAL
        }
    }

    internal fun nextWidgetRefresh(now: ZonedDateTime, window: BedtimeWindow): ZonedDateTime {
        val candidates = mutableListOf(window.nextChange)
        if (window.active) {
            for (hours in listOf(3L, 2L, 1L)) {
                val threshold = window.nextChange.minusHours(hours)
                if (threshold.isAfter(now)) candidates.add(threshold)
            }
        }
        return candidates.minByOrNull { it.toInstant().toEpochMilli() } ?: window.nextChange
    }

    fun bedtimeAfter(now: ZonedDateTime, bedtimeMinutes: Int): ZonedDateTime {
        require(bedtimeMinutes in 0..1439)
        val time = LocalTime.of(bedtimeMinutes / 60, bedtimeMinutes % 60)
        val today = now.toLocalDate()
        for (offset in -1L..2L) {
            val candidate = today.plusDays(offset).atTime(time).atZone(now.zone)
            if (candidate.isAfter(now)) return candidate
        }
        return today.plusDays(2).atTime(time).atZone(now.zone)
    }

    data class ReminderSlot(val hours: Int, val triggerAt: ZonedDateTime)

    fun reminderSlots(now: ZonedDateTime, bedtimeMinutes: Int): List<ReminderSlot> {
        val end = bedtimeAfter(now, bedtimeMinutes)
        val minLead = now.plusSeconds(5)
        return listOf(3, 2, 1).map { hours ->
            var trigger = end.minusHours(hours.toLong())
            if (!trigger.isAfter(minLead)) trigger = end.plusDays(1).minusHours(hours.toLong())
            ReminderSlot(hours, trigger)
        }
    }

    fun resolveEndEpoch(nowEpochMs: Long, endMinuteOfDay: Int, zone: java.time.ZoneId = java.time.ZoneId.systemDefault()): Long {
        require(endMinuteOfDay in 0..1439)
        val now = java.time.Instant.ofEpochMilli(nowEpochMs).atZone(zone)
        val time = LocalTime.of(endMinuteOfDay / 60, endMinuteOfDay % 60)
        val todayCandidate = now.toLocalDate().atTime(time).atZone(zone)
        val chosen = if (todayCandidate.toInstant().toEpochMilli() > nowEpochMs) todayCandidate
            else now.toLocalDate().plusDays(1).atTime(time).atZone(zone)
        return chosen.toInstant().toEpochMilli()
    }

    fun isSameLocalDay(a: ZonedDateTime, b: ZonedDateTime): Boolean =
        a.toLocalDate() == LocalDate.from(b)
}
