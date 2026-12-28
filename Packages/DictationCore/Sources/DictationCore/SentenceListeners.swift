import Foundation

/// Whom `SentenceTeam` asks about a take, and in which order.
///
/// Whatever can't be asked in time, the older rule for two readers stands
/// (`TwoReaders`).
public struct SentenceListeners: Sendable {
    /// How likely the ear finds each sentence in a sound it has heard; nil for one that it can't write.
    public typealias Ear = @Sendable (_ sentences: [String]) async -> [Double?]

    /// The ear as it heard the take with Voice Lock, by `ASRResult.engineRun`.
    /// Asked first: the next run of the engine takes its frames away.
    let locked: @Sendable (_ run: UInt64) async -> Ear?
    /// The take heard once more without the Lock.
    let open: @Sendable (_ samples: [Float]) async -> (text: String, ear: Ear)?
    /// The English model's sentence where it has to write one.
    let english: @Sendable (_ samples: [Float]) async -> String?
    /// The English model's opinion, for each word and for the end.
    let judge: @Sendable (_ sentences: [String], _ samples: [Float]) async -> [[Double]]?
    /// How much the voice is the person's, for every 80 ms.
    let likeness: @Sendable (_ samples: [Float]) async -> [Float]?

    public init(
        locked: @escaping @Sendable (_ run: UInt64) async -> Ear?,
        open: @escaping @Sendable (_ samples: [Float]) async -> (text: String, ear: Ear)?,
        english: @escaping @Sendable (_ samples: [Float]) async -> String?,
        judge: @escaping @Sendable (_ sentences: [String], _ samples: [Float]) async -> [[Double]]?,
        likeness: @escaping @Sendable (_ samples: [Float]) async -> [Float]?
    ) {
        (self.locked, self.open, self.english, self.judge, self.likeness) = (locked, open, english, judge, likeness)
    }

    /// The sentence of a take that Voice Lock let through as `first` in the engine's
    /// `run`, and that the English model read as `second`. Empty is nobody, nil where
    /// somebody gave no answer.
    func sentence(first: String, run: UInt64?, second: String, in samples: [Float]) async -> String? {
        guard let run, let locked = await locked(run) else { return nil }
        var second = second
        if SentenceTeam.words(second).isEmpty {
            guard let spoken = await english(samples) else { return nil }
            second = spoken
        }
        if SentenceTeam.same(first, second) { return second }
        guard let near = await likeness(samples).flatMap(Self.middle), let open = await open(samples) else { return nil }
        let texts = [first, second, open.text]
        async let chances = judge(texts, samples)
        async let withLock = locked(texts)
        async let withoutLock = open.ear(texts)
        guard let english = await chances else { return nil }
        let ears = await (withLock, withoutLock)
        guard english.count == 3, ears.0.count == 3, ears.1.count == 3, !Task.isCancelled else { return nil }
        let said = texts.indices.map {
            SentenceTeam.Sentence(texts[$0], locked: ears.0[$0], open: ears.1[$0], english: english[$0])
        }
        return SentenceTeam.choose(.init(locked: said[0], english: said[1], open: said[2], likeness: near))
    }

    /// The middle one, or the mean of the two in the middle.
    static func middle(_ values: [Float]) -> Double? {
        let sorted = values.sorted(), half = sorted.count / 2
        guard !sorted.isEmpty, sorted.allSatisfy(\.isFinite) else { return nil }
        return sorted.count.isMultiple(of: 2) ? (Double(sorted[half - 1]) + Double(sorted[half])) / 2 : Double(sorted[half])
    }
}
