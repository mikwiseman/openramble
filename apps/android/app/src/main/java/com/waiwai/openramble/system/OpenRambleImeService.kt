package com.waiwai.openramble.system

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.drawable.GradientDrawable
import android.inputmethodservice.InputMethodService
import android.os.Handler
import android.os.Looper
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat
import androidx.core.content.res.ResourcesCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.waiwai.openramble.MainActivity
import com.waiwai.openramble.OpenRambleApp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.Skyline
import com.waiwai.openramble.model.TimeFormatting
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * OpenRamble Voice Keyboard: offline Bauspiel dictation directly into any Android app.
 *
 * Uses lightweight native views so it attaches in milliseconds with zero Compose
 * WindowRecomposer lifecycle pitfalls across Android OEMs.
 */
class OpenRambleImeService : InputMethodService() {
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var stateJob: Job? = null
    private var stripModeSnippets = false
    private var lastInsertedCount = 0

    private val handler = Handler(Looper.getMainLooper())
    private var backspaceRepeater: Runnable? = null

    private var statusView: TextView? = null
    private var skylineView: ImeSkylineView? = null
    private var recordButton: FrameLayout? = null
    private var recordFace: View? = null
    private var discardButton: TextView? = null
    private var undoButton: TextView? = null
    private var chipsRow: LinearLayout? = null
    private var stripToggle: TextView? = null

    private fun isDark(): Boolean =
        (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    private fun cPage() = if (isDark()) 0xFF161616.toInt() else 0xFFFBFAF6.toInt()
    private fun cInk() = if (isDark()) 0xFFFBFAF6.toInt() else 0xFF161616.toInt()
    private fun cGrey() = if (isDark()) 0xFFA5A29A.toInt() else 0xFF615F59.toInt()
    private fun cSoft() = if (isDark()) 0xFF302F2B.toInt() else 0xFFE9E5DA.toInt()
    private fun cRed() = if (isDark()) 0xFFF0503A.toInt() else 0xFFE03A26.toInt()
    private fun cRedRim() = if (isDark()) 0xFFB5382A.toInt() else 0xFFA82616.toInt()

    private fun dp(v: Float): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).toInt()

