import Foundation

/// The second recognizer where it leads (`LeadingEar`): what a take with Voice
/// Lock asks it, and what it needs for that.
///
/// It is there only on a Mac that has the lesson which taught the second
/// recognizer the person's voice. Whatever goes wrong on this way, a take is
/// written as it is without one.
public struct LeadingEarSource: Sendable {
    /// What the Lock knows of the person and of one take.
    public struct Voice: Sendable, Equatable {
        /// The person's voice, 256 numbers.
        public let mark: [Float]
        /// Four numbers for every 80 ms of the take; see `LeadingEar.write`.
        public let lock: [Float]
        /// Raw long-window spoken vs whispered likeness rows for `WhisperMode`.
        /// Empty when the profile has no whispered mark.
        public let whisperSteps: [WhisperMode.Step]
        /// Utterance-level cosine likeness of the whole take to the owner's
        /// spoken mark(s) (excluding `.whispered`), matching `VoiceLockGate`.
        public let spokenWholeSimilarity: Float?

        public init(
            mark: [Float],
            lock: [Float],
            whisperSteps: [WhisperMode.Step] = [],
            spokenWholeSimilarity: Float? = nil
        ) {
            self.mark = mark
            self.lock = lock
            self.whisperSteps = whisperSteps
            self.spokenWholeSimilarity = spokenWholeSimilarity
        }
    }

    /// A sound to read, and what the Lock knows of it.
    public struct Sound: Sendable, Equatable {
        public let samples: [Float]
        public let voice: Voice

        public init(samples: [Float], voice: Voice) {
            self.samples = samples
            self.voice = voice
        }
    }

    /// What it heard of the person in a part of a take, piece by piece, and what
    /// the Lock knows of that part. The times are those of the part: a word from
    /// the sound before it comes before its beginning.
    struct Part: Sendable, Equatable {
        let pieces: [[ASRResult.Word]]
        let lock: [Float]
    }

    /// The Lock's numbers for 16 kHz samples, or nothing while it knows nobody.
    public typealias Listener = @Sendable (_ samples: [Float]) async -> Voice?
    /// What the second recognizer hears of the person in each of `pieces`, with
    /// times of the take, or nothing when anything is wrong. It stops when its
    /// task is cancelled.
    public typealias Reader = @Sendable (
        _ samples: [Float], _ pieces: [Range<Int>], _ voice: Voice
    ) async -> [[ASRResult.Word]]?

    /// Up to here a take is read once the key is up, all of it. A longer one isn't
    /// through in the time a person waits. It is read part by part while they still
    /// speak, and the rule counts for each part (`LeadingParts`).
    public static let longestTake = SecondEarSource.longestTake
    let voice: Listener
    let read: Reader
    /// What a person waits for the last part of a long take. What isn't read by
    /// then the first one has written.
    var patience: Duration = .milliseconds(500)

    /// Keep the original calling convention for clients that pass a prediction
    /// callback. The take now supplies it at admission, before any reader runs.
    public init(
        voice: @escaping Listener, isExpected _: @escaping @Sendable () async -> Bool = { true }, read: @escaping Reader
    ) {
        (self.voice, self.read) = (voice, read)
    }

    /// So much of the sound before a part is read with it where nobody paused.
    static let overlap = 25 * step
    /// The Lock has four numbers for every 80 ms.
    static let step = 1_280

    /// Reads a part of a take in which the first one wrote `first`. The first
    /// `before` samples are those before the part.
    func part(_ samples: [Float], after before: Int, knowing first: [ASRResult.Word]) async -> Part? {
        guard let voice = await voice(samples), voice.lock.count >= 4, !Task.isCancelled else { return nil }
        let pieces = Self.pieces(of: samples.count, after: before, knowing: first)
        guard let words = await read(samples, pieces, voice) else { return nil }
        return Part(
            pieces: words.map { $0.shifted(by: -before) }, lock: Array(voice.lock.dropFirst(before / Self.step * 4))
        )
    }

