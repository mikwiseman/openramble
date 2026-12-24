package com.waiwai.openramble.system;

/** Same document-order edges as iPhone's Spacing. Never retain editor text. */
final class CursorSpacing {
    private static final String CONNECTORS = "/\\@#_-=+&%~";
    private static final String OPENERS = "([{<«‹„‚“‘\"'¿¡״׳";

    private CursorSpacing() {}

    static String joined(CharSequence before, CharSequence after, String words) {
        if (words.isEmpty() || before == null) return words;
        int left = before.length() == 0 ? -1 : before.charAt(before.length() - 1);
        int right = after == null || after.length() == 0 ? -1 : after.charAt(0);
        // Android gives us one UTF-16 unit. Never split a surrogate pair
        // or guess a space within a word, link, path or identifier.
        if (unspaced(left) || unspaced(right)
                || (word(right) && (word(left) || left == '.' || left == ':' || left == '?'))
                || CONNECTORS.indexOf(left) >= 0 || CONNECTORS.indexOf(right) >= 0) return words;

        boolean opener = OPENERS.indexOf(left) >= 0
                || (word(right) && "»›”’".indexOf(left) >= 0)
                || (left == '»' && right == '«') || (left == '›' && right == '‹')
                || (left == '”' && right == '”') || (left == '’' && right == '’')
                || Character.getType(left) == Character.START_PUNCTUATION;
        int first = words.codePointAt(0), last = words.codePointBefore(words.length());
        boolean prefix = left >= 0 && !space(left) && !opener && !space(first)
                && ",.;:!?…%)]}»›”’".indexOf(first) < 0 && !unspaced(edgeWord(words, true));
        boolean suffix = word(right) && (word(last) || ".,;:!?…)]}»›”’\"'“«".indexOf(last) >= 0)
                && spacedEnding(words);
        return (prefix ? " " : "") + words + (suffix ? " " : "");
    }

    static boolean stands(String payload, CharSequence before) {
        return !payload.isEmpty() && before != null && payload.contentEquals(before);
    }

    private static boolean spacedEnding(String words) {
        int last = edgeWord(words, false);
        return last >= 0 && !unspaced(last);
    }

    private static int edgeWord(String text, boolean first) {
        int i = first ? 0 : text.length();
        while (first ? i < text.length() : i > 0) {
            int c = first ? text.codePointAt(i) : text.codePointBefore(i);
            if (Character.isLetterOrDigit(c)) return c;
            i += first ? Character.charCount(c) : -Character.charCount(c);
        }
        return -1;
    }

    private static boolean space(int c) {
        return Character.isWhitespace(c) || Character.isSpaceChar(c);
    }

    private static boolean word(int c) {
        return Character.isLetterOrDigit(c) || Character.getType(c) == Character.NON_SPACING_MARK;
    }

    private static boolean unspaced(int c) {
        return (c >= 0x0E00 && c <= 0x0E7F) || (c >= 0x3000 && c <= 0x30FF)
                || (c >= 0x31F0 && c <= 0x31FF) || (c >= 0x3400 && c <= 0x9FFF)
                || (c >= 0xF900 && c <= 0xFAFF) || (c >= 0xFF61 && c <= 0xFF9F)
                || (c >= 0x20000 && c <= 0x323AF) || (c >= 0xD840 && c <= 0xD888)
                || (c >= 0xDC00 && c <= 0xDFFF);
    }
}
