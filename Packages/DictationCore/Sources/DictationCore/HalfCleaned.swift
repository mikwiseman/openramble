import Foundation

/// What the sound cleaner makes of a take in which others speak, too.
public struct HalfCleanedTake: Sendable, Equatable {
    /// Half cleaned, half as recorded. Nothing where the cleaner leaves less of
    /// the person than there was: such a take is read as it was recorded.
    public let sound: LeadingEarSource.Sound?
    /// How much what the cleaner has found is the person's voice, all of the take
    /// taken together. It finds somebody in a room full of strangers as well.
    public let likeness: Float

    public init(sound: LeadingEarSource.Sound?, likeness: Float) {
        self.sound = sound
        self.likeness = likeness
    }
}

/// Half of the sound cleaner's sound and half of the recorded one: what is read
/// of a take in which others speak too (`VoiceCleaning`).
///
/// The cleaner gives a voice back upside down and about 15 dB quieter. A
/// recognizer doesn't mind either, but added to the recorded sound as it comes,
/// it would take the person out of it. One factor for the whole take, the one
/// with which it comes nearest to the recorded sound, puts both right.
///
/// Counted with the second recognizer in the lead (`LeadingEar`) on 943 Russian
/// practice takes of 312 people, the wrong words of 100 with a stranger over the
/// person or in a café: 13.80 with the recorded sound, 14.24 with the cleaned one
/// alone, which loses more of the person's own words, and 12.74 with half of
/// each. Another share is another rule and wants its own measurement.
public enum HalfCleaned {
    /// How much of it is the cleaned sound.
    static let share: Float = 0.5

    /// Nothing where there is no cleaned sound of that length.
    public static func mix(_ recorded: [Float], with cleaned: [Float]) -> [Float]? {
        recorded.count == cleaned.count ? mix(recorded, with: cleaned, in: recorded.indices) : nil
    }

    /// A stretch of a take that is still being spoken, where more is recorded
    /// than cleaned. The factor is the one of all that is cleaned.
    public static func mix(_ recorded: [Float], with cleaned: [Float], in stretch: Range<Int>) -> [Float]? {
        guard stretch.lowerBound >= 0, stretch.upperBound <= cleaned.count, cleaned.count <= recorded.count,
              let factor = factor(from: cleaned, to: recorded) else { return nil }
        let ofCleaned = share * factor, ofRecorded = 1 - share
        return [Float](unsafeUninitializedCapacity: stretch.count) { mix, count in
            for (place, index) in stretch.enumerated() {
                mix[place] = ofCleaned * cleaned[index] + ofRecorded * recorded[index]
            }
            count = stretch.count
        }
    }

    /// With what the cleaned sound comes nearest to as much of the recorded one.
    private static func factor(from cleaned: [Float], to recorded: [Float]) -> Float? {
        var both = 0.0, own = 0.0
        for index in cleaned.indices {
            let sample = Double(cleaned[index])
            both += Double(recorded[index]) * sample
            own += sample * sample
        }
        let factor = Float(both / own)
        return factor.isFinite ? factor : nil
    }
}
