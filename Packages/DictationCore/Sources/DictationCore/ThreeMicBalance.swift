import Foundation

/// Whether the three microphones of a take hear alike.
///
/// They lie 2 cm apart, so in the middle moment of a take they are about equally
/// loud, whoever speaks and from wherever: on 51 real takes of a MacBook the
/// loudest and the quietest were 3.1 to 4.5 dB apart, in pieces of 0.3 s at most
/// 5.3. A dead microphone, or one under a hand or a cable, breaks that. The small
/// network then takes the person for nobody: with microphone 1 10 dB down in 9 of
/// the 51, with a dead one in all of them. Its opinion must not silence such a take.
public enum ThreeMicBalance: Sendable, Equatable {
    case even
    /// Another microphone is the odd one: microphone 1 is read alone.
    case first
    /// Microphone 1 hears far less than both others, or nothing. This one is read.
    case instead(Int)

    /// Loudest against quietest.
    public static let widest = 7.0
    /// How much louder than microphone 1 both others are when it is the bad one.
    /// Healthy, one is as loud as it and the other 3 dB below.
    static let above = 3.0
    static let moment = 320

    /// `planar`: one 16 kHz channel of equal length for each microphone.
    public static func of(_ planar: [[Float]]) -> ThreeMicBalance {
        guard planar.count == 3, let count = planar.first?.count, count > 0,
              planar.allSatisfy({ $0.count == count }) else { return .first }
        var over = [[Double]](repeating: [], count: 3)
        for start in stride(from: 0, to: count, by: moment) {
            let levels = planar.map { level($0[start..<min(count, start + moment)]) }
            // Before the microphones run there is nothing to compare.
            guard levels.contains(where: { $0 > silent + 1 }) else { continue }
            for index in 0..<3 { over[index].append(levels[index] - levels[0]) }
        }
        guard !over[0].isEmpty else { return .even }
        let middle = over.map { $0.sorted()[$0.count / 2] }
        guard middle.max()! - middle.min()! > widest else { return .even }
        // With microphone 2 dead as well, the third is still far above both.
        let best = middle[2] >= middle[1] ? 2 : 1
        let isDead = planar[0].allSatisfy { $0 == 0 }
        return min(middle[1], middle[2]) > above || isDead && middle[best] > above ? .instead(best) : .first
    }

    private static let silent = -140.0
    private static func level(_ sound: ArraySlice<Float>) -> Double {
        let power = sound.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(sound.count)
        return power.isFinite ? 10 * log10(max(power, 1e-14)) : silent
    }
}
