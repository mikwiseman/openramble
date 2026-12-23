import Foundation

/// Whether a dictation is the person alone. Only such ones teach: from others
/// Ramble would learn to write strangers.
public enum LessonVoice {
    /// Seconds of one step of the comparison with a voice.
    static let step = 0.08

    /// What the comparison of a dictation with the person's voice shows.
    public struct Look: Equatable, Sendable {
        /// How alike the whole dictation is, up to 1.
        public var alike: Double
        /// For every step in which somebody speaks: how alike its surroundings
        /// are (1.6 seconds), and how loud it is beside the rest of the dictation.
        public var steps: [(alike: Double, loud: Double)]

        public init(alike: Double, steps: [(alike: Double, loud: Double)]) {
            self.alike = alike
            self.steps = steps
        }

        /// From the four numbers a step that the engine gives: near, wide, loudness, somebody speaks.
        public init(alike: Double, curve: [Float]) {
            self.init(alike: alike, steps: stride(from: 0, to: curve.count - 3, by: 4).compactMap {
                curve[$0 + 3] < 0.5 ? nil : (Double(curve[$0 + 1]), Double(curve[$0 + 2]))
            })
        }

        public static func == (a: Look, b: Look) -> Bool {
            a.alike == b.alike && a.steps.elementsEqual(b.steps) { $0 == $1 }
        }
    }

    /// The rule that chose the lessons of the first person who was taught, measured on their recordings.
    public static func isAlone(_ look: Look) -> Bool {
        guard look.alike.isFinite, Double(look.steps.count) * step >= 1.5, look.alike >= 0.55 else { return false }
        var run = 0, longest = 0, low = 0, loud = 0, lowAndLoud = 0
        for s in look.steps {
            let other = !(s.alike >= 0.30)
            run = other ? run + 1 : 0
            longest = max(longest, run)
            low += other ? 1 : 0
            if s.loud > -0.3 {
                loud += 1
                lowAndLoud += other ? 1 : 0
            }
        }
        return Double(longest) * step < 1.2 && Double(low) <= 0.08 * Double(look.steps.count) && Double(lowAndLoud) <= 0.05 * Double(loud)
    }

    /// The person's voice out of their dictations, for who never taught Voice
    /// Lock: the mean of those that sound like each other. `nil` if it isn't
    /// clear who the person is.
    public static func common(_ prints: [(seconds: Double, voice: [Float])]) -> [Float]? {
        let all = prints.map { (seconds: $0.seconds, voice: unit($0.voice)) }
        var best: [Int] = []
        for a in all {
            let alike = all.indices.filter { zip(a.voice, all[$0].voice).reduce(0) { $0 + $1.0 * $1.1 } >= 0.45 }
            if alike.count > best.count { best = alike }
        }
        guard best.count >= max(3, Int((0.7 * Double(all.count)).rounded(.up))), best.reduce(0, { $0 + all[$1].seconds }) >= 60,
              let size = all.first?.voice.count else { return nil }
        return unit((0..<size).map { k in best.reduce(0) { $0 + all[$1].voice[k] } })
    }

    private static func unit(_ x: [Float]) -> [Float] {
        let long = x.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return long > 0 ? x.map { $0 / long } : x
    }
}
