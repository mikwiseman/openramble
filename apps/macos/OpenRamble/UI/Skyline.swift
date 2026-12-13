import Foundation

/// Heights in the eight-unit Paper mark. A full signal draws its three
/// centred bars. Silence leaves three dots. A steady input stays steady.
struct Skyline: Equatable {
    static let rest = [2, 2, 2]
    static let peak = [5, 8, 6]

    private(set) var levels = Skyline.rest
    private var changedAt: [TimeInterval] = Array(repeating: -.infinity, count: Skyline.rest.count)
    private let hold: TimeInterval

    /// A short hold keeps the bars legible between audio callbacks.
    init(hold: TimeInterval = Bauspiel.Motion.Seconds.skylineHold) {
        self.hold = hold
    }

    /// Apply a square-root response so a quiet voice still registers.
    mutating func hear(_ peak: Float, at time: TimeInterval) {
        let loudness = Double(min(1, max(0, peak))).squareRoot()
        for column in levels.indices {
            let range = Self.peak[column] - Self.rest[column]
            let target = Self.rest[column] + Int((loudness * Double(range)).rounded())
            guard target != levels[column], time - changedAt[column] >= hold else { continue }
            levels[column] = target
            changedAt[column] = time
        }
    }
}
