import Foundation

/// Deterministic SplitMix64 PRNG so every generated take is identified by a single `UInt64` seed
/// across macOS and Linux.
public struct SeededRNG: RandomNumberGenerator, Sendable, Equatable {
    public private(set) var state: UInt64

    public init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func nextInt(in range: Range<Int>) -> Int {
        precondition(!range.isEmpty)
        let span = UInt64(range.upperBound - range.lowerBound)
        return range.lowerBound + Int(next() % span)
    }

    public mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    public mutating func nextDouble() -> Double {
        Double(next() >> 11) * (1.0 / Double(1 << 53))
    }

    public mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * nextDouble()
    }

    public mutating func nextFloat(in range: ClosedRange<Float>) -> Float {
        Float(nextDouble(in: Double(range.lowerBound)...Double(range.upperBound)))
    }

    public mutating func chance(_ probability: Double) -> Bool {
        nextDouble() < probability
    }

    public mutating func pick<T>(_ elements: [T]) -> T {
        precondition(!elements.isEmpty)
        return elements[nextInt(in: 0..<elements.count)]
    }

    public mutating func weightedPick<T>(_ choices: [(weight: Int, value: T)]) -> T {
        let total = choices.reduce(0) { $0 + max(0, $1.weight) }
        precondition(total > 0)
        var target = nextInt(in: 0..<total)
        for choice in choices where choice.weight > 0 {
            if target < choice.weight { return choice.value }
            target -= choice.weight
        }
        return choices[choices.count - 1].value
    }
}
