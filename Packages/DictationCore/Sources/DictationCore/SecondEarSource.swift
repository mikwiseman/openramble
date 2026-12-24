import Foundation

/// Who a dictation asks for a second hearing, while the person has it switched on.
///
/// Whatever goes wrong on this way, the first recognizer's words stand.
public struct SecondEarSource: Sendable {
    /// The longest stretch it is given at once: 30 seconds. A longer take is the
    /// first recognizer's alone, unless `hearsLongTakes`.
    public static let longestTake = 30 * 16_000

    /// What the person taught Ramble. These words are never respelled.
    let taught: [DictionaryReplacement]
    /// Whether a take longer than `longestTake` is heard as well: piece by piece,
    /// as the first recognizer has cut it, while the person speaks. In pieces it
    /// leaves words out, so there the rule keeps every word of the first one
    /// (`respelled`). A take up to that length is read whole, at the end.
    public let hearsLongTakes: Bool
    /// The person writes "еще" and not "ещё" (`WritingHabits`).
    let leavesYoOut: Bool
    /// What the second recognizer hears in 16 kHz samples, or nothing when it
    /// failed. It stops when its task is cancelled.
    let read: @Sendable ([Float]) async -> String?

    public init(
        taught: [DictionaryReplacement],
        leavesYoOut: Bool = false,
        hearsLongTakes: Bool = false,
        read: @escaping @Sendable ([Float]) async -> String?
    ) {
        self.taught = taught
        self.leavesYoOut = leavesYoOut
        self.hearsLongTakes = hearsLongTakes
        self.read = read
    }

    /// Follows a take that begins now, in case it becomes a long one.
    func follow() -> EarlyReadings<String>? {
        guard hearsLongTakes else { return nil }
        return EarlyReadings(beyond: Self.longestTake, wants: { SecondEar.asks($0) }) { [read] samples in
            samples.count <= Self.longestTake ? await read(samples) : nil
        }
    }

    /// Whether a take of these stretches is for the second one at all.
    func takes(_ stretches: [TakeStretch], of samples: [Float]) -> Bool {
        samples.count <= Self.longestTake || hearsLongTakes && stretches.contains(where: isFor)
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
        guard samples.count > Self.longestTake else {
            early?.cancel()
            return try? await withTranscriptionDeadline(Self.limit(forSamples: samples.count)) { [read] in
                await read(samples)
            }
        }
        guard let early else { return nil }
        early.close(keeping: stretches.map(\.range))
        // One limit for all that is missing, and never longer than for a take
        // that is read whole.
        let missing = stretches.filter { isFor($0) && !early.progress(of: $0.range).isDone }
        let count = min(missing.reduce(0) { $0 + $1.range.count }, Self.longestTake)
        let end = ContinuousClock.now + Self.limit(forSamples: count)
        var texts: [String] = []
        var heardAny = false
        for stretch in stretches {
            var text: String?
            if early.progress(of: stretch.range).isDone {
                text = await early.reading(of: stretch.range)
            } else if isFor(stretch) {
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

    /// The take with the second one's spelling, or nothing when it stays as it is.
    ///
    /// `afterDictionary` is what the pipeline made of the same text: a word it
    /// put in is kept like a taught one. `samples` is how long the take is: a
    /// long one was read in pieces.
    func respelled(
        _ text: String, words: [ASRResult.Word], heard: String, afterDictionary: String, samples: Int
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
            keeping: SecondEar.keeping(in: text, afterDictionary: afterDictionary, taught: taught),
            inPieces: samples > Self.longestTake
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
