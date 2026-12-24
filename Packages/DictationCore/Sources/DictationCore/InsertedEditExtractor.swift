import Foundation

/// Selecting the edit of the inserted fragment from the contents of another field.
///
/// Given: what the field was like immediately after insertion, where our fragment is in it and what
/// the field became later. The common prefix and suffix of the two states are cut off; if
/// everything that has changed lies inside our fragment - this is an edit of the dictation.
/// Edits of someone else's text and additions after insertion do not concern us
/// construction: their modified middle goes beyond the boundaries of the fragment.
public enum InsertedEditExtractor {
    public struct Edit: Equatable {
        /// The fragment as it was inserted.
        public let original: String
        /// Fragment after human editing.
        public let edited: String
    }

    public static func extract(
        baseline: String,
        current: String,
        inserted: String
    ) -> Edit? {
        guard let change = Change(baseline: baseline, current: current, inserted: inserted) else { return nil }
        let (changedStart, changedEnd) = (change.start, change.end)
        let (insertedStart, insertedEnd) = (change.insertedStart, change.insertedEnd)

        // The edit must lie entirely within the inserted fragment.
        guard changedStart >= insertedStart, changedEnd <= insertedEnd else { return nil }
        if changedStart == changedEnd {
            // Nothing was deleted from baseline - the person just ADDED text.
            // Adding at the border of a fragment is adding your own, not
            // our edit: only an insertion strictly inside is considered an edit.
            guard changedStart > insertedStart, changedStart < insertedEnd else { return nil }
        }

        // Fragment after editing: its length has changed by the difference in field lengths.
        let currentChars = change.current
        let delta = change.added
        let editedStart = insertedStart
        let editedEnd = insertedEnd + delta
        guard editedStart >= 0, editedEnd <= currentChars.count, editedStart <= editedEnd else {
            return nil
        }

        let edited = String(currentChars[editedStart..<editedEnd])
        guard !edited.isEmpty else { return nil }
        return Edit(original: inserted, edited: edited)
    }

    /// More than this wasn't typed in the half a minute the field is watched.
    private static let mostTyped = 300

    /// What the person wrote themselves since the insertion: words added
    /// before or after our fragment, with nothing else changed.
    public static func typed(baseline: String, current: String, inserted: String) -> String? {
        guard let change = Change(baseline: baseline, current: current, inserted: inserted),
              change.start == change.end, change.added <= mostTyped,
              change.start <= change.insertedStart || change.start >= change.insertedEnd
        else { return nil }
        return String(change.current[change.start..<(change.start + change.added)])
    }

    /// What is between the start and the end that two states of a field share.
    private struct Change {
        let current: [Character]
        /// The changed part, in characters of the baseline.
        let start: Int
        let end: Int
        /// How many characters the field gained.
        let added: Int
        /// Where our fragment stands in the baseline.
        let insertedStart: Int
        let insertedEnd: Int

        init?(baseline: String, current: String, inserted: String) {
            guard baseline != current, !inserted.isEmpty else { return nil }
            // The fragment is searched from the end: insertion was the last operation, and when
            // repeating the text in the field, our instance is the one closest to the tail.
            guard let insertedRange = baseline.range(of: inserted, options: .backwards) else {
                return nil
            }

            let baselineChars = Array(baseline)
            let currentChars = Array(current)

            var prefix = 0
            while prefix < baselineChars.count, prefix < currentChars.count,
                  baselineChars[prefix] == currentChars[prefix] {
                prefix += 1
            }
            var suffix = 0
            while suffix < baselineChars.count - prefix, suffix < currentChars.count - prefix,
                  baselineChars[baselineChars.count - 1 - suffix]
                      == currentChars[currentChars.count - 1 - suffix] {
                suffix += 1
            }

            self.current = currentChars
            start = prefix
            end = baselineChars.count - suffix
            added = currentChars.count - baselineChars.count
            insertedStart = baseline.distance(from: baseline.startIndex, to: insertedRange.lowerBound)
            insertedEnd = baseline.distance(from: baseline.startIndex, to: insertedRange.upperBound)
        }
    }
}
