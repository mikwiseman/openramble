import Foundation

/// Who a dictation asks for a second hearing, while the person has it switched on.
///
/// Whatever goes wrong on this way, the first recognizer's words stand.
public struct SecondEarSource: Sendable {
    /// Longer takes are the first recognizer's alone: 30 seconds.
    public static let longestTake = 30 * 16_000

    /// What the person taught Ramble. These words are never respelled.
    let taught: [DictionaryReplacement]
    /// When the second recognizer reads.
    public let pace: Pace
    /// What the second recognizer hears in 16 kHz samples, or nothing when it
    /// failed. It stops when its task is cancelled.
    let read: @Sendable ([Float]) async -> String?

    public enum Pace: String, Sendable {
        /// The whole take, once the first one has written it.
        case atTheEnd
        /// The take so far in every pause, and what it heard in the one the key
        /// goes up in counts. That is the reading of the end, only earlier. A
        /// take the key cuts off in the middle of a word is read as at the end.
        case inPauses
        /// Every piece as soon as it is cut, and the pauses. The take is put
        /// together from its pieces, so it may be of any length; a piece may not
        /// be longer than `longestTake`.
        case inPieces
    }

    public init(
        taught: [DictionaryReplacement],
        pace: Pace = .atTheEnd,
        read: @escaping @Sendable ([Float]) async -> String?
    ) {
        self.taught = taught
        self.pace = pace
        self.read = read
    }

    /// Follows a take that begins now, unless everything waits for the end.
    func follow() -> EarlyReadings<String>? {
        guard pace != .atTheEnd else { return nil }
        let reach: EarlyReadings<String>.Reach = pace == .inPieces ? .pieces : .takeSoFar(upTo: Self.longestTake)
        return EarlyReadings(reach: reach, wants: { SecondEar.asks($0) }) { [read] samples in
            samples.count <= Self.longestTake ? await read(samples) : nil
        }
    }

    /// Whether a take of these stretches is for the second one at all.
    func takes(_ stretches: [TakeStretch], of samples: [Float]) -> Bool {
        samples.count <= Self.longestTake
            || pace == .inPieces && stretches.contains { $0.range.count <= Self.longestTake }
    }

    /// The longest a person waits for it. At the limit the first one's words go
    /// in, and the second one is told to stop.
    static func limit(forSamples count: Int) -> Duration {
        .milliseconds(700) + .milliseconds(40) * (Double(count) / 16_000)
    }

    /// What it hears in time.
    ///
    /// - Parameters:
    ///   - stretches: how the first one read the take, piece by piece.
    ///   - early: what the second one has read while the person spoke.
    func heard(in samples: [Float], stretches: [TakeStretch], early: EarlyReadings<String>?) async -> String? {
        // Only in pieces does it matter how the first one cut the take.
        let whole = 0..<(stretches.last?.range.upperBound ?? 0)
        let stretches = pace == .inPieces && stretches.count > 1 ? stretches
            : [TakeStretch(range: whole, text: stretches.map(\.text).joined(separator: " "))]
        early?.close(keeping: stretches.map(\.range))
        guard let early, stretches.count > 1 || early.progress(of: whole).isStarted else {
            return await heard(in: samples)
        }

        // One limit for all of them, as long as what is still to be read asks for.
        let missing = stretches.filter { isFor($0) && !early.progress(of: $0.range).isDone }
        let end = ContinuousClock.now + Self.limit(forSamples: missing.reduce(0) { $0 + $1.range.count })
        var texts: [String] = []
        var heardAny = false
        for stretch in stretches {
            var text: String?
            if isFor(stretch) {
                let left = max(.zero, ContinuousClock.now.duration(to: end))
                text = try? await withTranscriptionDeadline(left) { [read] in
                    early.progress(of: stretch.range).isStarted
                        ? await early.reading(of: stretch.range)
                        : await read(Array(samples[stretch.range]))
                }
            }
            heardAny = heardAny || text != nil
            // Where it has nothing to say, the first one agrees with itself.
            texts.append(text ?? stretch.text)
        }
        early.cancel()
        return heardAny ? texts.joined(separator: " ") : nil
    }

    private func isFor(_ stretch: TakeStretch) -> Bool {
        stretch.range.count <= Self.longestTake && SecondEar.asks(stretch.text)
    }

    private func heard(in samples: [Float]) async -> String? {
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
        let outcome = SecondEar.respell(
            text,
            words: words,
            // One piece for each word is enough: the rule looks only at the
            // least certain one, and that is what a word's certainty is.
            pieces: words.map { .init(text: "\u{2581}" + $0.text, certainty: $0.confidence ?? 1) },
            other: heard,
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

/// One stretch of a take as the recognizer read it.
struct TakeStretch: Sendable, Equatable {
    /// In samples of the take.
    let range: Range<Int>
    let text: String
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
