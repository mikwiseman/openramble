package com.waiwai.openramble.system;

/** Same document-order edges as iPhone's Spacing. Never retain editor text. */
final class CursorSpacing {
    private static final String CONNECTORS = "/\\@_-";
    private static final String SIGNS = "#=+&%~";
    private static final String OPENERS = "([{<«‹„‚“‘\"'¿¡״׳";

    private CursorSpacing() {}

    static String joined(CharSequence before, CharSequence after, String words) {
        if (words.isEmpty() || before == null) return words;
        int left = before.length() == 0 ? -1 : Character.codePointBefore(before, before.length());
        int right = after == null || after.length() == 0 ? -1 : after.charAt(0);
        // A low surrogate alone on the left can end an emoji. On the right
        // it means the cursor splits a pair. Leave that boundary alone.
        if (unspaced(left) || unspaced(right) || (right >= 0xDC00 && right <= 0xDFFF)
                || (word(right) && (word(left) || left == '.' || left == ':' || left == '?'))
                || CONNECTORS.indexOf(left) >= 0 || CONNECTORS.indexOf(right) >= 0
                || (word(right) && SIGNS.indexOf(left) >= 0) || SIGNS.indexOf(right) >= 0) return words;

        boolean opener = OPENERS.indexOf(left) >= 0
                || (word(right) && "»›”’".indexOf(left) >= 0)
                || (left == '»' && right == '«') || (left == '›' && right == '‹')
                || (left == '”' && right == '”') || (left == '’' && right == '’')
                || Character.getType(left) == Character.START_PUNCTUATION;
        if (before.length() > 1 && QUOTES.indexOf(left) >= 0) {
            int prior = before.charAt(before.length() - 2);
            opener = space(prior) || ":—–<«‹„‚“‘¿¡".indexOf(prior) >= 0
                    || Character.getType(prior) == Character.START_PUNCTUATION
                    || (word(right) && "'’".indexOf(left) >= 0);
            // French « … » has a space just before the closing mark.
            if (left == '»' && space(prior)) {
                String text = before.toString();
                int start = text.indexOf('«');
                if (start >= 0 && start < text.indexOf('»')) opener = false;
            }
        }
        int first = words.codePointAt(0), last = words.codePointBefore(words.length());
        boolean prefix = left >= 0 && !space(left) && !opener && !space(first)
                && ",.;:!?…%)]}»›”’".indexOf(first) < 0 && !unspaced(edgeWord(words, true));
        boolean suffix = word(right) && spacedEnding(words, last);
        return (prefix ? " " : "") + words + (suffix ? " " : "");
    }

    static boolean stands(String payload, CharSequence before) {
        return !payload.isEmpty() && before != null && payload.contentEquals(before);
    }

    private static boolean spacedEnding(String words, int last) {
        // Keep a mail tag (name+) or a dialling prefix (+) attached.
        if (last == '+' && !words.endsWith("++")) return false;
        int type = Character.getType(last);
        boolean sign = (type >= Character.MATH_SYMBOL && type <= Character.OTHER_SYMBOL && last != '<')
                || "%#&".indexOf(last) >= 0 || last == 0xFE0F || last == 0x20E3;
        if (sign) {
            for (int i = words.length() - 1; i >= 0 && !space(words.charAt(i)); i--) {
                if ("/\\@".indexOf(words.charAt(i)) >= 0) return false;
            }
        }
        if (!sign && !word(last) && ".,;:!?…)]}»›”’\"'“«".indexOf(last) < 0) return false;
        int edge = edgeWord(words, false);
        return edge < 0 ? sign : !unspaced(edge);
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

    private static final String QUOTES = "\"'“‘”’«‹»›״׳";

    // The editor gives us just one unit. If our undo text ends in that
    // quote, it can tell us which side opened without another editor read.
    static CharSequence quoteContext(CharSequence edge, String inserted) {
        if (edge == null || edge.length() != 1 || QUOTES.indexOf(edge.charAt(0)) < 0) return edge;
        return inserted.endsWith(edge.toString()) ? inserted : edge;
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
                || (c >= 0x20000 && c <= 0x323AF) || (c >= 0xD840 && c <= 0xD888);
    }
}
