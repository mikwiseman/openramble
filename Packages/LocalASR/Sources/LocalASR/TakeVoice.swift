import DictationCore
import Foundation

/// What Voice Lock found in the stretch that was recognized last, for whoever
/// asks about the same sound once more.
///
/// It remembers a sum of the sound and never the sound itself.
public final class TakeVoice: @unchecked Sendable {
    private let lock = NSLock()
    private var isWanted = false
    private var last: (sum: Int, voice: LeadingEarSource.Voice)?
    /// The looks at the sounds that were asked about last, done or not: the take,
    /// and what was made of it.
    private var looks: [(sum: Int, profile: VoiceLockProfile, asWhisper: Bool, answer: Task<SpeakerConditioning?, Never>)] = []
    private static let kept = 4

    public init() {}

    /// Whether anybody will ask: summing up a take that is never asked about
    /// would only keep the person waiting.
    public func want(_ isWanted: Bool) {
        lock.withLock {
            self.isWanted = isWanted
            if !isWanted { last = nil }
            looks = []
        }
    }

    public func keep(_ conditioning: SpeakerConditioning?, for samples: [Float]) {
        guard lock.withLock({ isWanted }) else { return }
        let last = conditioning.map { (Self.sum(of: samples), LeadingEarSource.Voice($0)) }
        if let last { UsualVoice.Reading.current?.record(last.1, of: samples) }
        lock.withLock { self.last = last }
    }

    /// What Voice Lock finds of `profile` in a stretch. The recognizers and the
    /// sound cleaner ask about the same one at the same time: whoever comes
    /// first has it looked at, and the others wait for the same answer.
    /// - Parameter asWhisper: the small network heard a whisper in it (`WhisperMode.marks`).
    ///   Who doesn't know that gets what was found with it.
    public func look(
        at samples: [Float], for profile: VoiceLockProfile, asWhisper: Bool = false,
        _ ask: @escaping @Sendable () async -> SpeakerConditioning?
    ) async -> SpeakerConditioning? {
        let sum = Self.sum(of: samples)
        let answer = lock.withLock {
            let same = looks.filter { $0.sum == sum && $0.profile == profile }
            if let known = same.first(where: \.asWhisper) ?? (asWhisper ? nil : same.first) { return known.answer }
            let answer = Task.detached(priority: .userInitiated) { await ask() }
            looks = looks.suffix(Self.kept - 1) + [(sum, profile, asWhisper, answer)]
            return answer
        }
        return await answer.value
    }

    public func voice(for samples: [Float]) -> LeadingEarSource.Voice? {
        guard let last = lock.withLock({ last }), last.sum == Self.sum(of: samples) else { return nil }
        return last.voice
    }

    /// Of the last stretch, whatever sound that was.
    public var lastVoice: LeadingEarSource.Voice? { lock.withLock { last?.voice } }

    private static func sum(of samples: [Float]) -> Int {
        var hasher = Hasher()
        hasher.combine(samples.count)
        samples.withUnsafeBytes { hasher.combine(bytes: $0) }
        return hasher.finalize()
    }
}

extension SpeakerConditioning {
    /// For a second recognizer that listens for the person.
    public init?(_ voice: LeadingEarSource.Voice) {
        self.init(ownerEmbedding: voice.mark, fddt: voice.lock)
    }
}

extension LeadingEarSource.Voice {
    public init(_ conditioning: SpeakerConditioning) {
        self.init(
            mark: conditioning.ownerEmbedding,
            lock: conditioning.fddt,
            whisperSteps: conditioning.whisperSteps,
            spokenWholeSimilarity: conditioning.spokenWholeSimilarity
        )
    }
}
