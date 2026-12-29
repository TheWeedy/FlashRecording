package com.pyynb.edu.recordmytime

import java.time.ZonedDateTime

/** The repeating local-time window shown by the home-screen widget. */
enum class BedtimePhase {
    HIDDEN,
    COUNTDOWN,
    OVERTIME,
}

/**
 * Resolves one work-to-bedtime cycle, including the post-bedtime overtime period.
 *
 * The cycle starts at the most recent end-of-work boundary.  When bedtime is
 * earlier than end-of-work it belongs to the following local day.  Overtime
 * ends at the first record-day boundary at or after bedtime.
 */
internal data class BedtimeWindow(
    val phase: BedtimePhase,
    val nextChange: ZonedDateTime,
    val startedAt: ZonedDateTime,
) {
    val active: Boolean get() = phase == BedtimePhase.COUNTDOWN
    val overtime: Boolean get() = phase == BedtimePhase.OVERTIME

    companion object {
        fun at(now: ZonedDateTime, offWork: Int, bedtime: Int, dayStartHour: Int): BedtimeWindow {
            require(offWork in 0..1439 && bedtime in 0..1439 && offWork != bedtime)

            require(dayStartHour in 0..23)
            val today = now.toLocalDate()
            fun boundary(day: java.time.LocalDate, minute: Int) =
                day.atTime(minute / 60, minute % 60).atZone(now.zone)

            val todayOffWork = boundary(today, offWork)
            val cycleDay = if (now.isBefore(todayOffWork)) today.minusDays(1) else today
            val start = boundary(cycleDay, offWork)
            val end = boundary(
                if (bedtime < offWork) cycleDay.plusDays(1) else cycleDay,
                bedtime,
            )
            val nextStart = boundary(cycleDay.plusDays(1), offWork)

            val cutoff = boundary(end.toLocalDate(), dayStartHour * 60)
            val rollover = if (cutoff.isBefore(end)) {
                boundary(end.toLocalDate().plusDays(1), dayStartHour * 60)
            } else cutoff
            val hideAt = minOf(rollover, nextStart)
            return when {
                now.isBefore(end) -> BedtimeWindow(BedtimePhase.COUNTDOWN, end, start)
                now.isBefore(hideAt) -> BedtimeWindow(BedtimePhase.OVERTIME, hideAt, end)
                else -> BedtimeWindow(BedtimePhase.HIDDEN, nextStart, nextStart)
            }
        }
    }
}
