import Foundation

/// Whether the person is in a sound, asked of the quarter of it that is most like
/// them: wherever others talk, they talk for longer than the person does and are as
/// loud, so neither the middle of a take nor its loud part tells anything.
///
/// Measured with the long-window likeness (`ore_speaker`, one step every 80 ms, a step
/// without a voice is 0): with only colleagues talking 0 of 86 English takes reach
/// `leastLikeness`, soft speech beside them always does, a whisper as loud as they are
/// in 94 of 100.
public enum PersonsQuarter {
    /// The share of all steps that is asked.
    public static let share: Double = 0.25
    /// At least so much like the person the quarter is on average when they are there.
    public static let leastLikeness: Double = 0.36
    /// The same for a take in which the first recognizer heard nobody: there two voices
    /// at once make every step less like the person. It can be this low because
    /// `BlankTake` also holds the words against the loudest voice's.
    public static let leastInABlankTake: Double = 0.08
    /// And for a whisper that nobody taught Ramble, held against the person's usual voice:
    /// from here on it may be theirs, and up to here it isn't their usual voice.
    public static let inAWhisper: ClosedRange<Double> = 0.20...0.50

    /// The places of the quarter: the highest numbers, and all that equal the last of them.
    public static func places(in likeness: [Float]) -> [Int] {
        guard !likeness.isEmpty else { return [] }
        let count = max(1, Int((Double(likeness.count) * share).rounded(.up)))
        let least = likeness.sorted(by: >)[count - 1]
        return likeness.indices.filter { likeness[$0] >= least }
    }

    /// How much the quarter is like the person on average, or nothing without a sound.
    public static func likeness(of steps: [Float]) -> Double? {
        let places = places(in: steps)
        guard !places.isEmpty else { return nil }
        return places.reduce(0) { $0 + Double(steps[$1]) } / Double(places.count)
    }

    /// Whether the person surely speaks in a sound, aloud or whispered. Without a voice to ask
    /// for it isn't sure. The limit was measured on whole dictations, not on two words, so
    /// this may only decide what costs nothing when it says no.
    public static func isSurelyThere(in voice: LeadingEarSource.Voice?) -> Bool {
        guard let voice else { return false }
        let steps = voice.whisperSteps.isEmpty
            ? stride(from: 1, to: voice.lock.count, by: 4).map { voice.lock[$0] }
            : voice.whisperSteps.map { max($0.spokenLong, $0.whisperedLong) }
        return likeness(of: steps).map { $0 >= leastLikeness } ?? false
    }

    /// How loud the quarter is, in dBFS, whatever the others around it do.
    /// - Parameters:
    ///   - samples: the sound as it was recorded, 16 kHz.
    ///   - likeness: one number for every 80 ms of it.
    static func loudness(of samples: [Float], by likeness: [Float]) -> Double? {
        let length = Int(WhisperMode.stepSeconds * 16_000)
        var energy = 0.0, count = 0
        for place in places(in: likeness) where (place + 1) * length <= samples.count {
            for sample in samples[place * length..<(place + 1) * length] {
                energy += Double(sample) * Double(sample)
            }
            count += length
        }
        guard count > 0, energy.isFinite else { return nil }
        return 10 * log10(energy / Double(count) + 1e-12)
    }
}
