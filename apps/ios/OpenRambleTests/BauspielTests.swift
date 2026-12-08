import UIKit
import XCTest
@testable import OpenRamble

/// The small rules behind Bauspiel's screens: how a take's facts read, which
/// size its words take, how the voice builds its columns, and what the
/// download says while it runs.
final class TakeFactsTests: XCTestCase {
    func testALengthReadsInSecondsThenMinutesThenHours() {
        XCTAssertEqual(Take.length(0), "")
        XCTAssertEqual(Take.length(0.4), "", "under half a second is not a length worth saying")
        XCTAssertEqual(Take.length(3), "3 s")
        XCTAssertEqual(Take.length(6.4), "6 s")
        XCTAssertEqual(Take.length(59.6), "1 min")
        XCTAssertEqual(Take.length(72), "1 min 12 s")
        XCTAssertEqual(Take.length(600), "10 min")
        XCTAssertEqual(Take.length(3_723), "1 h 2 min")
        XCTAssertEqual(Take.length(7_200), "2 h")
    }

    func testTheTimeComesFirstThenTheLength() {
        let take = Take(duration: 6)
        let time = take.recordedAt.formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(take.meta, "\(time) · 6 s")
        XCTAssertEqual(Take(duration: 0).meta, Take(duration: 0).recordedAt.formatted(date: .omitted, time: .shortened),
                       "a take still being recorded has only its time")
    }

    func testWordsTakeTheSizeTheirLengthAllows() {
        XCTAssertEqual(WordsSize.for(String(repeating: "a", count: 140)), .large)
        XCTAssertEqual(WordsSize.for(String(repeating: "a", count: 141)), .medium)
        XCTAssertEqual(WordsSize.for(String(repeating: "a", count: 600)), .medium)
        XCTAssertEqual(WordsSize.for(String(repeating: "a", count: 601)), .small)
    }
}

final class SkylineTests: XCTestCase {
    private func levels(newest window: Float, rest: Float = 0) -> [Float] {
        Array(repeating: rest, count: 52) + Array(repeating: window, count: 4)
    }

    func testSilenceIsOneFlatRow() {
        var sky = Skyline()
        sky.hear(Array(repeating: 0, count: 56), at: 0)
        XCTAssertEqual(sky.heights, [1, 1, 1, 1, 1])
    }

    func testTheNewestVoiceRisesOnTheRight() {
        var sky = Skyline()
        sky.hear(levels(newest: 1), at: 0)
        XCTAssertEqual(sky.heights, [1, 1, 1, 1, 5])
    }

    func testABlockThatAppearsStaysAWhile() {
        var sky = Skyline()
        sky.hear(levels(newest: 1), at: 0)
        sky.hear(Array(repeating: 0, count: 56), at: 0.1)
        XCTAssertEqual(sky.heights.last, 5, "a block stays at least 180 ms")
        sky.hear(Array(repeating: 0, count: 56), at: 0.2)
        XCTAssertEqual(sky.heights.last, 1)
    }

    func testUnderReduceMotionAColumnChangesFourTimesASecondAtMost() {
        var sky = Skyline(reduceMotion: true)
        sky.hear(levels(newest: 1), at: 0)
        XCTAssertEqual(sky.heights.last, 5)
        sky.hear(levels(newest: 0.5), at: 0.1)
        XCTAssertEqual(sky.heights.last, 5, "too soon to change again")
        sky.hear(levels(newest: 0.5), at: 0.3)
        XCTAssertEqual(sky.heights.last, 3)
    }
}

final class DownloadPaceTests: XCTestCase {
    func testSizesReadInWholeMegabytes() {
        XCTAssertEqual(DownloadPace.sizes(received: 213_400_000, total: 486_280_032), "213 of 486 MB")
        XCTAssertEqual(DownloadPace.size(486_280_032), "486 MB")
    }

    func testNoBytesForTenSecondsIsWaitingForTheNetwork() {
        var pace = DownloadPace()
        pace.note(received: 1_000_000, at: 0)
        XCTAssertFalse(pace.isStalled(at: 9))
        XCTAssertTrue(pace.isStalled(at: 10))
        pace.note(received: 2_000_000, at: 11)
        XCTAssertFalse(pace.isStalled(at: 11))
    }

    func testTheTimeLeftComesFromThePaceSoFar() {
        var pace = DownloadPace()
        XCTAssertNil(pace.left(total: 400_000_000, at: 0))
        pace.note(received: 100_000_000, at: 0)
        pace.note(received: 110_000_000, at: 10)
        // 1 MB a second with 290 MB to go.
        XCTAssertEqual(pace.left(total: 400_000_000, at: 10), "about 5 min left")
        pace.note(received: 395_000_000, at: 20)
        XCTAssertEqual(pace.left(total: 400_000_000, at: 20), "less than a minute left")
    }
}

final class ToolTests: XCTestCase {
    /// One family on every platform: the iPhone draws search, copy, share
    /// and delete itself, as the Mac, Windows and Linux do.
    func testEveryToolTheAppNamesIsDrawnInTheFamily() {
        let named = [
            "ic-search", "ic-copy", "ic-share", "ic-delete", "ic-more", "ic-close", "ic-play", "ic-pause",
            "ic-edit", "ic-settings", "ic-info", "ic-file", "ic-export", "ic-words", "ic-key", "ic-microphone",
            "ic-download", "ic-sound", "ic-meeting", "ic-forward",
        ]
        for name in named {
            XCTAssertNotNil(UIImage(named: name), name)
        }
    }
}
