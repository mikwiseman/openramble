/// Whether a text has one of a few English words, asked before any rule runs.
///
/// Most dictations have no spoken number and no spoken mark in them. This
/// reads the bytes once, makes no strings and asks no Unicode table, so such a
/// text costs next to nothing.
struct AsciiWords: Sendable {
    private let words: Set<UInt64>

    /// `words` are small Latin letters only, at most twelve each.
    init(_ words: some Sequence<String>) {
        self.words = Set(words.map { word in word.utf8.reduce(0) { Self.adding($1, to: $0) } })
    }

    /// Whether one of the words stands in `text`, in any case, with something
    /// other than a Latin letter on both sides.
    func isIn(_ text: String) -> Bool {
        var packed: UInt64 = 0
        var length = 0
        for byte in text.utf8 {
            let small = byte | 0x20
            if (0x61...0x7A).contains(small) {
                packed = Self.adding(small, to: packed)
                length += 1
            } else if length > 0 {
                if length <= 12, words.contains(packed) { return true }
                packed = 0
                length = 0
            }
        }
        return length > 0 && length <= 12 && words.contains(packed)
    }

    /// Five bits a letter: twelve letters fit in one number.
    private static func adding(_ letter: UInt8, to packed: UInt64) -> UInt64 {
        packed << 5 | UInt64(letter & 0x1F)
    }
}