    /// What of such a part is read: all of it, or what is left without the pauses
    /// between the first one's words.
    static func pieces(of count: Int, after before: Int, knowing first: [ASRResult.Word]) -> [Range<Int>] {
        LeadingEar.pieces(
            of: first.shifted(by: before), length: Double(count) / 16_000,
            longest: Double(SecondEarSource.longestTake) / 16_000
        ).map { LeadingEnglishSource.place(of: $0, in: count) }
    }

    /// Follows a take that begins now, in case it becomes a long one.
    func follow(_ isRussian: @escaping @Sendable (_ text: String) -> Bool) -> EarlyReadings<Part> {
        EarlyReadings(beyond: Self.longestTake, overlap: Self.overlap, isFor: isRussian) { samples, before, first in
            await part(samples, after: before, knowing: first?.words ?? [])
        }
    }
}

extension EarlyReadings where Reading == LeadingEarSource.Part {
    /// Whether all that was heard so far was spoken in a quiet place. There nobody
    /// waits for the second one when the key is up, and the first one has the Mac
    /// to itself.
    var isQuiet: Bool {
        let heard = heard
        return !heard.isEmpty && heard.allSatisfy { LeadingEar.isQuiet($0.lock) }
    }

    /// The key is up. Where others are heard in the take, its last part is read
    /// beside the first one: the person waits for the longer of the two, not for
    /// both. In a quiet place it stops reading: the first one is good there, and
    /// beside it even half a second of work is felt.
    ///
    /// - Returns: whether parts of the take were read. Then nothing cleaned is
    ///   asked for at its end.
    func takeIsOver(_ samples: [Float], startRestIfBegun: Bool = false) -> Bool {
        guard startRestIfBegun ? hasBegun : !heard.isEmpty else { return false }
        if isQuiet { stop() } else { readRest(of: samples, inPieces: startRestIfBegun) }
        return true
    }
}

extension SecondEarSource {
    /// This one, with the first recognizer as the judge of the Russian words:
    /// what the rule of `LeadingEar` was measured with in a quiet place.
    var judgedByEar: SecondEarSource {
        var source = self
        source.asksTheVoice.insert(.russian)
        return source
    }

    /// This one for a person who has waited for `spent` already.
    func after(_ spent: Duration) -> SecondEarSource {
        guard scope == nil else { return self } // A live take already subtracts elapsed time.
        var source = self
        source.limit = { [limit] in max(.zero, limit($0) - spent) }
        return source
    }

    /// Which of the first recognizer's words the leading ones may not replace:
    /// what `SecondEar` keeps, and what it wrote in Latin letters. Nothing at
    /// all where `text` is not these words. A dash the first one takes out of
    /// the text leaves an empty word behind.
    func standing(in text: String, words: [ASRResult.Word], afterDictionary: String) -> Set<Int>? {
        keeping(in: text, words: words, afterDictionary: afterDictionary)?.union(words.indices.filter {
            words[$0].text.lowercased().unicodeScalars.contains { ("a"..."z").contains($0) }
        })
    }

    /// Whether a take the second recognizer led may stand in for the first
    /// one's. Whole sentences may differ here, so what acts on the person's
    /// behalf must be the same in both: the key at the end, spoken line breaks,
    /// a sentence taken back, and every word the dictionary has put in.
    ///
    /// `unbroken` are the same two without paragraphs: those come from the
    /// pauses between words, which the two time a little differently.
    static func mayLead(
        _ second: TextPipeline.Run, insteadOf first: TextPipeline.Run, of text: String,
        unbroken: (second: TextPipeline.Run, first: TextPipeline.Run)
    ) -> Bool {
        second.output.command == first.output.command
            && second.output.text.isEmpty == first.output.text.isEmpty
            && mayReplace(unbroken.first, of: text, by: unbroken.second)
    }
}
