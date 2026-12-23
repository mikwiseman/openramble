package com.waiwai.openramble.model

import android.view.KeyEvent
import androidx.annotation.StringRes
import com.waiwai.openramble.R

/**
 * The keys of a hardware keyboard on a tablet, a Chromebook or a foldable, the same as on a computer.
 * The system's own list of shortcuts (Meta+/) is made from them too, so it names what works.
 */
enum class Shortcut(val keyCode: Int, val withCtrl: Boolean, @StringRes val label: Int) {
    RECORD(KeyEvent.KEYCODE_N, true, R.string.record_start),
    SEARCH(KeyEvent.KEYCODE_F, true, R.string.action_search),
    COPY(KeyEvent.KEYCODE_C, true, R.string.action_copy),
    PLAY(KeyEvent.KEYCODE_SPACE, false, R.string.action_play);

    companion object {
        /** Null for a key that is none of these. One held together with Shift, Alt or Meta asks for something else. */
        fun of(keyCode: Int, metaState: Int): Shortcut? {
            if (metaState and (KeyEvent.META_SHIFT_ON or KeyEvent.META_ALT_ON or KeyEvent.META_META_ON) != 0) return null
            val ctrl = metaState and KeyEvent.META_CTRL_ON != 0
            return entries.firstOrNull { it.keyCode == keyCode && it.withCtrl == ctrl }
        }
    }
}
