import Foundation

/// Whether the room is loud enough for three microphones.
///
/// In a quiet room there is nothing to take away, and what the join does to the voice
/// itself costs a word now and then: 40 sentences on one MacBook had 0.4 of 100 more
/// wrong words with three microphones in a quiet room, and 1.6 fewer in a loud one.
/// So the join comes in where the first microphone's quiet moments are loud.
///
/// Asked at each pause and at the key. A room once loud stays loud for the take, so the
/// sound of a take changes over at most once.
public struct ThreeMicRoom: Sendable {
    /// Of the loudness of 64 ms windows, 250 to 3,500 Hz, the lowest tenth ends here in a
    /// loud room. Quiet rooms had -50 to -39 dB, rooms with a fan or a street -43 to -23.
    public static let loudFrom = -41.0

    public private(set) var isLoud = false
    private var filters = [Filter(highPass: 250), Filter(lowPass: 3_500)]
    private var sound: [Double] = []
    private var levels: [Double] = []

    private static let window = 1_024, hop = 512
    private static let weights: [Double] = (0..<window).map { pow(sin(.pi * Double($0) / Double(window)), 4) / Double(hop) }

    public init() {}

    /// What the first microphone hears, as loud as a take of one microphone is.
    public mutating func hear(_ samples: [Float]) {
        for sample in samples {
            var value = Double(sample)
            for index in filters.indices { value = filters[index].next(value) }
            sound.append(value)
            if sound.count == Self.window {
                var level = 0.0
                for index in 0..<Self.window { level += Self.weights[index] * sound[index] * sound[index] }
                levels.append(10 * log10(level + 1e-20))
                sound.removeFirst(Self.hop)
            }
        }
    }

    public mutating func settle() {
        guard !isLoud, let floor else { return }
        isLoud = floor > Self.loudFrom
    }

    var floor: Double? {
        guard !levels.isEmpty else { return nil }
        let sorted = levels.sorted(), place = 0.1 * Double(sorted.count - 1), low = Int(place)
        return sorted[low] + (place - Double(low)) * (sorted[min(low + 1, sorted.count - 1)] - sorted[low])
    }

    /// Butterworth, second order, at 16 kHz.
    private struct Filter {
        private let b: (Double, Double, Double), a: (Double, Double)
        private var x = (0.0, 0.0), y = (0.0, 0.0)

        init(highPass hertz: Double) { self.init(hertz, high: true) }
        init(lowPass hertz: Double) { self.init(hertz, high: false) }

        private init(_ hertz: Double, high: Bool) {
            let turn = 2 * Double.pi * hertz / 16_000, c = cos(turn), alpha = sin(turn) / 2.0.squareRoot()
            let side = high ? 1 + c : 1 - c, all = 1 + alpha
            b = (side / 2 / all, (high ? -side : side) / all, side / 2 / all)
            a = (-2 * c / all, (1 - alpha) / all)
        }

        mutating func next(_ value: Double) -> Double {
            let out = b.0 * value + b.1 * x.0 + b.2 * x.1 - a.0 * y.0 - a.1 * y.1
            (x, y) = ((value, x.0), (out, y.0))
            return out
        }
    }
}
