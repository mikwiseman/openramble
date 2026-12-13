package com.waiwai.openramble.ui.components

import androidx.annotation.StringRes
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.res.stringResource
import com.waiwai.openramble.model.LabelCase

/** The translator owns spelling and case. */
@Composable
@ReadOnlyComposable
fun labelResource(@StringRes id: Int, vararg args: Any): String =
    labelCase(stringResource(id, *args))

/** Any text that is already in the app's language, written as a label. */
fun labelCase(text: String): String = LabelCase.text(text)

/**
 * A name, a link or the person's own words on their way into one of the app's
 * sentences. Inside the marks the text keeps its own direction, so "C++" or a
 * web address reads the same in a Hebrew sentence as in an English one.
 */
fun isolated(text: String): String = "\u2068$text\u2069"
