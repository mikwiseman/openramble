import Foundation

/// Pure rules for continuing an existing take: joining words cleanly,
/// shifting word timestamps into the merged audio, and previewing the tail
/// of a long take while recording.
enum TakeContinuation {
    /// Half a second of quiet between the earlier recording and the new part,
    /// so playback breathes naturally and re-writing sees a clean pause.
    static let bridgeDuration: TimeInterval = 0.5

    /// Appends newly spoken words onto an existing take without altering what
    /// the person already had (including hand edits).
    static func joinText(existing: String, addition: String) -> String {
        let added = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !added.isEmpty else { return existing }
        let kept = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kept.isEmpty else { return added }
        let prefix = trimTrailingWhitespaceAndNewlines(existing)
        return "\(prefix)\n\n\(added)"
    }

    /// Combines the earlier word times with the new part's word times shifted
    /// by `offset` (existing audio length + bridge). When an existing take had
    /// words but no saved timestamps, returns empty rather than misaligned times.
    static func mergeTimes(
        existing: [TimedWord],
        existingText: String,
        addition: [TimedWord],
        offset: TimeInterval
    ) -> [TimedWord] {
        let shifted = addition.map {
            TimedWord(text: $0.text, start: $0.start + offset, end: $0.end + offset)
        }
        let hadWords = !existingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hadWords {
            return shifted
        }
        guard !existing.isEmpty else { return [] }
        return existing + shifted
    }

    /// The end of an existing take, trimmed cleanly on a word boundary for
    /// compact inline display on the home page while continuing.
    static func existingTailPreview(_ text: String, maxCharacters: Int = 220) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxCharacters, maxCharacters > 1 else { return trimmed }
        let start = trimmed.index(trimmed.endIndex, offsetBy: -(maxCharacters - 1))
        var cut = start
        if let space = trimmed[start...].firstIndex(where: \.isWhitespace) {
            let afterSpace = trimmed.index(after: space)
            if afterSpace < trimmed.endIndex {
                cut = afterSpace
            }
        }
        return "…" + String(trimmed[cut...])
    }

    private static func trimTrailingWhitespaceAndNewlines(_ value: String) -> String {
        var end = value.endIndex
        while end > value.startIndex {
            let before = value.index(before: end)
            let char = value[before]
            if char.isWhitespace || char.isNewline {
                end = before
            } else {
                break
            }
        }
        return String(value[..<end])
    }
}
