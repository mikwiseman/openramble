import Foundation

/// The stretches of a take (in 16 kHz samples) that Voice Lock refused.
///
/// Text admission and owner-likeness filtering live in `SecondReadingDoor`.
public struct RefusedSound: Sendable, Equatable {
    /// Nothing refused.
    public static let none = RefusedSound()

    /// Non-empty, sorted, merged refused stretches in 16 kHz samples.
    public let stretches: [Range<Int>]

    /// Whether no sound in the take was refused.
    public var isEmpty: Bool { stretches.isEmpty }

    /// The single door enforcing this refusal.
    public var door: SecondReadingDoor { SecondReadingDoor(self) }

    public init(_ stretches: [Range<Int>] = []) {
        let nonEmpty = stretches.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int>] = []
        merged.reserveCapacity(nonEmpty.count)
        for range in nonEmpty {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        self.stretches = merged
    }

    public init(_ stretch: Range<Int>?) {
        self.init(stretch.map { [$0] } ?? [])
    }

    /// Refuses the entire take of `sampleCount` 16 kHz samples.
    public static func whole(_ sampleCount: Int) -> RefusedSound {
        sampleCount > 0 ? RefusedSound([0..<sampleCount]) : .none
    }

    /// Returns a copy that also refuses `stretch`.
    public func adding(_ stretch: Range<Int>) -> RefusedSound {
        guard !stretch.isEmpty else { return self }
        return RefusedSound(stretches + [stretch])
    }

    /// Whether a reader that gives no word times may read `sound` (in 16 kHz samples).
    /// Returns `false` as soon as any refused stretch overlaps `sound`.
    public func allowsUntimed(_ sound: Range<Int>) -> Bool {
        guard !stretches.isEmpty, !sound.isEmpty else { return true }
        return !stretches.contains { $0.overlaps(sound) }
    }

    /// Whether a reader that gives no word times may read a whole take of `sampleCount` samples.
    public func allowsUntimed(sampleCount: Int) -> Bool {
        allowsUntimed(0..<max(0, sampleCount))
    }

    /// The permitted prefix of `sound` (in 16 kHz samples) strictly before the
    /// earliest refused stretch that overlaps `sound`.
    public func permittedPrefix(of sound: Range<Int>) -> Range<Int>? {
        guard !sound.isEmpty else { return nil }
        guard let first = stretches.first(where: { $0.overlaps(sound) }) else { return sound }
        return first.lowerBound > sound.lowerBound ? sound.lowerBound..<first.lowerBound : nil
    }

    /// Whether `sound` (in 16 kHz samples) contains at least one sample outside
    /// every refused stretch.
    public func hasAllowedSound(in sound: Range<Int>) -> Bool {
        door.hasAllowedSound(in: sound)
    }

    /// Which of these timed words may stay: those whose finite midpoint
    /// (`start <= end`) lies outside every refused stretch.
    public func allowedWords(_ words: [ASRResult.Word]) -> [ASRResult.Word] {
        guard !stretches.isEmpty else { return words }
        return words.filter { word in
            guard word.start.isFinite, word.end.isFinite, word.start <= word.end else { return false }
            let midpoint = (word.start + word.end) * 8_000
            guard midpoint.isFinite, midpoint >= -1e15, midpoint <= 1e15 else { return false }
            let sample = Int(midpoint)
            return !stretches.contains { $0.contains(sample) }
        }
    }

    /// The text and timed words outside every refused stretch, routed through
    /// `SecondReadingDoor`.
    public func allowed(_ text: String, _ words: [ASRResult.Word]) -> (text: String, words: [ASRResult.Word]) {
        door.admit(text: text, words: words, heard: refusedSpan) ?? ("", [])
    }

    /// Applies `SecondReadingDoor` to a timed `ASRResult`.
    public func allowed(_ result: ASRResult) -> ASRResult? {
        door.admit(result, heard: refusedSpan)
    }

    private var refusedSpan: Range<Int> {
        guard let first = stretches.first, let last = stretches.last else { return 0..<0 }
        return first.lowerBound..<last.upperBound
    }
}
