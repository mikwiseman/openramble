package com.waiwai.openramble.ui.components

import android.view.KeyEvent
import android.view.View
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.platform.LocalView
import com.waiwai.openramble.model.Shortcut

/**
 * Answers the keys of a hardware keyboard while this is on the page. It gets only what nothing on the page
 * has used itself: a field takes its letters and copies its own selection, and a focused button takes Space.
 * What came last is asked first, so a sheet answers before the page under it. [answer] is false for a key
 * the page has nothing for.
 */
@Composable
fun OnShortcut(answer: (Shortcut) -> Boolean) {
    val view = LocalView.current
    val current by rememberUpdatedState(answer)
    DisposableEffect(view) {
        val listener = View.OnUnhandledKeyEventListener { _, event ->
            val asked = if (event.action == KeyEvent.ACTION_DOWN) Shortcut.of(event.keyCode, event.metaState) else null
            // A key held down asks once.
            asked != null && (event.repeatCount > 0 || current(asked))
        }
        view.addOnUnhandledKeyEventListener(listener)
        onDispose { view.removeOnUnhandledKeyEventListener(listener) }
    }
}
