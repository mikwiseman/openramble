package com.waiwai.openramble.model

import com.waiwai.openramble.engine.NativeBridge
import java.util.Locale

/**
 * Deterministic tone & casing styles for the Voice Keyboard style pill and
 * in-app dictation pipeline. Matches `core/ramble-text/src/tone.rs`.
 */
enum class ToneStyle(val key: String, val pillLabel: String) {
    AUTO("auto", "Auto"),
    CASUAL("casual", "Casual"),
    PROSE("prose", "Prose"),
    LITERAL("literal", "Literal"),
    CODE_TERMINAL("code_terminal", "Code");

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

object ToneProfileEngine {
    private val trailingAbbreviations = setOf(
        "mr", "mrs", "ms", "dr", "st", "etc", "inc", "ltd", "vs", "e.g", "i.e",
    )

    /** Shortened words whose dot does not end a sentence, besides any single letter. */
    private val midSentenceAbbreviations = setOf(
        "mr", "mrs", "ms", "dr", "st", "etc", "inc", "ltd", "vs", "approx", "min", "max", "fig",
        "ул", "стр", "рис", "руб", "коп", "тыс", "млн", "млрд", "им", "см", "др", "пр", "напр",
        "тел", "мин", "сек", "гг", "вв", "проф",
    )

    private val knownProperNouns = setOf(
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august",
        "september", "october", "november", "december",
        "english", "russian", "hebrew", "greek",
        "openramble", "claude", "codex", "antigravity", "swift", "rust",
    )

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

    /**
     * Applies deterministic tone formatting via the shared Rust JNI core when loaded,
     * with an identical pure-Kotlin fallback for JVM unit tests and offline safety.
     */
    fun format(
        text: String,
        style: ToneStyle,
        protectedTerms: List<String> = emptyList(),
        targetPackage: String? = null,
        useNative: Boolean = true,
    ): String {
        if (text.isEmpty()) return ""
        val effective = if (style == ToneStyle.AUTO) resolveAutoStyle(targetPackage) else style
        if (effective == ToneStyle.LITERAL) return text

        if (useNative) {
            val nativeOut = runCatching {
                NativeBridge.applyToneProfile(text, effective.key, protectedTerms)
            }.getOrNull()
            if (nativeOut != null) return nativeOut
        }
        return formatKotlin(text, effective, protectedTerms)
    }

    internal fun formatKotlin(
        text: String,
        effective: ToneStyle,
        protectedTerms: List<String>,
    ): String {
        val spans = detectProtectedSpans(text)
        return when (effective) {
            ToneStyle.LITERAL -> text
            ToneStyle.PROSE, ToneStyle.AUTO -> formatProse(text, spans)
            ToneStyle.CODE_TERMINAL -> formatCodeTerminal(text, spans)
            ToneStyle.CASUAL -> formatCasual(text, protectedTerms, spans)
        }
    }

    private data class SpanRange(val start: Int, val end: Int) {
        fun contains(index: Int): Boolean = index in start until end
    }

    private fun detectProtectedSpans(text: String): List<SpanRange> {
        val ranges = mutableListOf<SpanRange>()
        val tokenRegex = Regex("""(https?://\S+|www\.\S+|[\w.+-]+@[\w-]+\.[\w.-]+|`[^`]+`|@[A-Za-z0-9_]+|/[A-Za-z0-9._/-]+)""")
        for (match in tokenRegex.findAll(text)) {
            ranges.add(SpanRange(match.range.first, match.range.last + 1))
        }
        return ranges
    }

    /** Whether the mark at [index] ends a sentence, and does not merely close a shortened word. */
    private fun endsSentence(chars: CharArray, index: Int): Boolean {
        val next = chars.getOrNull(index + 1)
        if (next != null && !next.isWhitespace()) return false
        if (chars[index] != '.') return true
        var start = index
        while (start > 0 && chars[start - 1].isLetter()) start--
        // A dot inside the word ("e.g.") makes its last letter a single one. The two letters
        // that are whole words do end sentences: "So do I.", "Это я."
        if (index - start == 1) return chars[start] in "IяЯ"
        return String(chars, start, index - start).lowercase(Locale.ROOT) !in midSentenceAbbreviations
    }

    private fun formatProse(text: String, spans: List<SpanRange>): String {
        val chars = text.toCharArray()
        var index = 0
        var atSentenceStart = true

        while (index < chars.size) {
            val ch = chars[index]
            if (ch == '\n' || ch == '\r') {
                atSentenceStart = true
                index++
                continue
            }
            if (ch.isWhitespace()) {
                index++
                continue
            }
            if (!atSentenceStart) {
                if (ch == '.' || ch == '!' || ch == '?') {
                    if (endsSentence(chars, index)) atSentenceStart = true
                }
                index++
                continue
            }
            atSentenceStart = false
            if (spans.any { it.contains(index) }) {
                index++
                continue
            }
            if (ch.isLowerCase()) {
                val upper = ch.uppercaseChar()
                if (upper != ch) chars[index] = upper
            }
            index++
        }
        return String(chars)
    }

