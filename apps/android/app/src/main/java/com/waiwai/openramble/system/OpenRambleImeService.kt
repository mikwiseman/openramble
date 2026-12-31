package com.waiwai.openramble.system

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.graphics.drawable.StateListDrawable
import android.inputmethodservice.InputMethodService
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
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
import com.waiwai.openramble.model.DictationUiState
import com.waiwai.openramble.model.KeyboardField
import com.waiwai.openramble.model.LabelCase
import com.waiwai.openramble.model.Notice
import com.waiwai.openramble.model.ReedField
import com.waiwai.openramble.model.TextFlow
import com.waiwai.openramble.model.TimeFormatting
import com.waiwai.openramble.ui.components.ReedMotion
import com.waiwai.openramble.ui.components.ReedPainter
import com.waiwai.openramble.ui.components.reedPainter
import com.waiwai.openramble.ui.theme.Bauspiel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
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

    /** What the last dictation or snippet put into the field, while it can still be taken back. */
    private var lastInserted = ""

    private val editor = ImeEditorSession<InputConnection>()

    private val handler = Handler(Looper.getMainLooper())
    private var backspaceRepeater: Runnable? = null

    private var statusView: TextView? = null
    private var reedsView: ReedsView? = null
    private var recordButton: FrameLayout? = null
    private var recordFace: ImageView? = null
    private var discardButton: View? = null
    private var undoButton: View? = null
    private var chipsRow: LinearLayout? = null
    private var chipsScroll: View? = null
    private var timerView: TextView? = null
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

    private fun sp(v: Float): Float =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, v, resources.displayMetrics)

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
            // On a phone on its side the buttons or the camera are at the side.
            val bars = insets.getInsets(WindowInsetsCompat.Type.navigationBars() or WindowInsetsCompat.Type.displayCutout())
            v.setPadding(dp(12f) + bars.left, dp(10f), dp(12f) + bars.right, maxOf(dp(20f), bars.bottom + dp(12f)))
            insets
        }
        outer.addView(root)

        // The top line: what the keyboard is doing or hears, or the snippets while it waits.
        val top = FrameLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, topHeight())
        }
        val said = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        }
        val timer = TextView(this).apply {
            setTextColor(palette.live.toArgb())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = labelFont
            fontFeatureSettings = "tnum"
            setPaddingRelative(0, 0, dp(8f), 0)
            visibility = View.GONE
        }
        timerView = timer
        said.addView(timer)
        val status = TextView(this).apply {
            text = label(R.string.ime_tap_to_speak)
            textDirection = ownTextDirection
            setTextColor(palette.secondary.toArgb())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = textFont
            gravity = Gravity.CENTER
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        statusView = status
        said.addView(status)
        top.addView(said)

        val chips = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        chipsRow = chips
        val scroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            isFillViewport = true
            visibility = View.GONE
        }
        chipsScroll = scroll
        scroll.addView(chips)
        top.addView(scroll)
        root.addView(top)

        // The stage: reeds from edge to edge, and the red button stands in them as their sun.
        val field = FrameLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                .apply { bottomMargin = dp(10f) }
            clipChildren = false
            clipToPadding = false
        }
        val reeds = ReedsView(
            this,
            reedPainter(palette, resources.displayMetrics.density, hasSun = false),
            level = { container()?.dictation?.sound?.value?.level ?: 0f },
        ).apply {
            layoutParams = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                .apply { setMargins(-dp(12f), 0, -dp(12f), 0) }
            // In a right-to-left language the wind comes from the right.
            scaleX = if (rightToLeft) -1f else 1f
        }
        reedsView = reeds
        field.addView(reeds)
        val stage = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(14f), 0, dp(14f))
        }
        field.addView(stage)
        stage.addView(View(this).apply { layoutParams = LinearLayout.LayoutParams(0, 1, 1f) })

        val recWrap = FrameLayout(this).apply {
            val target = dp(Bauspiel.Size.record.value)
            layoutParams = LinearLayout.LayoutParams(target, target).apply {
                marginStart = dp(8f)
                marginEnd = dp(8f)
            }
            clipChildren = false
            clipToPadding = false
            contentDescription = text(R.string.tile_label)
            setOnClickListener {
                // One light touch at the start and one at the end, as the app gives.
                if (mic() == ImeMic.READY || mic() == ImeMic.LISTENING) {
                    it.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
                }
                onRecordTapped()
            }
            // Keep accessibility clicks, but start capturing at touch down.
            // The keyboard commits a released phrase at the current cursor.
            var beganHere = false
            setOnTouchListener { view, event ->
                when (event.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        beganHere = mic() == ImeMic.READY
                        view.performClick()
                    }
                    // A hold the system takes away ends like one that is let go: the words are written.
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        if (beganHere && mic() == ImeMic.LISTENING && event.eventTime - event.downTime >= 400L) {
                            view.performClick()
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
                // The edge the keys have. The one made for glass cannot be seen on the dark page.
                setStroke(dp(1f), palette.divider.toArgb())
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
        val discard = iconKey(R.drawable.bs_ic_delete).apply {
            layoutParams = LinearLayout.LayoutParams(dp(KEY), dp(KEY))
            contentDescription = text(R.string.action_discard)
            visibility = View.INVISIBLE
            setOnClickListener {
                if (mic() == ImeMic.LISTENING) container()?.dictation?.discardRecording()
            }
        }
        discardButton = discard
        rightBox.addView(discard)
        stage.addView(rightBox)
        root.addView(field)

        // Bottom utility row: Next keyboard, Undo, Space, Return, Backspace.
        // It keeps its places in every language, as the keys of a keyboard do:
        // Return and Backspace are on the right on a Hebrew keyboard too.
        val util = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            layoutDirection = View.LAYOUT_DIRECTION_LTR
            gravity = Gravity.CENTER_VERTICAL
        }

        val globe = iconKey(R.drawable.bs_ic_globe).apply {
            layoutParams = LinearLayout.LayoutParams(dp(54f), dp(KEY)).apply { marginEnd = dp(6f) }
            contentDescription = text(R.string.ime_next_keyboard)
            setOnClickListener {
                if (!switchToNextInputMethod(false)) {
                    (getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager)?.showInputMethodPicker()
                }
            }
        }
        util.addView(globe)

        val undo = iconKey(R.drawable.bs_ic_undo).apply {
            layoutParams = LinearLayout.LayoutParams(dp(KEY), dp(KEY)).apply { marginEnd = dp(6f) }
            contentDescription = text(R.string.ime_undo)
            visibility = View.GONE
            setOnClickListener {
                // The cursor may have moved since, and then other words would go.
                val ic = currentInputConnection
                val active = editor.current(ic)
                if (ic != null && field() != Field.SECRET && lastInserted.isNotEmpty()) {
                    val before = ic.getTextBeforeCursor(lastInserted.length, 0)
                    if (CursorSpacing.stands(lastInserted, before) && active === editor.current(currentInputConnection)) {
                        ic.deleteSurroundingText(lastInserted.length, 0)
                    }
                }
                lastInserted = ""
                visibility = View.GONE
            }
        }
        undoButton = undo
        util.addView(undo)

        val space = makeSoftKey(this, label(R.string.ime_space), labelFont, 14f).apply {
            layoutParams = LinearLayout.LayoutParams(0, dp(KEY), 1f).apply { marginEnd = dp(6f) }
            setPadding(dp(8f), 0, dp(8f), 0)
            val largest = sp(14f).toInt()
            val smallest = dp(10f)
            if (largest > smallest) {
                setAutoSizeTextTypeUniformWithConfiguration(smallest, largest, 1, TypedValue.COMPLEX_UNIT_PX)
            }
            setOnClickListener {
                currentInputConnection?.commitText(" ", 1)
                lastInserted = ""
                undoButton?.visibility = View.GONE
            }
        }
        util.addView(space)

        val ret = iconKey(R.drawable.bs_ic_return).apply {
            layoutParams = LinearLayout.LayoutParams(dp(54f), dp(KEY)).apply { marginEnd = dp(6f) }
            contentDescription = text(R.string.ime_return)
            setOnClickListener {
                // The field's own action, such as Search or Go. A field of many lines has none and gets a new line.
                if (!sendDefaultEditorAction(true)) currentInputConnection?.commitText("\n", 1)
                lastInserted = ""
                undoButton?.visibility = View.GONE
            }
        }
        util.addView(ret)

        val del = iconKey(R.drawable.bs_ic_backspace).apply {
            layoutParams = LinearLayout.LayoutParams(dp(54f), dp(KEY))
            contentDescription = text(R.string.ime_backspace)
            // The touch listener below answers a finger; this answers TalkBack.
            setOnClickListener { deleteBack() }
            setOnTouchListener { v, event ->
                when (event.action) {
                    MotionEvent.ACTION_DOWN -> {
                        v.isPressed = true
                        deleteBack()
                        val r = object : Runnable {
                            override fun run() {
                                deleteBack()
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

        observeState()
        return outer
    }

    override fun onStartInput(attribute: EditorInfo?, restarting: Boolean) {
        super.onStartInput(attribute, restarting)
        currentHostPackage = attribute?.packageName
        if (restarting) {
            if (editor.current(currentInputConnection) == null) stopKeyboardRecording()
        } else {
            finishEditor()
        }
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        currentHostPackage = info?.packageName ?: currentHostPackage
        editor.start(currentInputConnection, restarting)
        // The language may have been changed in the app since the keys were drawn.
        if (AppLanguage.current(this) != builtInLanguage || builtInDark != isDark()) {
            setInputView(onCreateInputView())
        }
        lastInserted = ""
        undoButton?.visibility = View.GONE
        observeState()
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        finishEditor()
        super.onFinishInputView(finishingInput)
    }

    override fun onFinishInput() {
        finishEditor()
        super.onFinishInput()
    }

    override fun onUnbindInput() {
        finishEditor()
        super.onUnbindInput()
    }

    /** Nobody sees the red button any more, so the microphone does not stay open. The words wait in the app. */
    override fun onWindowHidden() {
        super.onWindowHidden()
        backspaceRepeater?.let { handler.removeCallbacks(it) }
        stopKeyboardRecording()
        // Nothing is drawn until the keys start again, which looks at the state anew.
        stateJob?.cancel()
    }

    override fun onDestroy() {
        finishEditor()
        backspaceRepeater?.let { handler.removeCallbacks(it) }
        stateJob?.cancel()
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun finishEditor() {
        editor.finish()
        stopKeyboardRecording()
    }

    private fun stopKeyboardRecording() {
        val dictation = container()?.dictation ?: return
        val ui = dictation.ui.value
        if (ui.isRecording && ui.fromKeyboard) dictation.stopAndTranscribe()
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
            c.dictation.stopAndTranscribe()
        } else {
            // A call or a full phone can end the recording too, and then the words are still for this field.
            val target = editor.current(currentInputConnection)
            val service = WeakReference(this)
            c.dictation.startRecording(
                KeyboardField(currentHostPackage) { words ->
                    target != null && service.get()?.insertText(words, target) == true
                },
            )
        }
    }

    /** What the key of a phone's keyboard does: it takes a selection, or one whole sign, also a wide one like 👍. */
    private fun deleteBack() {
        sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL)
        lastInserted = ""
        undoButton?.visibility = View.GONE
    }

    private fun field() = Field.from(currentInputEditorInfo?.inputType)

    internal enum class Field {
        PROSE, EXACT, SECRET;

        companion object {
            fun from(type: Int?): Field {
                if (type == null) return Field.SECRET
                val variation = type and InputType.TYPE_MASK_VARIATION
                return when (type and InputType.TYPE_MASK_CLASS) {
                    InputType.TYPE_CLASS_TEXT -> when (variation) {
                        InputType.TYPE_TEXT_VARIATION_PASSWORD, InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
                        InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD -> Field.SECRET
                        InputType.TYPE_TEXT_VARIATION_URI, InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
                        InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS -> Field.EXACT
                        else -> Field.PROSE
                    }
                    InputType.TYPE_CLASS_NUMBER ->
                        if (variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD) Field.SECRET else Field.EXACT
                    else -> Field.EXACT
                }
            }
        }
    }

    /** `false` when the words did not reach the field. */
    private fun insertText(text: String, target: WeakReference<InputConnection>? = null): Boolean {
        val ic = currentInputConnection
        val active = editor.current(ic)
        if (ic == null || (target != null && target !== active)) return false
        val field = field()
        val payload = if (field == Field.PROSE) {
            val edge = ic.getTextBeforeCursor(1, 0)
            val before = if (active == null) edge else CursorSpacing.quoteContext(edge, lastInserted)
            CursorSpacing.joined(before, ic.getTextAfterCursor(1, 0), text)
        } else text
        if (active !== editor.current(currentInputConnection)) return false
        if (!ic.commitText(payload, 1)) return false
        if (active !== editor.current(currentInputConnection)) return true
        lastInserted = if (field == Field.SECRET) "" else payload
        undoButton?.visibility = if (lastInserted.isEmpty()) View.GONE else View.VISIBLE
        return true
    }

    private fun observeState() {
        stateJob?.cancel()
        val c = container() ?: return
        stateJob = serviceScope.launch {
            // The snippets can come a moment after the keys.
            launch {
                val isOpen = c.dictation.sound.map { it.isOpen }.distinctUntilChanged()
                combine(c.dictation.ui, c.wordBook.snippets, isOpen) { ui, _, _ -> ui }.collect {
                    rebuildChips()
                    show(it)
                }
            }
            launch {
                c.dictation.sound.map { TimeFormatting.shownSeconds(it.elapsedSec) }.distinctUntilChanged()
                    .collect { timerView?.text = TimeFormatting.duration(it) }
            }
        }
    }

    /** What the keyboard does now, on its keys and in the line over them. How loud it is and the time are not in it. */
    private fun show(ui: DictationUiState) {
        val mic = mic() ?: return
        val rec = mic == ImeMic.LISTENING
        val inApp = mic == ImeMic.APP_PAUSED || mic == ImeMic.APP_RECORDING
        discardButton?.visibility = if (rec) View.VISIBLE else View.INVISIBLE
        reedsView?.show(
            when (mic) {
                // They stand up when the microphone hears, a moment after the key was pressed.
                ImeMic.LISTENING ->
                    if (container()?.dictation?.sound?.value?.isOpen == true) ReedField.Phase.LISTENING else ReedField.Phase.RESTING
                ImeMic.WRITING -> ReedField.Phase.WRITING
                else -> ReedField.Phase.RESTING
            },
        )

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
                    face.animate().scaleX(1f).scaleY(1f)
                        .setDuration(Bauspiel.Motion.Ms.quick.toLong())
                        .setInterpolator(Bauspiel.Motion.Curves.out::transform)
                        .start()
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
        statusView?.minimumHeight = if (opensApp) topHeight() else 0
        val micWorks = rec || mic == ImeMic.READY
        recordButton?.isEnabled = micWorks
        // While the words are being written the lines have the stage to themselves.
        recordButton?.alpha = when {
            micWorks -> 1f
            mic == ImeMic.WRITING -> 0f
            else -> 0.45f
        }
        recordButton?.contentDescription =
            text(if (rec) R.string.record_stop else R.string.tile_label)

        // The person's own words run the way they are written; the
        // keyboard's own words run the way its language does.
        val showsDraft = rec && !ui.paused && ui.liveDraft.isNotBlank()
        timerView?.visibility = if (rec) View.VISIBLE else View.GONE
        // The newest words are the ones to read, so a long line loses its beginning.
        statusView?.isSingleLine = showsDraft
        // The states are read out. Words still being heard would talk over the person.
        statusView?.accessibilityLiveRegion =
            if (showsDraft) View.ACCESSIBILITY_LIVE_REGION_NONE else View.ACCESSIBILITY_LIVE_REGION_POLITE
        statusView?.ellipsize = if (showsDraft) TextUtils.TruncateAt.START else TextUtils.TruncateAt.END
        statusView?.textDirection =
            if (showsDraft) draftDirection(ui.liveDraft) else ownTextDirection
        val said = when (mic) {
            ImeMic.NEEDS_MODEL -> label(R.string.ime_tap_download)
            ImeMic.NEEDS_MICROPHONE -> label(R.string.ime_tap_allow_mic)
            ImeMic.APP_PAUSED -> text(R.string.ime_paused_in_app)
            ImeMic.APP_RECORDING -> text(R.string.first_run_reason_busy)
            ImeMic.LISTENING ->
                if (showsDraft) ui.liveDraft.takeLast(LINE)
                else label(if (ui.paused) R.string.state_paused else R.string.state_listening)
            ImeMic.WRITING -> label(R.string.state_writing_now)
            // Why the last dictation put no words here, when there is a reason to tell.
            ImeMic.READY -> when (val notice = ui.notice) {
                is Notice.Error -> notice.text
                is Notice.Message -> notice.text
                else -> label(R.string.ime_tap_to_speak)
            }
        }
        statusView?.let { view ->
            if (view.text.toString() != said) {
                view.setTextSize(TypedValue.COMPLEX_UNIT_PX, if (showsDraft) sp(15f) else fittingSize(view, said, rec))
                view.text = said
            }
        }
        val showsSnippets = mic == ImeMic.READY && ui.notice == null && hasSnippets()
        chipsScroll?.visibility = if (showsSnippets) View.VISIBLE else View.GONE
        statusView?.visibility = if (showsSnippets) View.GONE else View.VISIBLE
    }

    /** The way the first letter of [draft] runs, also when only the end of it is shown. */
    private fun draftDirection(draft: String): Int = when {
        draft.length <= LINE -> View.TEXT_DIRECTION_FIRST_STRONG
        TextFlow.isRightToLeft(draft) -> View.TEXT_DIRECTION_RTL
        else -> View.TEXT_DIRECTION_LTR
    }

    /** The line over the reeds holds two lines of text, also when the person reads large letters. */
    private fun topHeight(): Int = dp(KEY * resources.configuration.fontScale.coerceIn(1f, 1.5f))

    /** The largest letters, up to 15 sp, in which [text] stands on two lines without losing its end. */
    private fun fittingSize(view: TextView, text: String, besideTimer: Boolean): Float {
        val width = resources.displayMetrics.widthPixels - dp(24f) - if (besideTimer) sp(64f).toInt() else 0
        val paint = TextPaint(view.paint)
        var size = sp(15f)
        while (size > dp(11f)) {
            paint.textSize = size
            val lines = StaticLayout.Builder.obtain(text, 0, text.length, paint, width.coerceAtLeast(1)).build()
            if (lines.lineCount <= 2 && lines.height <= topHeight()) break
            size -= dp(1f)
        }
        return size
    }

    private fun hasSnippets(): Boolean = container()?.wordBook?.snippets?.value?.isNotEmpty() == true

    /** One key for each voice snippet. A tap writes its text. */
    private fun rebuildChips() {
        val row = chipsRow ?: return
        val snippets = container()?.wordBook?.snippets?.value.orEmpty()
        if (row.tag == snippets) return
        row.tag = snippets
        val font = ResourcesCompat.getFont(this, R.font.onest_regular)
        row.removeAllViews()
        for (snippet in snippets) {
            val chip = makeSoftKey(this, snippet.trigger, font, 14f).apply {
                // As tall for the finger as the line it stands in, and a little lower to the eye.
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, topHeight()).apply {
                    marginEnd = dp(6f)
                }
                background = InsetDrawable(background, 0, dp(6f), 0, dp(6f))
                minWidth = dp(KEY)
                setPadding(dp(12f), 0, dp(12f), 0)
                setOnClickListener { insertText(snippet.expansion) }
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

    private fun keyBackground() = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), keyFace(palette.soft3.toArgb()))
        addState(intArrayOf(), keyFace(palette.card.toArgb()))
        if (android.animation.ValueAnimator.areAnimatorsEnabled()) setExitFadeDuration(Bauspiel.Motion.Ms.release)
    }

    private fun keyFace(colour: Int) = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        cornerRadius = dp(KEY / 2).toFloat()
        setColor(colour)
        setStroke(dp(1f), palette.divider.toArgb())
    }

    private companion object {
        /** The least a key measures: a finger needs 48 dp. */
        const val KEY = 48f

        /** More letters than the line over the reeds can hold on any screen. */
        const val LINE = 400
    }

    /** The reeds, while the keyboard listens and writes. */
    private class ReedsView(
        context: Context,
        private val painter: ReedPainter,
        /** Asked for every picture. */
        private val level: () -> Float,
    ) : View(context) {
        private val motion = ReedMotion(ReedField.Size.STAGE)
        private val density = resources.displayMetrics.density

        init {
            visibility = GONE
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }

        fun show(phase: ReedField.Phase) {
            motion.turnTo(phase)
            if (phase != ReedField.Phase.RESTING) visibility = VISIBLE
            if (visibility == VISIBLE) postInvalidateOnAnimation()
        }

        override fun onDraw(canvas: Canvas) {
            motion.grow((width / density).toDouble(), (height / density).toDouble())
            val more = motion.move(System.nanoTime(), level(), still = !android.animation.ValueAnimator.areAnimatorsEnabled())
            motion.field?.let { painter.draw(canvas, it) }
            when {
                !more -> if (motion.isBare) post { if (motion.isBare) visibility = GONE }
                motion.rest > 0 -> postInvalidateDelayed(motion.rest)
                else -> postInvalidateOnAnimation()
            }
        }
    }
}
