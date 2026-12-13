package com.waiwai.openramble.model

/** Preserve the translator’s spelling and case. Compact labels omit trailing ellipses. */
object LabelCase {
    fun text(label: String): String = label.trim().removeSuffix("…").removeSuffix("...").trimEnd()
}