    private fun formatCodeTerminal(text: String, spans: List<SpanRange>): String {
        val sb = StringBuilder(text.length)
        var spanIdx = 0
        var i = 0
        while (i < text.length) {
            while (spanIdx < spans.size && spans[spanIdx].end <= i) spanIdx++
            if (spanIdx < spans.size && spans[spanIdx].contains(i)) {
                val s = spans[spanIdx]
                sb.append(text, s.start, s.end)
                i = s.end
                continue
            }
            val ch = text[i]
            if (ch == '\r' || ch == '\n' || ch == ' ' || ch == '\t') {
                if (sb.isNotEmpty() && sb.last() != ' ') sb.append(' ')
                i++
                continue
            }
            sb.append(ch)
            i++
        }
        val singleLine = sb.toString().trim()
        if (singleLine.isEmpty()) return ""
        val updatedSpans = detectProtectedSpans(singleLine)
        return dropTrailingPunctuation(singleLine, charArrayOf('.', ',', ';'), updatedSpans)
    }

    private fun formatCasual(
        text: String,
        protectedTerms: List<String>,
        spans: List<SpanRange>,
    ): String {
        val loweredTerms = HashSet<String>()
        for (term in protectedTerms) {
            for (part in term.split(Regex("[^\\p{L}\\p{N}]+"))) {
                if (part.isNotEmpty()) loweredTerms.add(part.lowercase(Locale.ROOT))
            }
        }
        val midSentenceCapitals = collectMidSentenceCapitals(text, spans)
        val chars = text.toCharArray()
        var index = 0
        var atSentenceStart = true

        while (index < chars.size) {
            val ch = chars[index]
            if (ch == '\n' || ch == '\r') {
                atSentenceStart = true
                index++
                continue
            }
            if (ch.isWhitespace()) {
                index++
                continue
            }
            if (!atSentenceStart) {
                if (ch == '.' || ch == '!' || ch == '?') {
                    if (endsSentence(chars, index)) atSentenceStart = true
                }
                index++
                continue
            }

            atSentenceStart = false
            if (spans.any { it.contains(index) } || !ch.isLetter()) {
                index++
                continue
            }
            var end = index
            while (end < chars.size && chars[end].isLetterOrDigit()) end++
            val word = String(chars, index, end - index)
            if (shouldLowercaseSentenceStart(word, loweredTerms, midSentenceCapitals)) {
                chars[index] = ch.lowercaseChar()
            }
            index = end
        }
        val cased = String(chars)
        val updatedSpans = detectProtectedSpans(cased)
        return dropTrailingPunctuation(cased, charArrayOf('.'), updatedSpans)
    }

    private fun shouldLowercaseSentenceStart(
        word: String,
        loweredTerms: Set<String>,
        midSentenceCapitals: Set<String>,
    ): Boolean {
        if (word.isEmpty() || !word[0].isUpperCase()) return false
        if (word == "I") return false
        if (word.drop(1).any { it.isUpperCase() }) return false
        if (word.any { it.isDigit() }) return false
        val lowered = word.lowercase(Locale.ROOT)
        if (lowered in loweredTerms) return false
        if (lowered in midSentenceCapitals) return false
        if (lowered in knownProperNouns) return false
        return true
    }

    private fun collectMidSentenceCapitals(text: String, spans: List<SpanRange>): Set<String> {
        val result = HashSet<String>()
        var index = 0
        var atSentenceStart = true
        while (index < text.length) {
            val ch = text[index]
            if (ch == '\n' || ch == '\r') {
                atSentenceStart = true
                index++
                continue
            }
            if (ch.isWhitespace()) {
                index++
                continue
            }
            if (ch == '.' || ch == '!' || ch == '?') {
                val next = text.getOrNull(index + 1)
                if (next == null || next.isWhitespace()) atSentenceStart = true
                index++
                continue
            }
            if (ch.isLetter()) {
                var end = index
                while (end < text.length && text[end].isLetterOrDigit()) end++
                if (!atSentenceStart && spans.none { it.contains(index) } && ch.isUpperCase()) {
                    result.add(text.substring(index, end).lowercase(Locale.ROOT))
                }
                atSentenceStart = false
                index = end
                continue
            }
            atSentenceStart = false
            index++
        }
        return result
    }

    private fun dropTrailingPunctuation(text: String, marks: CharArray, spans: List<SpanRange>): String {
        if (text.isEmpty()) return ""
        val lastIndex = text.lastIndex
        val last = text[lastIndex]
        if (last !in marks) return text
        if (spans.any { it.contains(lastIndex) }) return text
        if (last == '.') {
            if (lastIndex > 0 && text[lastIndex - 1] == '.') return text
            var start = lastIndex
            while (start > 0 && (text[start - 1].isLetter() || text[start - 1] == '.')) start--
            val token = text.substring(start, lastIndex).lowercase(Locale.ROOT)
            if (token in trailingAbbreviations) return text
        }
        return text.substring(0, lastIndex)
    }
}
