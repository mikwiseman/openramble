package com.waiwai.openramble.model

import java.util.Locale

/**
 * Pure local offline two-layer "Shape It" recipes (#9).
 *
 * The raw Clean Verbatim text on [Take] is NEVER overwritten; every recipe
 * computes a deterministic, zero-network structural view on demand.
 */
enum class ShapeRecipe(val key: String, val label: String) {
    ORIGINAL("original", "Original"),
    BULLETS("bullets", "Bullets"),
    ACTION_ITEMS("action_items", "Action Items"),
    EMAIL("email", "Email"),
    SPEC("spec", "Spec"),
    SHORTEN("shorten", "Shorten"),
    POST("post", "Post");

    companion object {
        fun fromKey(raw: String?): ShapeRecipe =
            entries.firstOrNull { it.key == raw } ?: ORIGINAL
    }
}

object ShapeItFormatter {
    private val actionPatterns = listOf(
        "need to", "needs to", "will ", "should ", "must ", "have to",
        "todo", "to-do", "action", "remember to", "don't forget", "let's ",
        "please ", "follow up", "send ", "fix ", "check ", "update ", "ship ",
        "schedule ", "review ", "write ", "call ", "email ", "prepare ",
        "надо", "нужно", "сделать", "отправить", "проверить", "написать",
    )

    private val leadingFillers = Regex(
        """^(so|well|basically|actually|honestly|anyway|okay|ok|alright|look|listen|just|like|you know)[,\s]+""",
        RegexOption.IGNORE_CASE,
    )

    fun apply(rawCleanVerbatim: String, recipe: ShapeRecipe): String {
        val trimmed = rawCleanVerbatim.trim()
        if (trimmed.isEmpty() || recipe == ShapeRecipe.ORIGINAL) return rawCleanVerbatim
        return when (recipe) {
            ShapeRecipe.ORIGINAL -> rawCleanVerbatim
            ShapeRecipe.BULLETS -> formatBullets(trimmed)
            ShapeRecipe.ACTION_ITEMS -> formatActionItems(trimmed)
            ShapeRecipe.EMAIL -> formatEmail(trimmed)
            ShapeRecipe.SPEC -> formatSpec(trimmed)
            ShapeRecipe.SHORTEN -> formatShorten(trimmed)
            ShapeRecipe.POST -> formatPost(trimmed)
        }
    }

    private fun splitSentences(text: String): List<String> {
        val out = mutableListOf<String>()
        for (line in text.lines()) {
            val cleanLine = line.trim().removePrefix("- ").removePrefix("* ").removePrefix("• ").trim()
            if (cleanLine.isEmpty()) continue
            val parts = cleanLine.split(Regex("""(?<=[.!?…])\s+"""))
            for (part in parts) {
                val p = part.trim()
                if (p.isNotEmpty()) out.add(p)
            }
        }
        return if (out.isEmpty()) listOf(text) else out
    }

    private fun formatBullets(text: String): String {
        val sentences = splitSentences(text)
        return sentences.joinToString("\n") { sentence ->
            val cleaned = sentence.removePrefix("- ").trim()
            "- $cleaned"
        }
    }

    private fun formatActionItems(text: String): String {
        val sentences = splitSentences(text)
        val matched = sentences.filter { s ->
            val lower = s.lowercase(Locale.ROOT)
            actionPatterns.any { lower.contains(it) }
        }
        val items = if (matched.isNotEmpty()) matched else sentences
        return items.joinToString("\n") { s ->
            val clean = stripActionLead(s)
            "- [ ] $clean"
        }
    }

    private fun stripActionLead(sentence: String): String {
        val stripped = sentence
            .replace(Regex("""^(we\s+)?(need to|needs to|should|must|have to|remember to|please)\s+""", RegexOption.IGNORE_CASE), "")
            .replace(Regex("""^(let's|lets)\s+""", RegexOption.IGNORE_CASE), "")
            .trim()
        if (stripped.isEmpty()) return sentence.trim()
        return stripped.replaceFirstChar { it.uppercaseChar() }
    }

    private fun formatEmail(text: String): String {
        val sentences = splitSentences(text)
        val subject = deriveSubject(sentences.firstOrNull().orEmpty())
        val body = if (sentences.size <= 2) {
            sentences.joinToString(" ")
        } else {
            sentences.chunked(2).joinToString("\n\n") { it.joinToString(" ") }
        }
        return buildString {
            append("Subject: ")
            append(subject)
            append("\n\nHi,\n\n")
            append(body)
            append("\n\nBest,")
        }
    }

    private fun deriveSubject(firstSentence: String): String {
        val clean = firstSentence
            .replace(leadingFillers, "")
            .trim()
            .trimEnd('.', '!', '?', '…', ':', ';')
        val words = clean.split(Regex("\\s+")).filter { it.isNotEmpty() }.take(8)
        if (words.isEmpty()) return "Quick update"
        return words.joinToString(" ").replaceFirstChar { it.uppercaseChar() }
    }

    private fun formatSpec(text: String): String {
        val sentences = splitSentences(text)
        val summary = sentences.firstOrNull().orEmpty()
        val remaining = sentences.drop(1)
        val actions = remaining.filter { s ->
            val lower = s.lowercase(Locale.ROOT)
            actionPatterns.any { lower.contains(it) }
        }
        val details = remaining.filterNot { it in actions }.ifEmpty { remaining }

        return buildString {
            append("## Summary\n")
            append(summary)
            if (details.isNotEmpty()) {
                append("\n\n## Details\n")
                append(details.joinToString("\n") { "- $it" })
            }
            append("\n\n## Next Steps\n")
            val nextItems = actions.ifEmpty { listOf(sentences.last()) }
            append(nextItems.joinToString("\n") { "- [ ] ${stripActionLead(it)}" })
        }
    }

    private fun formatShorten(text: String): String {
        val sentences = splitSentences(text).map { s ->
            s.replace(leadingFillers, "").trim().replaceFirstChar { it.uppercaseChar() }
        }
        if (sentences.size <= 1) {
            return sentences.firstOrNull().orEmpty()
        }
        val keepCount = maxOf(1, (sentences.size + 1) / 2).coerceAtMost(sentences.size - 1)
        val picked = mutableListOf<String>()
        picked.add(sentences.first())
        if (keepCount > 1) {
            val rest = sentences.drop(1)
                .withIndex()
                .sortedByDescending { (_, s) ->
                    val lower = s.lowercase(Locale.ROOT)
                    val actionBoost = if (actionPatterns.any { lower.contains(it) }) 10 else 0
                    val digitBoost = if (s.any { it.isDigit() }) 5 else 0
                    actionBoost + digitBoost - (s.length / 40)
                }
                .take(keepCount - 1)
                .sortedBy { it.index }
                .map { it.value }
            picked.addAll(rest)
        }
        return picked.joinToString(" ")
    }

    private fun formatPost(text: String): String {
        val sentences = splitSentences(text)
        if (sentences.size <= 1) return text
        val hook = sentences.first()
        val body = sentences.drop(1).chunked(2).joinToString("\n\n") { it.joinToString(" ") }
        return "$hook\n\n$body"
    }
}
