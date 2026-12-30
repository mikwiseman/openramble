import AVFoundation
import DictationCore
import XCTest
@testable import LocalASR

final class FileAudioChunksTests: XCTestCase {
    /// The iPhone keyboard may hand its engine twenty seconds at a time and
    /// no more, so audio between twenty and thirty seconds, which a file
    /// keeps whole, is cut for it.
    func testAudioInMemoryIsCutAtTheCapEvenUnderThirtySeconds() {
        let speech = (0..<26 * 16_000).map { self.syllables($0, level: 0.1) }
        let pieces = FilePiecePlanner.pieces(of: speech)
        XCTAssertEqual(pieces.count, 2)
        XCTAssertEqual(pieces.first?.lowerBound, 0)
        XCTAssertEqual(pieces.first?.upperBound, pieces.last?.lowerBound, "continuous speech leaves no gap")
        XCTAssertEqual(pieces.last?.upperBound, speech.count)
        for piece in pieces { XCTAssertLessThanOrEqual(piece.count, 20 * 16_000) }

        let fits = Array(speech.prefix(20 * 16_000))
        XCTAssertEqual(FilePiecePlanner.pieces(of: fits), [0..<fits.count], "audio that fits goes whole")
        XCTAssertEqual(FilePiecePlanner.pieces(of: []), [])
    }

    func testThePlannerKeepsAShortFileWholeAndCutsNothingFromNothing() {
        var short = FilePiecePlanner()
        short.push([Float](repeating: 0, count: 29 * 16_000))
        XCTAssertEqual(short.finish(), [0..<29 * 16_000], "thirty seconds or less goes to the engine whole")

        var empty = FilePiecePlanner()
        XCTAssertEqual(empty.finish(), [])

        var silent = FilePiecePlanner()
        silent.push([Float](repeating: 0, count: 90 * 16_000))
        XCTAssertEqual(silent.finish(), [], "a long silence has no pieces")
    }

    /// Noise whose loudness changes every 20 ms, as syllables do; a steady
    /// tone would be taken for the room's floor.
    private func syllables(_ index: Int, level: Float) -> Float {
        var state = UInt32(truncatingIfNeeded: index / 320) &* 2_654_435_761 &+ 1
        state = state &* 1_664_525 &+ 1_013_904_223
        let loudness = 0.4 + 1.2 * Float(state >> 8) / Float(1 << 24)
        var noise = UInt32(truncatingIfNeeded: index) &* 747_796_405 &+ 2_891_336_453
        noise ^= noise >> 13
        noise = noise &* 1_274_126_177
        return level * loudness * (Float(noise >> 8) / Float(1 << 23) - 1)
    }
}
