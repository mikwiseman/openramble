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
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.annotation.StringRes
import androidx.compose.ui.graphics.toArgb
import androidx.core.content.ContextCompat
import androidx.core.content.res.ResourcesCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.waiwai.openramble.MainActivity
import com.waiwai.openramble.model.Appearance
import com.waiwai.openramble.OpenRambleApp
import com.waiwai.openramble.R
import com.waiwai.openramble.model.LabelCase
import com.waiwai.openramble.model.Notice
import com.waiwai.openramble.model.Skyline
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.model.ToneStyle
import com.waiwai.openramble.ui.components.voiceBarHeight
import com.waiwai.openramble.ui.theme.Bauspiel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.lang.ref.WeakReference

/**
 * OpenRamble Voice Keyboard: offline dictation directly into any Android app.
 *
 * Uses lightweight native views so it attaches in milliseconds with zero Compose
 * WindowRecomposer lifecycle pitfalls across Android OEMs.
 */
class OpenRambleImeService : InputMethodService() {
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var stateJob: Job? = null
    private var stripModeSnippets = true
    private var lastInsertedCount = 0

    private val editor = ImeEditorSession<InputConnection>()
    private var recordingEditor: WeakReference<InputConnection>? = null

    private val handler = Handler(Looper.getMainLooper())
    private var backspaceRepeater: Runnable? = null

    private var statusView: TextView? = null
    private var skylineView: ImeSkylineView? = null
    private var recordButton: FrameLayout? = null
    private var recordFace: ImageView? = null
    private var discardButton: TextView? = null
    private var undoButton: View? = null
    private var chipsRow: LinearLayout? = null
    private var snippetsKey: TextView? = null
    private var recentKey: TextView? = null
    private var stylePillKey: TextView? = null
    private var ghostSign: TextView? = null
    private var currentHostPackage: String? = null

    /** The keyboard's words: a context in the language chosen in the app. */
    private var strings: Context = this
    private var builtInLanguage: String? = null

    /** The way the keyboard's own sentences run, whatever their first letter is. */
    private var ownTextDirection = View.TEXT_DIRECTION_LTR

    /** A sentence from the strings. */
    private fun text(@StringRes id: Int, vararg args: Any): String = strings.getString(id, *args)

    /** A key or a state from the strings, written the way the app writes labels. */
    private fun label(@StringRes id: Int, vararg args: Any): String = LabelCase.text(text(id, *args))

    private var builtInDark = false

    private fun isDark(): Boolean = when (container()?.settings?.state?.value?.appearance) {
        Appearance.DARK -> true
        Appearance.LIGHT -> false
        else -> (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
    }

    private val palette get() = if (isDark()) Bauspiel.DarkPalette else Bauspiel.LightPalette

    private fun dp(v: Float): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).toInt()

