import Foundation

/// The voice sign, live: five columns of one to five blocks over the
/// microphone's level.
///
/// The bottom block always stands, so silence still shows the sign. A column
/// changes only at its top, and never twice within `hold`: a block that
/// appears stays at least that long, and a block that leaves stays away as
/// long. Across the five columns the heights follow a slow wave, so a steady
/// voice still moves like one. Pure: time arrives as a parameter.
struct Skyline: Equatable {
    static let rest = [1, 1, 1, 1, 1]
    static let blocks = 5

    private(set) var levels = Skyline.rest
    private var changedAt: [TimeInterval] = Array(repeating: -.infinity, count: Skyline.rest.count)
    private let hold: TimeInterval

    /// - Parameter hold: the least time between two changes of one column.
    ///   Reduce Motion stretches it to the slower step.
    init(hold: TimeInterval = Bauspiel.Motion.Seconds.skylineHold) {
        self.hold = hold
    }

    /// One microphone peak, 0...1, heard at `time` seconds.
    mutating func hear(_ peak: Float, at time: TimeInterval) {
        let loudness = Double(min(1, max(0, peak))).squareRoot()
        for column in levels.indices {
            let target = Self.level(loudness: loudness * Self.share(column: column, at: time))
            guard target != levels[column], time - changedAt[column] >= hold else { continue }
            levels[column] = target
            changedAt[column] = time
        }
    }

    /// How much of the voice a column shows at a moment: a sine across the
    /// columns that drifts with time.
    private static func share(column: Int, at time: TimeInterval) -> Double {
        0.55 + 0.45 * sin(2 * .pi * time / 1.6 + Double(column) * 1.25)
    }

    private static func level(loudness: Double) -> Int {
        min(blocks, max(1, 1 + Int((loudness * Double(blocks - 1)).rounded())))
    }
}
