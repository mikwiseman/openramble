package com.waiwai.openramble.model

/**
 * One line of a shaped dictation. The text is copied as Markdown, so its lists
 * arrive as lists in a note or an issue; on screen the marks are drawn. The
 * desktop app's `shape.mjs` reads them by the same rule.
 */
data class ShapedLine(val kind: Kind, val words: String) {

    enum class Kind(val mark: String) { TASK("- [ ] "), POINT("- "), TITLE("# "), TEXT("") }

    companion object {
        fun of(text: String): List<ShapedLine> = text.lines().filter { it.isNotBlank() }.map { line ->
            val kind = Kind.entries.first { line.startsWith(it.mark) }
            ShapedLine(kind, line.removePrefix(kind.mark))
        }
    }
}
