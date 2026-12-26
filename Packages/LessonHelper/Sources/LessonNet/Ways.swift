import Foundation

/// What the model says in every cell (frame t, u pieces written so far): the logarithms of the
/// chances of "nothing new", of the right next piece and of each duration.
struct Cells {
    static let never = -1e30

    let frames, rows, durations: Int
    var blank, piece, duration: [Double]

    init(frames: Int, rows: Int, durations: Int, filledWith value: Double = 0) {
        (self.frames, self.rows, self.durations) = (frames, rows, durations)
        blank = .init(repeating: value, count: frames * rows)
        piece = blank
        duration = .init(repeating: 0, count: frames * rows * durations)
    }

    /// How often each arc is used on the way, over all ways to place these words in time.
    struct Use {
        /// The logarithm of the chance that the model writes exactly these words.
        var chance: Double
        /// The sums over the ways, in the same places as in `Cells`. This is also the slope of `chance`.
        var arcs: Cells
        /// How much of all ways passes each cell.
        func passed(_ cell: Int) -> Double { arcs.blank[cell] + arcs.piece[cell] }
    }

    /// Adds up every way to place the words in time (TDT, Xu et al. 2023, equation 7).
    ///
    /// From cell (t, u) two arcs leave: "nothing new" with a duration d of 1 or more to (t + d, u), and
    /// the next piece with any duration to (t + d, u + 1). The last arc is a "nothing new" that ends
    /// exactly behind the last frame.
    func walked() -> Use {
        let (frames, rows, most) = (frames, rows, durations)
        var at = [Double](repeating: Self.never, count: (frames + 1) * rows)
        var left = at, use = Cells(frames: frames, rows: rows, durations: durations)
        at[0] = 0
        left[frames * rows + rows - 1] = 0
        for t in 0..<frames {
            for u in 0..<rows {
                let here = at[t * rows + u], cell = t * rows + u
                if here <= Self.never / 2 { continue }
                for d in 0..<min(most, frames - t + 1) {
                    let far = here + duration[cell * most + d]
                    if d > 0 { Self.add(far + blank[cell], to: &at[(t + d) * rows + u]) }
                    if u < rows - 1, t + d < frames { Self.add(far + piece[cell], to: &at[(t + d) * rows + u + 1]) }
                }
            }
        }
        let chance = at[frames * rows + rows - 1]
        for t in (0..<frames).reversed() {
            for u in (0..<rows).reversed() {
                let cell = t * rows + u
                var sum = Self.never
                for d in 0..<min(most, frames - t + 1) {
                    let far = duration[cell * most + d], end = (t + d) * rows + u
                    if d > 0 { Self.add(far + blank[cell] + left[end], to: &sum) }
                    if u < rows - 1, t + d < frames { Self.add(far + piece[cell] + left[end + 1], to: &sum) }
                }
                left[cell] = sum
                // How many of all ways pass here, and with which arc they leave.
                let here = at[cell] - chance
                if here + sum < -80 { continue }
                for d in 0..<min(most, frames - t + 1) {
                    let far = here + duration[cell * most + d], end = (t + d) * rows + u
                    if d > 0 {
                        let share = exp(far + blank[cell] + left[end])
                        use.blank[cell] += share
                        use.duration[cell * most + d] += share
                    }
                    if u < rows - 1, t + d < frames {
                        let share = exp(far + piece[cell] + left[end + 1])
                        use.piece[cell] += share
                        use.duration[cell * most + d] += share
                    }
                }
            }
        }
        return Use(chance: chance, arcs: use)
    }

    /// log(exp(a) + exp(b)), kept in b.
    @inline(__always) private static func add(_ a: Double, to b: inout Double) {
        let high = max(a, b), apart = min(a, b) - high
        b = apart < -40 ? high : high + log1p(exp(apart))
    }
}
