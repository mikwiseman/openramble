package com.waiwai.openramble.ui.components

import androidx.annotation.StringRes
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import com.waiwai.openramble.model.LabelCase
import com.waiwai.openramble.system.AppLanguage

/**
 * A short label from the strings (a button, a title, a state), drawn the way
 * the label face writes: lowercase, names kept. Sentences use [stringResource].
 */
@Composable
@ReadOnlyComposable
fun labelResource(@StringRes id: Int, vararg args: Any): String =
    labelCase(stringResource(id, *args))

/** Any text that is already in the app's language, written as a label. */
@Composable
@ReadOnlyComposable
fun labelCase(text: String): String {
    LocalConfiguration.current
    return LabelCase.text(text, AppLanguage.locale(LocalContext.current))
}

/**
 * A name, a link or the person's own words on their way into one of the app's
 * sentences. Inside the marks the text keeps its own direction, so "C++" or a
 * web address reads the same in a Hebrew sentence as in an English one.
 */
fun isolated(text: String): String = "\u2068$text\u2069"
