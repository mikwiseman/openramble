import Foundation

/// Where the joined sound gives way to the first microphone.
///
/// Three microphones hear more than one does, and not only of the person: a finger
/// on the case beside one of them made the joined sound 20 dB louder for half a
/// second, while the first microphone heard nothing of it (2 of 60 real takes). And
/// a whisper is so little like the voice that the joiner knows that it could take
/// somebody nearby for the person: a whispered take is read from one microphone.
public struct ThreeMicGivingWay: Sendable {
    /// The most that the joined sound may be louder than the first microphone: 3 dB, as power.
    public static let ceiling: Float = 2
    /// How the one goes over into the other: 10 ms.
    public static let crossing = 160
    /// Loudness is taken every 4 ms over 16 ms.
    private static let step = 64, window = 4
    /// Under this both are silence.
    private static let silence: Float = 1e-9

    private var joined: [Float] = [], first: [Float] = []
    /// How much of the first microphone is in the sound right now.
    private var share: Float = 0

    public init() {}

    /// The next samples of `joined`, with those of the `first` microphone in their
    /// place where it is too loud, or all along if `always`.
    public mutating func next(_ sound: [Float], beside microphone: [Float], always: Bool = false) -> [Float] {
        guard sound.count == microphone.count, !sound.isEmpty else { return sound }
        let steps = stride(from: 0, to: sound.count, by: Self.step).map { $0..<min(sound.count, $0 + Self.step) }
        // Too loud by how much, as a factor for the joined sound; 1 where it isn't.
        let factors = steps.map { range -> Float in
            Self.note(sound[range], in: &joined)
            Self.note(microphone[range], in: &first)
            let most = Self.ceiling * first.reduce(0, +) + Self.silence, now = joined.reduce(0, +)
            return now > most ? (most / now).squareRoot() : 1
        }
        guard always || share > 0 || factors.contains(where: { $0 < 1 }) else { return sound }
        var out = sound
        let ahead = (Self.crossing + Self.step - 1) / Self.step
        for (index, range) in steps.enumerated() {
            let gives = always || factors[index..<min(factors.count, index + ahead + 1)].contains { $0 < 1 }
            for place in range {
                share = min(1, max(0, share + (gives ? 1 : -1) / Float(Self.crossing)))
                out[place] = sound[place] * factors[index] * (1 - share) + microphone[place] * share
            }
        }
        return out
    }

    private static func note(_ samples: ArraySlice<Float>, in powers: inout [Float]) {
        powers.append(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
        if powers.count > window { powers.removeFirst() }
    }
}
