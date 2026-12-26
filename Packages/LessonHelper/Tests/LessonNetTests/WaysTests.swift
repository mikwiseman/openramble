import Foundation
import Testing
import VoiceLessons

@testable import LessonNet

/// The sum over all ways to place the words in time, against each way written out by itself.
struct WaysTests {
    private static func random(_ frames: Int, _ pieces: Int, _ dice: inout SplitMix) -> Cells {
        var cells = Cells(frames: frames, rows: pieces + 1, durations: 5)
        for i in cells.blank.indices {
            cells.blank[i] = .random(in: -4...0, using: &dice)
            cells.piece[i] = .random(in: -4...0, using: &dice)
            for d in 0..<5 { cells.duration[5 * i + d] = .random(in: -3...0, using: &dice) }
        }
        return cells
    }

    /// The chance of everything that can follow frame t with u pieces written.
    private static func ways(_ cells: Cells, _ t: Int = 0, _ u: Int = 0) -> Double {
        if t >= cells.frames { return 0 }
        let cell = t * cells.rows + u
        var sum = 0.0
        for d in 0..<5 {
            let far = cells.duration[5 * cell + d]
            if d > 0, t + d <= cells.frames {
                let rest = t + d == cells.frames ? (u == cells.rows - 1 ? 1 : 0) : ways(cells, t + d, u)
                sum += exp(cells.blank[cell] + far) * rest
            }
            if u < cells.rows - 1 { sum += exp(cells.piece[cell] + far) * ways(cells, t + d, u + 1) }
        }
        return sum
    }

    @Test func theSumOverAllWays() {
        var dice = SplitMix(seed: 1)
        for frames in 1...6 {
            for pieces in 0...3 {
                let cells = Self.random(frames, pieces, &dice)
                #expect(abs(cells.walked().chance - log(Self.ways(cells))) < 1e-9)
            }
        }
    }

    @Test func theUseIsTheSlopeOfTheSum() {
        var dice = SplitMix(seed: 2)
        let cells = Self.random(6, 3, &dice), use = cells.walked()
        #expect(abs(use.arcs.piece.reduce(0, +) - 3) < 1e-9)        // every way writes each piece once
        func check(_ table: WritableKeyPath<Cells, [Double]>) {
            for i in cells[keyPath: table].indices {
                var (up, down) = (cells, cells)
                up[keyPath: table][i] += 1e-5
                down[keyPath: table][i] -= 1e-5
                let slope = (up.walked().chance - down.walked().chance) / 2e-5
                #expect(abs(use.arcs[keyPath: table][i] - slope) < 1e-6)
            }
        }
        check(\.blank)
        check(\.piece)
        check(\.duration)
    }

    @Test func aLongClipStaysExact() {
        var dice = SplitMix(seed: 3)
        let cells = Self.random(375, 120, &dice), use = cells.walked()
        #expect(use.chance.isFinite)
        #expect(abs(use.arcs.piece.reduce(0, +) - 120) < 1e-6)
    }
}