    override fun onCreateInputView(): View {
        val labelFont = ResourcesCompat.getFont(this, R.font.onest_medium)
        val textFont = ResourcesCompat.getFont(this, R.font.onest_regular)

        // The keyboard appears inside other apps, so it asks for the app's
        // language itself and lays its rows out the way that language runs.
        strings = AppLanguage.localized(this)
        val locale = AppLanguage.locale(strings)
        builtInLanguage = AppLanguage.current(this)
        builtInDark = isDark()
        val rightToLeft = TextUtils.getLayoutDirectionFromLocale(locale) == View.LAYOUT_DIRECTION_RTL
        val direction = if (rightToLeft) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
        ownTextDirection = if (rightToLeft) View.TEXT_DIRECTION_RTL else View.TEXT_DIRECTION_LTR

        val outer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutDirection = direction
            background = GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                intArrayOf(palette.page.toArgb(), palette.soft.toArgb()))
            clipChildren = false
            clipToPadding = false
        }
        // Subtle Bauspiel divider separating keyboard from the page above it
        outer.addView(
            View(this).apply {
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1f))
                setBackgroundColor(palette.soft.toArgb())
            },
        )

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(palette.page.toArgb())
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

        // Top strip: explicit mode keys (Snippets / Recent) + chips
        val stripRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val snippetsBtn = makeSoftKey(this, label(R.string.ime_snippets), labelFont, 13f).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36f)).apply {
                marginEnd = dp(6f)
            }
            setPadding(dp(10f), 0, dp(10f), 0)
            setOnClickListener {
                stripModeSnippets = true
                rebuildChips(textFont)
            }
        }
        snippetsKey = snippetsBtn
        stripRow.addView(snippetsBtn)

        val recentBtn = makeSoftKey(this, label(R.string.ime_recent), labelFont, 13f).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36f)).apply {
                marginEnd = dp(6f)
            }
            setPadding(dp(10f), 0, dp(10f), 0)
            setOnClickListener {
                stripModeSnippets = false
                rebuildChips(textFont)
            }
        }
        recentKey = recentBtn
        stripRow.addView(recentBtn)

        // #13 Quick Style Pill: 1-tap Auto / Casual / Prose / Literal toggle right on the IME bar.
        val initialStyle = container()?.settings?.state?.value?.toneStyle ?: ToneStyle.AUTO
        val stylePill = makeSoftKey(this, initialStyle.pillLabel, labelFont, 12f).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36f)).apply {
                marginEnd = dp(6f)
            }
            setPadding(dp(10f), 0, dp(10f), 0)
            contentDescription = "Style: ${initialStyle.pillLabel}"
            setOnClickListener {
                val settings = container()?.settings ?: return@setOnClickListener
                val next = settings.state.value.toneStyle.nextPill()
                settings.setToneStyle(next)
                updateStylePill(next)
            }
        }
        stylePillKey = stylePill
        updateStylePill(initialStyle)
        stripRow.addView(stylePill)

        // Says that the next dictation is not kept. The switch itself is in the app.
        val ghost = makeSoftKey(this, "Ghost", labelFont, 12f).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36f)).apply {
                marginEnd = dp(6f)
            }
            setPadding(dp(10f), 0, dp(10f), 0)
            contentDescription = "Ghost mode"
            setTextColor(palette.onInk.toArgb())
            (background as? GradientDrawable)?.setColor(palette.ink.toArgb())
            visibility = if (container()?.ghostMode?.isActive?.value == true) View.VISIBLE else View.GONE
        }
        ghostSign = ghost
        stripRow.addView(ghost)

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

        // Middle stage: status + skyline + Record/Stop + discard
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
        val sky = ImeSkylineView(this, palette.live.toArgb(), rightToLeft).apply {
            layoutParams = LinearLayout.LayoutParams(dp(28f), dp(28f))
            visibility = View.GONE
        }
        skylineView = sky
        leftBox.addView(sky)

        val status = TextView(this).apply {
            text = label(R.string.ime_tap_to_speak)
            textDirection = ownTextDirection
            setTextColor(palette.secondary.toArgb())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            typeface = textFont
            // Three lines fit beside Record; "tap and speak without the
            // internet" takes all three in Hungarian and Lithuanian. Anything
            // longer ends in an ellipsis rather than losing its last word.
            maxLines = 3
            ellipsize = TextUtils.TruncateAt.END
            textAlignment = View.TEXT_ALIGNMENT_VIEW_START
        }
        statusView = status
        leftBox.addView(status)
        stage.addView(leftBox)

        val recWrap = FrameLayout(this).apply {
            val target = dp(Bauspiel.Size.record.value)
            layoutParams = LinearLayout.LayoutParams(target, target).apply {
                marginStart = dp(8f)
                marginEnd = dp(8f)
            }
            clipChildren = false
            clipToPadding = false
            contentDescription = text(R.string.tile_label)
            setOnClickListener { onRecordTapped() }
            // Keep accessibility clicks, but start capturing at touch down.
            // The keyboard commits a released phrase at the current cursor.
            var beganHere = false
            setOnTouchListener { view, event ->
                when (event.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        beganHere = mic() == ImeMic.READY
                        view.performClick()
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        if (beganHere && mic() == ImeMic.LISTENING) {
                            if (event.actionMasked == MotionEvent.ACTION_CANCEL) {
                                recordingEditor = null
                                container()?.dictation?.discardRecording()
                            } else if (event.eventTime - event.downTime >= 400L) {
                                view.performClick()
                            }
                        }
                        beganHere = false
                    }
                }
                true
            }
        }
        val face = ImageView(this).apply {
            val side = dp(Bauspiel.Size.recordFace.value)
            layoutParams = FrameLayout.LayoutParams(side, side, Gravity.CENTER)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(palette.page.toArgb())
                setStroke(dp(1f), palette.glassEdge.toArgb())
            }
            setPadding(dp(7f), dp(7f), dp(7f), dp(7f))
            setImageDrawable(GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Bauspiel.Brand.dot.toArgb())
            })
        }
        recordFace = face
        recWrap.addView(face)
        recordButton = recWrap
        stage.addView(recWrap)

        val rightBox = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val discard = makeSoftKey(this, label(R.string.action_discard), labelFont, 13f).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(44f))
            setPadding(dp(12f), 0, dp(12f), 0)
            visibility = View.INVISIBLE
            setOnClickListener {
                if (mic() == ImeMic.LISTENING) container()?.dictation?.discardRecording()
            }
        }
        discardButton = discard
        rightBox.addView(discard)
        stage.addView(rightBox)
        root.addView(stage)

        // Bottom utility row: Next keyboard, Undo, Space, Return, Backspace.
        // It keeps its places in every language, as the keys of a keyboard do:
        // Return and Backspace are on the right on a Hebrew keyboard too.
        val util = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            layoutDirection = View.LAYOUT_DIRECTION_LTR
            gravity = Gravity.CENTER_VERTICAL
        }

        val globe = iconKey(R.drawable.bs_ic_globe).apply {
            layoutParams = LinearLayout.LayoutParams(dp(54f), dp(44f)).apply { marginEnd = dp(6f) }
            contentDescription = text(R.string.ime_next_keyboard)
            setOnClickListener {
                if (!switchToNextInputMethod(false)) {
                    (getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager)?.showInputMethodPicker()
                }
            }
        }
        util.addView(globe)

        val undo = iconKey(R.drawable.bs_ic_undo).apply {
            layoutParams = LinearLayout.LayoutParams(dp(44f), dp(44f)).apply { marginEnd = dp(6f) }
            contentDescription = text(R.string.ime_undo)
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

        val space = makeSoftKey(this, label(R.string.ime_space), labelFont, 14f).apply {
            layoutParams = LinearLayout.LayoutParams(0, dp(44f), 1f).apply { marginEnd = dp(6f) }
            setOnClickListener {
                currentInputConnection?.commitText(" ", 1)
                lastInsertedCount = 0
                undoButton?.visibility = View.GONE
            }
        }
        util.addView(space)

        val ret = iconKey(R.drawable.bs_ic_return).apply {
            layoutParams = LinearLayout.LayoutParams(dp(54f), dp(44f)).apply { marginEnd = dp(6f) }
            contentDescription = text(R.string.ime_return)
            setOnClickListener {
                sendDefaultEditorAction(false)
                currentInputConnection?.commitText("\n", 1)
                lastInsertedCount = 0
                undoButton?.visibility = View.GONE
            }
        }
        util.addView(ret)

        val del = iconKey(R.drawable.bs_ic_backspace).apply {
            layoutParams = LinearLayout.LayoutParams(dp(52f), dp(44f))
            contentDescription = text(R.string.ime_backspace)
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

    override fun onStartInput(attribute: EditorInfo?, restarting: Boolean) {
        super.onStartInput(attribute, restarting)
        currentHostPackage = attribute?.packageName
        if (restarting) editor.current(currentInputConnection) else editor.finish()
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        currentHostPackage = info?.packageName ?: currentHostPackage
        editor.start(currentInputConnection, restarting)
        // The language may have been changed in the app since the keys were drawn.
        if (AppLanguage.current(this) != builtInLanguage || builtInDark != isDark()) {
            setInputView(onCreateInputView())
        }
        lastInsertedCount = 0
        undoButton?.visibility = View.GONE
        observeState(ResourcesCompat.getFont(this, R.font.onest_regular))
        rebuildChips(ResourcesCompat.getFont(this, R.font.onest_regular))
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        editor.finish()
        super.onFinishInputView(finishingInput)
    }

    override fun onFinishInput() {
        editor.finish()
        super.onFinishInput()
    }

    override fun onUnbindInput() {
        editor.finish()
        super.onUnbindInput()
    }

    override fun onDestroy() {
        editor.finish()
        backspaceRepeater?.let { handler.removeCallbacks(it) }
        stateJob?.cancel()
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun container() = (application as? OpenRambleApp)?.container

    private fun mic(): ImeMic? {
        val c = container() ?: return null
        val micAllowed = ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        return ImeMic.of(c.dictation.ui.value, c.modelSetup.isReady, micAllowed)
    }

    private fun onRecordTapped() {
        val c = container() ?: return
        val mic = mic()
        // Only the clearly labelled line beside the key may leave the host field.
        if (mic != ImeMic.READY && mic != ImeMic.LISTENING) return
        if (mic == ImeMic.LISTENING) {
            var target = recordingEditor?.takeIf { it === editor.current(currentInputConnection) }
            recordingEditor = null
            val service = WeakReference(this)
            val hostPkg = currentHostPackage
            val style = c.settings.state.value.toneStyle
            c.dictation.stopAndTranscribe(
                toneStyle = style,
                targetPackage = hostPkg,
            ) { written ->
                val once = target
                target = null
                once != null && written.isNotBlank() && service.get()?.insertText(written, once) == true
            }
        } else {
            val target = editor.current(currentInputConnection)
            recordingEditor = if (c.dictation.startRecording(forIme = true)) target else null
        }
    }

    /** `false` when the words did not reach the field. */
    private fun insertText(text: String, target: WeakReference<InputConnection>? = null): Boolean {
        val ic = currentInputConnection
        val active = editor.current(ic)
        if (ic == null || (target != null && target !== active)) return false
        val needsSpace = ic.getTextBeforeCursor(1, 0)?.lastOrNull()?.isWhitespace() == false
        val payload = if (needsSpace) " $text" else text
        if (target != null && target !== editor.current(currentInputConnection)) return false
        if (!ic.commitText(payload, 1)) return false
        if (target != null && target !== editor.current(currentInputConnection)) return true
        lastInsertedCount = payload.length
        undoButton?.visibility = View.VISIBLE
        return true
    }

    private fun observeState(textFont: android.graphics.Typeface?) {
        stateJob?.cancel()
        val c = container() ?: return
        stateJob = serviceScope.launch {
            launch {
                c.dictation.ui.collect { ui ->
                    val mic = mic() ?: return@collect
                    val rec = mic == ImeMic.LISTENING
                    val inApp = mic == ImeMic.APP_PAUSED || mic == ImeMic.APP_RECORDING
                    discardButton?.visibility = if (rec) View.VISIBLE else View.INVISIBLE
                    skylineView?.visibility = if (rec) View.VISIBLE else View.GONE
                    skylineView?.updateHeights(ui.skylineHeights)

                    recordFace?.let { face ->
                        if (face.isSelected != rec) {
                            face.isSelected = rec
                            val core = face.drawable as GradientDrawable
                            core.shape = if (rec) GradientDrawable.RECTANGLE else GradientDrawable.OVAL
                            core.cornerRadius = dp(6f).toFloat()
                            val inset = dp(if (rec) 19f else 7f)
                            face.setPadding(inset, inset, inset, inset)
                            if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
                                face.scaleX = if (rec) 1.08f else .92f
                                face.scaleY = face.scaleX
                                face.animate().scaleX(1f).scaleY(1f).setDuration(180).start()
                            }
                        }
                    }

                    val setupNeeded = mic == ImeMic.NEEDS_MODEL || mic == ImeMic.NEEDS_MICROPHONE
                    val opensApp = setupNeeded || inApp
                    statusView?.setOnClickListener(if (opensApp) View.OnClickListener {
                        startActivity(
                            when (mic) {
                                ImeMic.NEEDS_MODEL -> MainActivity.routeIntent(this@OpenRambleImeService, MainActivity.ROUTE_MODEL)
                                ImeMic.NEEDS_MICROPHONE -> MainActivity.routeIntent(this@OpenRambleImeService, MainActivity.ROUTE_MIC)
                                else -> Intent(this@OpenRambleImeService, MainActivity::class.java)
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                            },
                        )
                    } else null)
                    statusView?.isClickable = opensApp
                    statusView?.isFocusable = opensApp
                    statusView?.minimumHeight = if (opensApp) dp(48f) else 0
                    statusView?.gravity = Gravity.CENTER_VERTICAL
                    val micWorks = rec || mic == ImeMic.READY
                    recordButton?.isEnabled = micWorks
                    recordButton?.alpha = if (micWorks) 1f else 0.45f
                    recordButton?.contentDescription =
                        text(if (rec) R.string.record_stop else R.string.tile_label)

                    // The person's own words run the way they are written; the
                    // keyboard's own words run the way its language does.
                    val showsDraft = rec && ui.liveDraft.isNotBlank()
                    statusView?.textDirection =
                        if (showsDraft) View.TEXT_DIRECTION_FIRST_STRONG else ownTextDirection
                    statusView?.text = when (mic) {
                        ImeMic.NEEDS_MODEL -> label(R.string.ime_tap_download)
                        ImeMic.NEEDS_MICROPHONE -> label(R.string.ime_tap_allow_mic)
                        ImeMic.APP_PAUSED -> text(R.string.ime_paused_in_app)
                        ImeMic.APP_RECORDING -> text(R.string.first_run_reason_busy)
                        ImeMic.LISTENING ->
                            if (showsDraft) ui.liveDraft
                            else label(R.string.ime_listening, TimeFormatting.duration(ui.elapsedSec))
                        ImeMic.WRITING -> label(R.string.state_writing_now)
                        // Why the last dictation put no words here, when there is a reason to tell.
                        ImeMic.READY -> when (val notice = ui.notice) {
                            is Notice.Error -> notice.text
                            is Notice.Message -> notice.text
                            else -> label(R.string.ime_tap_to_speak)
                        }
                    }
                }
            }
            launch {
                c.ghostMode.isActive.collect { on ->
                    ghostSign?.visibility = if (on) View.VISIBLE else View.GONE
                }
            }
            launch {
                c.takeStore.takes.collect { rebuildChips(textFont) }
            }
            launch {
                c.wordBook.snippets.collect { rebuildChips(textFont) }
            }
            launch {
                c.settings.state.collect { s ->
                    updateStylePill(s.toneStyle)
                }
            }
        }
    }

    private fun updateStylePill(style: ToneStyle) {
        val pill = stylePillKey ?: return
        pill.text = style.pillLabel
        pill.contentDescription = "Style: ${style.pillLabel}"
        val active = style != ToneStyle.AUTO
        pill.setTextColor((if (active) palette.onInk else palette.ink).toArgb())
        (pill.background as? GradientDrawable)?.setColor((if (active) palette.ink else palette.soft).toArgb())
    }

    private fun styleModeKey(key: TextView?, active: Boolean) {
        key ?: return
        key.setTextColor((if (active) palette.onInk else palette.ink).toArgb())
        (key.background as? GradientDrawable)?.setColor((if (active) palette.ink else palette.card).toArgb())
    }

    private fun rebuildChips(textFont: android.graphics.Typeface?) {
        val row = chipsRow ?: return
        val c = container() ?: return
        row.removeAllViews()
        val allowRecent = c.settings.state.value.let { it.showRecentDictationsOnKeyboard && !it.coverHistoryText }
        val showSnippets = stripModeSnippets || !allowRecent
        snippetsKey?.visibility = if (allowRecent) View.VISIBLE else View.GONE
        recentKey?.visibility = if (allowRecent) View.VISIBLE else View.GONE
        styleModeKey(snippetsKey, active = showSnippets)
        styleModeKey(recentKey, active = !showSnippets)

        val items: List<Pair<String, String>> = if (showSnippets) {
            c.wordBook.snippets.value.map { it.trigger to it.expansion }
        } else {
            c.takeStore.takes.value
                .filter { it.hasWords && !it.voiceLockSuppressed }
                .take(12)
                .map { preview(it.text) to it.text }
        }

        if (items.isEmpty()) {
            val hint = TextView(this).apply {
                text = text(if (showSnippets) R.string.ime_snippets_hint else R.string.ime_recent_hint)
                textDirection = ownTextDirection
                setTextColor(palette.secondary.toArgb())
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
        setTextColor(palette.ink.toArgb())
        setTextSize(TypedValue.COMPLEX_UNIT_SP, sp)
        typeface = font
        maxLines = 1
        background = keyBackground()
    }

    private fun iconKey(icon: Int) = ImageView(this).apply {
        setImageResource(icon)
        setColorFilter(palette.ink.toArgb())
        scaleType = ImageView.ScaleType.CENTER
        background = keyBackground()
    }

    private fun keyBackground() = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        cornerRadius = dp(22f).toFloat()
        setColor(palette.card.toArgb())
        setStroke(dp(1f), palette.divider.toArgb())
    }

    private fun preview(text: String): String {
        val oneLine = text.trim().replace(Regex("\\s+"), " ")
        return if (oneLine.length <= 32) oneLine else oneLine.take(31) + "…"
    }

    /** The listening sign. In a right-to-left language the newest moment is on the left. */
    private class ImeSkylineView(
        context: Context,
        color: Int,
        private val rightToLeft: Boolean,
    ) : View(context) {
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
            val unit = minOf(width, height) / 8f
            for (i in 0..2) {
                val h = if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
                    voiceBarHeight(heights, i)
                } else {
                    when (i) {
                        0 -> 5f
                        1 -> 8f
                        else -> 6f
                    }
                }
                val x = (if (rightToLeft) 2 - i else i) * unit * 3f
                val y = (height - h * unit) / 2f
                rect.set(x, y, x + 2 * unit, y + h * unit)
                canvas.drawRoundRect(rect, unit, unit, paint)
            }
        }
    }
}
