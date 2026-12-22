package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeBridge

/** A form the words can take. The rules are `core/ramble-text`'s, and [key] is the name they know it by. */
enum class ShapeRecipe(val key: String) {
    ORIGINAL("original"),
    BULLETS("bullets"),
    ACTION_ITEMS("action_items"),
    SPEC("spec"),
    EMAIL("email"),
    POST("post");

    /** [text] in this form. What the take itself keeps does not change. */
    fun of(text: String): String = if (this == ORIGINAL) text else NativeBridge.shape(text, key)

    companion object {
        fun fromKey(raw: String?): ShapeRecipe = entries.firstOrNull { it.key == raw } ?: ORIGINAL
    }
}
