package com.waiwai.openramble.model

import java.util.Locale

/**
 * Writing styles for the voice keyboard's style pill and dictation in the app.
 * Matches `core/ramble-text/src/tone.rs`.
 */
enum class ToneStyle(val key: String) {
    AUTO("auto"),
    CASUAL("casual"),
    PROSE("prose"),
    LITERAL("literal"),
    CODE_TERMINAL("code_terminal");

    /** Cycles through the four 1-tap keyboard pill options: Auto -> Casual -> Prose -> Literal. */
    fun nextPill(): ToneStyle = when (this) {
        AUTO -> CASUAL
        CASUAL -> PROSE
        PROSE -> LITERAL
        LITERAL, CODE_TERMINAL -> AUTO
    }

    companion object {
        val pillChoices: List<ToneStyle> = listOf(AUTO, CASUAL, PROSE, LITERAL)

        fun fromKey(raw: String?): ToneStyle =
            entries.firstOrNull { it.key.equals(raw?.trim(), ignoreCase = true) } ?: AUTO
    }
}

/** Which style an app gets by itself. The shared core writes the text in it. */
object ToneProfileEngine {
    private val casualPackageTokens = listOf(
        "whatsapp", "telegram", "securesms", "signal", "messaging", "mms",
        "slack", "discord", "messenger", "orca", "viber", "wechat", "naver.line",
        "instagram", "snapchat", "twitter", "bsky", "mastodon", "threads",
    )

    private val codePackageTokens = listOf(
        "termux", "terminal", "ssh", "github", "gitlab", "acode", "codeeditor", "connectbot",
    )

    /** Resolves `ToneStyle.AUTO` based on the active host Android app package name. */
    fun resolveAutoStyle(packageName: String?): ToneStyle {
        val pkg = packageName?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (pkg.isEmpty()) return ToneStyle.PROSE
        if (codePackageTokens.any { pkg.contains(it) }) return ToneStyle.CODE_TERMINAL
        if (casualPackageTokens.any { pkg.contains(it) }) return ToneStyle.CASUAL
        return ToneStyle.PROSE
    }
}
