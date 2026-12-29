package com.pyynb.edu.recordmytime

import java.time.ZoneId
import java.time.ZonedDateTime

fun main() {
    val zone = ZoneId.of("Asia/Shanghai")
    val day = ZonedDateTime.parse("2026-12-28T18:00:00+08:00[Asia/Shanghai]")

    val far = BedtimeWindow.at(day.withHour(19), 1080, 1380, 4)
    check(BedtimeRules.stage(day.withHour(19), far) == BedtimeRules.STAGE_NORMAL)
    val at3h = day.withHour(20)
    val w3 = BedtimeWindow.at(at3h, 1080, 1380, 4)
    check(BedtimeRules.stage(at3h, w3) == BedtimeRules.STAGE_YELLOW_3H)
    check(BedtimeRules.stage(day.withHour(21), BedtimeWindow.at(day.withHour(21), 1080, 1380, 4)) == BedtimeRules.STAGE_ORANGE_2H)
    check(BedtimeRules.stage(day.withHour(21).plusMinutes(1), BedtimeWindow.at(day.withHour(21).plusMinutes(1), 1080, 1380, 4)) == BedtimeRules.STAGE_ORANGE_2H)
    check(BedtimeRules.stage(day.withHour(22), BedtimeWindow.at(day.withHour(22), 1080, 1380, 4)) == BedtimeRules.STAGE_ORANGE_RED_1H)
    check(BedtimeRules.nextWidgetRefresh(at3h.minusMinutes(10), BedtimeWindow.at(at3h.minusMinutes(10), 1080, 1380, 4)) == at3h)
    check(BedtimeRules.nextWidgetRefresh(day.withHour(21).plusMinutes(20), BedtimeWindow.at(day.withHour(21).plusMinutes(20), 1080, 1380, 4)) == day.withHour(22))
    val overtime = BedtimeWindow.at(day.withHour(23).plusMinutes(30), 1080, 1380, 4)
    check(BedtimeRules.stage(day.withHour(23).plusMinutes(30), overtime) == BedtimeRules.STAGE_OVERTIME)

    val slots = BedtimeRules.reminderSlots(ZonedDateTime.of(2026, 12, 28, 19, 0, 0, 0, zone), 23 * 60)
    check(slots.map { it.hours } == listOf(3, 2, 1))
    check(slots.map { it.triggerAt.toLocalTime().toString() } == listOf("20:00", "21:00", "22:00"))
    check(slots.all { it.triggerAt.isAfter(ZonedDateTime.of(2026, 12, 28, 19, 0, 0, 0, zone)) })
    val partial = BedtimeRules.reminderSlots(ZonedDateTime.of(2026, 12, 28, 21, 30, 0, 0, zone), 23 * 60)
    check(partial[0].triggerAt.dayOfMonth == 29)
    check(partial[1].triggerAt.dayOfMonth == 29)
    check(partial[2].triggerAt.dayOfMonth == 28)

    val nowMs = ZonedDateTime.of(2026, 12, 28, 21, 30, 0, 0, zone).toInstant().toEpochMilli()
    val endNext2am = BedtimeRules.resolveEndEpoch(nowMs, 120, zone)
    check(ZonedDateTime.ofInstant(java.time.Instant.ofEpochMilli(endNext2am), zone).toString().startsWith("2026-12-29T02:00"))
    val endNext8pm = BedtimeRules.resolveEndEpoch(nowMs, 20 * 60, zone)
    check(ZonedDateTime.ofInstant(java.time.Instant.ofEpochMilli(endNext8pm), zone).dayOfMonth == 29)

    val png = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
    val p1 = ShareImportPolicy.detect("application/octet-stream", "no-extension", png)
    check(p1.kind == "image" && p1.mime == "image/png" && p1.extension == ".png")
    val pdfBytes = "%PDF-1.4".toByteArray()
    val p2 = ShareImportPolicy.detect("*/*", "photo.jpg", pdfBytes)
    check(p2.kind == "pdf" && p2.extension == ".pdf")
    val p3 = ShareImportPolicy.detect("text/plain", "../../bad name.txt", byteArrayOf(65))
    check(p3.kind == "text" && ShareImportPolicy.cleanName("../../a/b.png", "image/png") == "b.png")
    check(ShareImportPolicy.titleFromText("\n  标题第一行  \n第二行").let { it == "标题第一行" })

    println("BedtimeRules and ShareImportPolicy checks passed")
}
