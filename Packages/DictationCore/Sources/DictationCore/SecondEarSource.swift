import Foundation

/// Who a dictation asks for a second hearing, while the person has it switched on.
///
/// Whatever goes wrong on this way, the first recognizer's words stand.
public struct SecondEarSource: Sendable {
    /// Longer takes are the first recognizer's alone: 30 seconds.
    public static let longestTake = 30 * 16_000

    /// What the person taught Ramble. These words are never respelled.
    let taught: [DictionaryReplacement]
    /// The person writes "еще" and not "ещё" (`WritingHabits`).
    let leavesYoOut: Bool
    /// What the second recognizer hears in 16 kHz samples, or nothing when it
    /// failed. It stops when its task is cancelled.
    let read: @Sendable ([Float]) async -> String?

    public init(
        taught: [DictionaryReplacement],
        leavesYoOut: Bool = false,
        read: @escaping @Sendable ([Float]) async -> String?
    ) {
        self.taught = taught
        self.leavesYoOut = leavesYoOut
        self.read = read
    }

    /// The longest a person waits for it. At the limit the first one's words go
    /// in, and the second one is told to stop.
    static func limit(forSamples count: Int) -> Duration {
        .milliseconds(700) + .milliseconds(40) * (Double(count) / 16_000)
    }

    /// What it hears in time.
    func heard(in samples: [Float]) async -> String? {
        try? await withTranscriptionDeadline(Self.limit(forSamples: samples.count)) { [read] in
            await read(samples)
        }
    }

    /// The take with the second one's spelling, or nothing when it stays as it is.
    ///
    /// `afterDictionary` is what the pipeline made of the same text: a word it
    /// put in is kept like a taught one.
    func respelled(
        _ text: String, words: [ASRResult.Word], heard: String, afterDictionary: String
    ) -> SecondEar.Outcome? {
        // Both are one letter to the rule. A taught name gets its ё back from
        // the dictionary, which reads the text after this.
        let other = leavesYoOut
            ? heard.replacing("\u{0451}", with: "\u{0435}").replacing("\u{0401}", with: "\u{0415}")
            : heard
        let outcome = SecondEar.respell(
            text,
            words: words,
            // One piece for each word is enough: the rule looks only at the
            // least certain one, and that is what a word's certainty is.
            pieces: words.map { .init(text: "\u{2581}" + $0.text, certainty: $0.confidence ?? 1) },
            other: other,
            keeping: SecondEar.keeping(in: text, afterDictionary: afterDictionary, taught: taught)
        )
        return outcome.changes.isEmpty ? nil : outcome
    }

    /// Whether the respelled take may stand in for `first`: it presses the same
    /// key at the end, breaks the line as often, loses all of the text to
    /// cleanup no more than `first` did, and still has every word the
    /// dictionary steps had put in.
    static func mayReplace(_ first: TextPipeline.Run, of text: String, by second: TextPipeline.Run) -> Bool {
        guard second.output.command == first.output.command,
              // A spoken "new line" is no command by now but a break in the text.
              second.output.text.count(where: \.isNewline) == first.output.text.count(where: \.isNewline),
              second.output.text.isEmpty == first.output.text.isEmpty else { return false }
        let before = SecondEar.plainWords(in: first.provenance.afterDictionary).map(\.letters)
        let after = SecondEar.plainWords(in: second.provenance.afterDictionary).map(\.letters)
        var rest = after[...]
        // In their order, each behind the one before.
        for step in SecondEar.steps(from: SecondEar.plainWords(in: text).map(\.letters), to: before)
        where !step.same && !step.new.isEmpty {
            let name = before[step.new]
            guard let start = rest.indices.first(where: { rest[$0...].starts(with: name) }) else { return false }
            rest = rest[(start + name.count)...]
        }
        return true
    }
}

/// What a second hearing did, in numbers only.
public struct SecondEarReport: Sendable, Equatable {
    /// How long the take is.
    public let audio: Duration
    /// What the person waited for it.
    public let waited: Duration
    /// Whether it answered in time.
    public let answered: Bool
    /// How many places were respelled.
    public let changes: Int

    public init(audio: Duration, waited: Duration, answered: Bool, changes: Int) {
        self.audio = audio
        self.waited = waited
        self.answered = answered
        self.changes = changes
    }
}
