@testable import DictationCore
import XCTest

final class ThreeMicRoomTests: XCTestCase {
    private func tone(_ level: Float, hertz: Float, seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { level * sin(Float($0) * 2 * .pi * hertz / 16_000) }
    }

    /// 0.375 of the square of a tone, as the count on the real takes measured it.
    func testTheFloorIsWhatTheCountMeasured() throws {
        for (hertz, expected) in [(1_000, -44.26), (60, -68.5), (7_000, -60)] as [(Float, Double)] {
            var room = ThreeMicRoom()
            room.hear(tone(0.01, hertz: hertz, seconds: 3))
            let floor = try XCTUnwrap(room.floor)
            if hertz == 1_000 { XCTAssertEqual(floor, expected, accuracy: 0.1) } else { XCTAssertLessThan(floor, expected + 5) }
        }
    }

    func testSpeechInAQuietRoomIsNoLoudRoom() {
        var room = ThreeMicRoom()
        for _ in 0..<5 {
            room.hear(tone(0.3, hertz: 700, seconds: 0.8))
            room.hear(tone(0.008, hertz: 700, seconds: 0.2))
        }
        room.settle()
        XCTAssertFalse(room.isLoud)
        room.hear(tone(0.03, hertz: 500, seconds: 0.9))
        XCTAssertFalse(room.isLoud, "only when asked")
    }

    func testALoudRoomStaysLoudAndBlocksDoNotMatter() throws {
        let sound = tone(0.02, hertz: 900, seconds: 2) + tone(0.001, hertz: 900, seconds: 6)
        var room = ThreeMicRoom(), whole = ThreeMicRoom()
        for start in stride(from: 0, to: 32_000, by: 171) { room.hear(Array(sound[start..<min(32_000, start + 171)])) }
        whole.hear(Array(sound[..<32_000]))
        XCTAssertEqual(room.floor, whole.floor)
        room.settle()
        XCTAssertTrue(room.isLoud)
        room.hear(Array(sound[32_000...]))
        room.settle()
        XCTAssertTrue(room.isLoud, "never back")
        whole.hear(Array(sound[32_000...]))
        whole.settle()
        XCTAssertFalse(whole.isLoud)
    }

    func testNothingHeardIsQuiet() {
        var room = ThreeMicRoom()
        room.hear([Float](repeating: 0.5, count: 1_023))
        room.settle()
        XCTAssertFalse(room.isLoud)
        XCTAssertNil(room.floor)
    }
}
