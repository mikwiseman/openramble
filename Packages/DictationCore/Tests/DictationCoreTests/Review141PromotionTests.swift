import XCTest
@testable import DictationCore

final class Review141PromotionTests: XCTestCase {
    func testPauseAndCutCanHaveTheSameLengthAndDifferentSound() async throws {
        var cutter = SpeechSegmenter()
        for _ in 0..<160 { _ = cutter.observeEvent(peak: 0.3, count: 1_440) }
        var end: Int?
        var cut: Int?
        for _ in 0..<8 {
            switch cutter.observeEvent(peak: 0, count: 1_440) {
            case let .startSpeculative(offset): end = offset
            case let .commit(offset): cut = offset
            default: break
            }
        }
        let length = try XCTUnwrap(end)
        XCTAssertEqual(length, 236_160)
        XCTAssertEqual(cut, end)
        func signal(_ level: Float) -> [Float] {
            [Float](repeating: level, count: 230_400) + [Float](repeating: 0, count: length - 230_400)
        }
        let reader = StreamedSegmentRecognizer { samples in
            ASRResult(text: samples.first == 0.3 ? "Friday" : "Monday",
                      audioDuration: 14.76, processingDuration: 0.01)
        }
        reader.submitSpeculative(signal(0.7), baseOffset: 0)
        reader.submit(signal(0.3))
        guard case let .recognized(pieces) = await reader.finish() else {
            return XCTFail("expected the committed piece")
        }
        XCTAssertEqual(pieces, ["Friday"])
    }

    func testHelperPairsWordsWithTheSoundTheyCameFromInEitherOrder() async {
        for pauseFirst in [true, false] {
            let readings = EarlyReadings<String>(beyond: 0, wants: { _ in true }) { _, first in first }
            readings.submit(.startSpeculative(samples: [0.7], baseOffset: 0))
            if pauseFirst { readings.heard("Monday", in: [0.7], baseOffset: 0) }
            readings.submit(.commit([0.3]))
            if !pauseFirst { readings.heard("Monday", in: [0.7], baseOffset: 0) }
            readings.heard("Friday", in: [0.3], baseOffset: 0)
            let version = await readings.reading(of: 0..<1)
            XCTAssertEqual(version, "Friday")
        }
    }

    func testOverlappedCutPairsTheHelperWithItsCommittedCore() async {
        for pauseFirst in [true, false] {
            let readings = EarlyReadings<String>(beyond: 0, wants: { _ in true }) { _, first in first }
            readings.submit(.commit([0.2]))
            readings.submit(.startSpeculative(samples: [0.7], baseOffset: 1))
            if pauseFirst { readings.heard("Monday", in: [0.7], baseOffset: 1) }
            readings.submit(.commitOverlapped(
                samples: [0.2, 0.3], baseOffset: 1, coreCount: 1, overlap: 1, endedUnbroken: false
            ))
            if !pauseFirst { readings.heard("Monday", in: [0.7], baseOffset: 1) }
            readings.heard("Friday", in: [0.3], baseOffset: 1)
            let version = await readings.reading(of: 1..<2)
            XCTAssertEqual(version, "Friday")
        }
    }
}
