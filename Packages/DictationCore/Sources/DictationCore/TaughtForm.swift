import Foundation

/// A form that must reach the person's dictionary or snippet expander unchanged.
/// Unlike vocabulary hints these never influence the search or share its limit.
public struct TaughtForm: Sendable, Equatable {
    public let text: String
    public let takesEndings: Bool

    public init(_ text: String, takesEndings: Bool) {
        self.text = text
        self.takesEndings = takesEndings
    }

    /// Pass only personal entries here, including text-only corrections.
    public static func forms(
        for replacements: [DictionaryReplacement], snippets: [VoiceSnippet], ownNames: [String] = []
    ) -> [Self] {
        var result: [Self] = []
        func add(_ text: String, _ endings: Bool) {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            result.append(Self(text, takesEndings: endings))
        }
        for entry in replacements {
            add(entry.spoken, entry.inflects)
            if entry.spoken != entry.written { add(entry.written, entry.inflects) }
        }
        for snippet in snippets where !snippet.expansion.isEmpty {
            add(snippet.trigger, false)
        }
        for reading in HeardNames.readings(for: replacements, ownNames: ownNames) {
            add(reading, true)
        }
        return result
    }
}

/// A taught phrase can straddle two calls. Scope this information to the
/// recognition task so a preview or an unrelated file never inherits it.
public struct RecognitionCut: Sendable {
    @TaskLocal public static var current = Self()
    public let before: Bool
    public let after: Bool
    /// Exact start in the recording when the dictation is read in pieces.
    var sampleOffset = 0

    public init(before: Bool = false, after: Bool = false) {
        self.before = before
        self.after = after
    }

    /// A piece may itself be divided again, for instance on the keyboard.
    public static func piece(before: Bool, after: Bool, from sample: Int = 0) -> Self {
        var cut = Self(before: before || current.before, after: after || current.after)
        cut.sampleOffset = current.sampleOffset + sample
        return cut
    }
}