    override fun onCreateInputView(): View {
        val labelFont = ResourcesCompat.getFont(this, R.font.geologica_bauspiel_bold)
        val textFont = ResourcesCompat.getFont(this, R.font.geologica_bauspiel_light)

        val outer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(cPage())
            clipChildren = false
            clipToPadding = false
        }
        // Subtle Bauspiel divider separating keyboard from the page above it
        outer.addView(
            View(this).apply {
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1f))
                setBackgroundColor(cSoft())
            },
        )

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(cPage())
            clipChildren = false
            clipToPadding = false
            setPadding(dp(12f), dp(10f), dp(12f), dp(20f))
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { v, insets ->
            val nav = insets.getInsets(WindowInsetsCompat.Type.navigationBars()).bottom
            v.setPadding(dp(12f), dp(10f), dp(12f), maxOf(dp(20f), nav + dp(12f)))
            insets
        }
        outer.addView(root)

        // Top strip: Recent takes / Voice snippets chips
        val stripRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val toggle = makeSoftKey(this, "snippets", labelFont, 13f).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36f)).apply {
                marginEnd = dp(6f)
            }
            setPadding(dp(10f), 0, dp(10f), 0)
            setOnClickListener {
                stripModeSnippets = !stripModeSnippets
                rebuildChips(textFont)
            }
        }
        stripToggle = toggle
        stripRow.addView(toggle)

        val scroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val chips = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        chipsRow = chips
        scroll.addView(chips)
        stripRow.addView(scroll)
        root.addView(stripRow)

        // Middle stage: status + skyline + iconic red Record/Stop block + discard
        val stage = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(14f), 0, dp(14f))
        }

        val leftBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val sky = ImeSkylineView(this, cRed()).apply {
            layoutParams = LinearLayout.LayoutParams(dp(44f), dp(26f))
            visibility = View.GONE
        }
        skylineView = sky
        leftBox.addView(sky)

        val status = TextView(this).apply {
            text = "tap to speak offline"
            setTextColor(cGrey())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = textFont
            maxLines = 2
        }
        statusView = status
        leftBox.addView(status)
        stage.addView(leftBox)

        val recWrap = FrameLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(dp(76f), dp(82f)).apply {
                marginStart = dp(8f)
                marginEnd = dp(8f)
            }
            clipChildren = false
            clipToPadding = false
            contentDescription = "Dictate"
            setOnClickListener { onRecordTapped() }
        }
        val rim = View(this).apply {
            layoutParams = FrameLayout.LayoutParams(dp(72f), dp(72f), Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply {
                topMargin = dp(5f)
            }
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(cRedRim())
            }
        }
        val face = View(this).apply {
            layoutParams = FrameLayout.LayoutParams(dp(72f), dp(72f), Gravity.TOP or Gravity.CENTER_HORIZONTAL)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(cRed())
            }
        }
        recordFace = face
        recWrap.addView(rim)
        recWrap.addView(face)
        recordButton = recWrap
        stage.addView(recWrap)

        val rightBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val discard = makeSoftKey(this, "discard", labelFont, 13f).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(40f))
            setPadding(dp(12f), 0, dp(12f), 0)
            visibility = View.INVISIBLE
            setOnClickListener {
                container()?.dictation?.discardRecording()
            }
        }
        discardButton = discard
        rightBox.addView(discard)
        stage.addView(rightBox)
        root.addView(stage)

        // Bottom utility row: Next keyboard, Undo, Space, Return, Backspace
        val util = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val globe = makeSoftKey(this, "abc", labelFont, 14f).apply {
            layoutParams = LinearLayout.LayoutParams(dp(54f), dp(44f)).apply { marginEnd = dp(6f) }
            contentDescription = "Next keyboard"
            setOnClickListener {
                if (!switchToNextInputMethod(false)) {
                    (getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager)?.showInputMethodPicker()
                }
            }
        }
        util.addView(globe)

        val undo = makeSoftKey(this, "undo", labelFont, 14f).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(44f)).apply {
                marginEnd = dp(6f)
            }
            setPadding(dp(12f), 0, dp(12f), 0)
            visibility = View.GONE
            setOnClickListener {
                if (lastInsertedCount > 0) {
                    currentInputConnection?.deleteSurroundingText(lastInsertedCount, 0)
                    lastInsertedCount = 0
                    visibility = View.GONE
                }
            }
        }
        undoButton = undo
        util.addView(undo)

        val space = makeSoftKey(this, "space", labelFont, 14f).apply {
            layoutParams = LinearLayout.LayoutParams(0, dp(44f), 1f).apply { marginEnd = dp(6f) }
            setOnClickListener {
                currentInputConnection?.commitText(" ", 1)
                lastInsertedCount = 0
                undoButton?.visibility = View.GONE
            }
        }
        util.addView(space)

        val ret = makeSoftKey(this, "↵", labelFont, 16f).apply {
            layoutParams = LinearLayout.LayoutParams(dp(54f), dp(44f)).apply { marginEnd = dp(6f) }
            contentDescription = "Return"
            setOnClickListener {
                sendDefaultEditorAction(false)
                currentInputConnection?.commitText("\n", 1)
                lastInsertedCount = 0
                undoButton?.visibility = View.GONE
            }
        }
        util.addView(ret)

        val del = makeSoftKey(this, "⌫", labelFont, 16f).apply {
            layoutParams = LinearLayout.LayoutParams(dp(52f), dp(44f))
            contentDescription = "Delete"
            setOnTouchListener { v, event ->
                when (event.action) {
                    MotionEvent.ACTION_DOWN -> {
                        v.isPressed = true
                        currentInputConnection?.deleteSurroundingText(1, 0)
                        lastInsertedCount = 0
                        undoButton?.visibility = View.GONE
                        val r = object : Runnable {
                            override fun run() {
                                currentInputConnection?.deleteSurroundingText(1, 0)
                                handler.postDelayed(this, 65L)
                            }
                        }
                        backspaceRepeater = r
                        handler.postDelayed(r, 360L)
                        true
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        v.isPressed = false
                        backspaceRepeater?.let { handler.removeCallbacks(it) }
                        backspaceRepeater = null
                        true
                    }
                    else -> false
                }
            }
        }
        util.addView(del)
        root.addView(util)

        observeState(textFont)
        rebuildChips(textFont)
        return outer
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        lastInsertedCount = 0
        undoButton?.visibility = View.GONE
        rebuildChips(ResourcesCompat.getFont(this, R.font.geologica_bauspiel_light))
    }

    override fun onDestroy() {
        backspaceRepeater?.let { handler.removeCallbacks(it) }
        stateJob?.cancel()
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun container() = (application as? OpenRambleApp)?.container

    private fun onRecordTapped() {
        val c = container() ?: return
        val hasMic = ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        if (!hasMic || !c.modelSetup.isReady) {
            val intent = Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            startActivity(intent)
            return
        }

        if (c.dictation.ui.value.isRecording) {
            c.dictation.stopAndTranscribe { written ->
                if (written.isNotBlank()) {
                    insertText(written)
                }
            }
        } else {
            c.dictation.startRecording(forIme = true)
        }
    }

    private fun insertText(text: String) {
        val ic = currentInputConnection ?: return
        val before = ic.getTextBeforeCursor(1, 0)?.toString().orEmpty()
        val needsSpace = before.isNotEmpty() && !before.last().isWhitespace()
        val payload = if (needsSpace) " $text" else text
        ic.commitText(payload, 1)
        lastInsertedCount = payload.length
        undoButton?.visibility = View.VISIBLE
    }

    private fun observeState(textFont: android.graphics.Typeface?) {
        stateJob?.cancel()
        val c = container() ?: return
        stateJob = serviceScope.launch {
            launch {
                c.dictation.ui.collect { ui ->
                    val rec = ui.isRecording
                    val writing = ui.isTranscribing
                    discardButton?.visibility = if (rec) View.VISIBLE else View.INVISIBLE
                    skylineView?.visibility = if (rec) View.VISIBLE else View.GONE
                    skylineView?.updateHeights(ui.skylineHeights)

                    val faceDrawable = recordFace?.background as? GradientDrawable
                    if (faceDrawable != null) {
                        if (rec) {
                            faceDrawable.shape = GradientDrawable.RECTANGLE
                            faceDrawable.cornerRadius = dp(8f).toFloat()
                        } else {
                            faceDrawable.shape = GradientDrawable.OVAL
                        }
                    }

                    val hasMic = ContextCompat.checkSelfPermission(
                        this@OpenRambleImeService,
                        Manifest.permission.RECORD_AUDIO,
                    ) == PackageManager.PERMISSION_GRANTED

                    statusView?.text = when {
                        !c.modelSetup.isReady -> "tap to download voice model"
                        !hasMic -> "tap to allow microphone"
                        rec && ui.liveDraft.isNotBlank() -> ui.liveDraft
                        rec -> "listening · ${TimeFormatting.duration(ui.elapsedSec)}"
                        writing -> "writing…"
                        else -> "tap to speak offline"
                    }
                }
            }
            launch {
                c.takeStore.takes.collect { rebuildChips(textFont) }
            }
            launch {
                c.wordBook.snippets.collect { rebuildChips(textFont) }
            }
        }
    }

    private fun rebuildChips(textFont: android.graphics.Typeface?) {
        val row = chipsRow ?: return
        val c = container() ?: return
        row.removeAllViews()
        stripToggle?.text = if (stripModeSnippets) "recent" else "snippets"

        val items: List<Pair<String, String>> = if (stripModeSnippets) {
            c.wordBook.snippets.value.map { it.trigger to it.expansion }
        } else {
            c.takeStore.takes.value
                .filter { it.hasWords }
                .take(12)
                .map { preview(it.text) to it.text }
        }

        if (items.isEmpty()) {
            val hint = TextView(this).apply {
                text = if (stripModeSnippets) {
                    "Add voice snippets in OpenRamble."
                } else {
                    "Recent takes appear here, one tap to insert."
                }
                setTextColor(cGrey())
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                typeface = textFont
                setPadding(dp(6f), 0, dp(6f), 0)
            }
            row.addView(hint)
            return
        }

        for ((label, payload) in items) {
            val chip = makeSoftKey(this, label, textFont, 13f).apply {
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36f)).apply {
                    marginEnd = dp(6f)
                }
                setPadding(dp(10f), 0, dp(10f), 0)
                setOnClickListener { insertText(payload) }
            }
            row.addView(chip)
        }
    }

    private fun makeSoftKey(
        context: Context,
        label: String,
        font: android.graphics.Typeface?,
        sp: Float,
    ): TextView = TextView(context).apply {
        text = label
        gravity = Gravity.CENTER
        setTextColor(cInk())
        setTextSize(TypedValue.COMPLEX_UNIT_SP, sp)
        typeface = font
        maxLines = 1
        background = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(3f).toFloat()
            setColor(cSoft())
        }
    }

    private fun preview(text: String): String {
        val oneLine = text.trim().replace(Regex("\\s+"), " ")
        return if (oneLine.length <= 32) oneLine else oneLine.take(31) + "…"
    }

    private class ImeSkylineView(context: Context, color: Int) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color }
        private var heights: List<Int> = List(Skyline.COLUMNS) { 1 }
        private val rect = RectF()

        fun updateHeights(next: List<Int>) {
            if (heights != next) {
                heights = next
                invalidate()
            }
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val cols = Skyline.COLUMNS
            val rows = Skyline.ROWS
            val gap = width * 0.08f
            val colW = (width - gap * (cols - 1)) / cols
            val rowH = (height - gap * (rows - 1)) / rows
            val radius = colW * 0.2f
            for (c in 0 until cols) {
                val h = heights.getOrElse(c) { 1 }.coerceIn(1, rows)
                val x = c * (colW + gap)
                for (r in 0 until h) {
                    val y = height - (r + 1) * rowH - r * gap
                    rect.set(x, y, x + colW, y + rowH)
                    canvas.drawRoundRect(rect, radius, radius, paint)
                }
            }
        }
    }
}
