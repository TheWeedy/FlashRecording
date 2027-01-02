package com.pyynb.edu.recordmytime

import android.app.Activity
import android.app.TimePickerDialog
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.view.Gravity
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

class BedtimeNoteActivity : Activity() {
    private var endMinute = 120
    private var endEpoch = 0L
    private lateinit var editText: EditText
    private lateinit var cutoffButton: Button

    private fun dp(value: Int) = (value * resources.displayMetrics.density + .5f).toInt()

    private fun bg(colorHex: String, radiusDp: Int) = GradientDrawable().apply {
        setColor(Color.parseColor(colorHex))
        cornerRadius = dp(radiusDp).toFloat()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        buildUi()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        buildUi()
    }

    private fun buildUi() {
        endMinute = BedtimeReminder.noteEndMinute(applicationContext)
        val now = System.currentTimeMillis()
        val savedEpoch = BedtimeReminder.noteEndEpoch(applicationContext)
        endEpoch = if (savedEpoch > now) savedEpoch else BedtimeRules.resolveEndEpoch(now, endMinute)

        val root = FrameLayout(this).apply {
            fitsSystemWindows = true
            setBackgroundColor(0x66000000)
            setOnClickListener { finish() }
        }
        setContentView(root)

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = bg("#20233D", 22)
            setPadding(dp(20), dp(18), dp(20), dp(16))
            isClickable = true
        }
        val scroll = ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(card, FrameLayout.LayoutParams(
                (resources.displayMetrics.widthPixels - dp(32)).coerceAtMost(dp(460)),
                FrameLayout.LayoutParams.WRAP_CONTENT,
            ))
        }
        root.addView(scroll, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.CENTER,
        ))

        val title = TextView(this).apply {
            text = getString(R.string.bedtime_note_title)
            textSize = 19f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setTextColor(Color.WHITE)
        }
        card.addView(title)

        val notificationsOn = NotificationPreferences.bedtime(applicationContext)
        val subtitle = TextView(this).apply {
            text = getString(if (notificationsOn) R.string.bedtime_note_subtitle
                else R.string.bedtime_note_paused)
            textSize = 13f
            setTextColor(Color.parseColor("#CBC9FF"))
            setPadding(0, dp(6), 0, dp(14))
        }
        card.addView(subtitle)

        editText = EditText(this).apply {
            hint = getString(R.string.bedtime_note_hint)
            setText(BedtimeReminder.noteText(applicationContext))
            textSize = 16f
            minLines = 3
            maxLines = 6
            gravity = Gravity.TOP
            inputType = EditorInfo.TYPE_CLASS_TEXT or EditorInfo.TYPE_TEXT_FLAG_MULTI_LINE
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#8C90B8"))
            background = bg("#2E3356", 12)
            setPadding(dp(14), dp(12), dp(14), dp(12))
        }
        card.addView(editText, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { bottomMargin = dp(14) })

        val cutoffLabel = TextView(this).apply {
            text = getString(R.string.bedtime_note_cutoff_label)
            textSize = 13f
            setTextColor(Color.parseColor("#CBC9FF"))
        }
        card.addView(cutoffLabel)

        cutoffButton = Button(this).apply {
            textSize = 15f
            setTextColor(Color.WHITE)
            background = bg("#2E3356", 10)
            setPadding(dp(14), dp(8), dp(14), dp(8))
            setOnClickListener { pickCutoff() }
        }
        updateCutoffText()
        card.addView(cutoffButton, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply {
            topMargin = dp(6)
            bottomMargin = dp(16)
        })

        val buttons = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
        }
        val closeButton = Button(this).apply {
            text = getString(R.string.bedtime_note_turn_off)
            textSize = 14f
            setTextColor(Color.parseColor("#FFB4B4"))
            background = bg("#2E3356", 10)
            setOnClickListener {
                val resolved = if (endEpoch > System.currentTimeMillis()) endEpoch
                    else BedtimeRules.resolveEndEpoch(System.currentTimeMillis(), endMinute)
                BedtimeReminder.setNote(applicationContext, editText.text.toString().trim(), endMinute, resolved, false)
                Toast.makeText(applicationContext, R.string.bedtime_note_turned_off, Toast.LENGTH_SHORT).show()
                finish()
            }
        }
        val saveButton = Button(this).apply {
            text = getString(if (notificationsOn) R.string.bedtime_note_save
                else R.string.bedtime_note_save_only)
            textSize = 14f
            setTextColor(Color.WHITE)
            background = bg("#6C63FF", 10)
            setOnClickListener {
                val nowMs = System.currentTimeMillis()
                val resolved = if (endEpoch > nowMs) endEpoch else BedtimeRules.resolveEndEpoch(nowMs, endMinute)
                endEpoch = resolved
                BedtimeReminder.setNote(applicationContext, editText.text.toString().trim(), endMinute, resolved, true)
                val message = if (NotificationPreferences.bedtime(applicationContext))
                    R.string.bedtime_note_saved else R.string.bedtime_note_muted
                Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
                finish()
            }
        }
        buttons.addView(closeButton)
        buttons.addView(saveButton, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { leftMargin = dp(10) })
        card.addView(buttons)
    }

    private fun updateCutoffText() {
        val zone = ZoneId.systemDefault()
        val dt = Instant.ofEpochMilli(endEpoch).atZone(zone)
        val now = Instant.ofEpochMilli(System.currentTimeMillis()).atZone(zone)
        val prefix = when (dt.toLocalDate().toEpochDay() - now.toLocalDate().toEpochDay()) {
            0L -> getString(R.string.bedtime_today)
            1L -> getString(R.string.bedtime_tomorrow)
            else -> dt.format(DateTimeFormatter.ofPattern("MM-dd", Locale.ROOT))
        }
        val clock = String.format(Locale.ROOT, "%02d:%02d", endMinute / 60, endMinute % 60)
        cutoffButton.text = "$prefix $clock  ›"
    }

    private fun pickCutoff() {
        TimePickerDialog(this, { _, hour, minute ->
            endMinute = hour * 60 + minute
            endEpoch = BedtimeRules.resolveEndEpoch(System.currentTimeMillis(), endMinute)
            updateCutoffText()
        }, endMinute / 60, endMinute % 60, true).show()
    }
}
