package com.waiwai.openramble.model

/**
 * The licences come as files whose lines end after some seventy letters. On a phone those
 * lines would break twice, so a paragraph becomes one line again, and the marks of the file go.
 */
object LicenceText {
    private val listItem = Regex("""^\s*([-*]|\d+[.)])\s.*""")
    private val rule = Regex("""^\s*[-=_*]{3,}\s*$""")
    private val fence = Regex("""^\s*```.*$""")
    private val link = Regex("""\[([^\]]+)]\((https?://[^)\s]+)\)""")

    /** Shorter than this, a line ended because its writer ended it. */
    private const val WRAPPED_FROM = 56

    fun unwrapped(text: String): String {
        val out = StringBuilder()
        var last = 0
        for (raw in text.lines()) {
            val line = raw.trim()
            when {
                line.isEmpty() || rule.matches(line) || fence.matches(line) -> {
                    if (out.isNotEmpty() && !out.endsWith("\n\n")) out.append(if (out.endsWith("\n")) "\n" else "\n\n")
                    last = 0
                }
                line.startsWith("#") -> {
                    if (out.isNotEmpty() && !out.endsWith("\n\n")) out.append("\n\n")
                    out.append(line.trimStart('#').trim()).append("\n\n")
                    last = 0
                }
                else -> {
                    if (last > 0) out.append(if (last >= WRAPPED_FROM && !listItem.matches(raw)) " " else "\n")
                    out.append(line)
                    last = raw.length
                }
            }
        }
        return out.toString().trim().replace(link, "$1 ($2)").replace("`", "")
    }
}
