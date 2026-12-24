import Foundation
import XCTest
@testable import DictationCore

final class LipPictureGridTests: XCTestCase {
    private func makePicture(_ opening: Float, seen: Bool = true) -> LipPicture {
        LipPicture(
            seen: seen,
            opening: opening,
            width: 0.35,
            mouthPixels: [UInt8](repeating: 128, count: LipVoiceWeights.mouthPixelCount)
        )
    }

    func testNoAudioClockTimeProducesNil() {
        let origin = ContinuousClock.now
        let pic = TimedLipPicture(capturedAt: origin + .milliseconds(20), picture: makePicture(0.1))
        XCTAssertNil(LipPictureGrid.place([pic], audioStart: nil, sampleCount: 16_000))
        XCTAssertNil(LipPictureGrid.place([pic], audioStart: origin, sampleCount: 639))
    }

    func testPlaces25FPSPicturesWithJitterAndLeavesDroppedSlotUnseen() {
        let start = ContinuousClock.now
        // 5 slots (0.20 s = 3,200 samples), slot centers at 20, 60, 100, 140, 180 ms.
        // Drop slot 2 (100 ms); include small +/-5 ms jitter on the rest.
        let timed: [TimedLipPicture] = [
            TimedLipPicture(capturedAt: start + .milliseconds(16), picture: makePicture(0.10)),
            TimedLipPicture(capturedAt: start + .milliseconds(64), picture: makePicture(0.20)),
            // 100 ms dropped!
            TimedLipPicture(capturedAt: start + .milliseconds(138), picture: makePicture(0.40)),
            TimedLipPicture(capturedAt: start + .milliseconds(183), picture: makePicture(0.50)),
        ]

        let grid = LipPictureGrid.place(timed, audioStart: start, sampleCount: 3_200)
        XCTAssertEqual(grid?.count, 5)
        XCTAssertEqual(grid?[0].seen, true)
        XCTAssertEqual(grid?[0].opening ?? -1, 0.10, accuracy: 1e-6)
        XCTAssertEqual(grid?[1].seen, true)
        XCTAssertEqual(grid?[1].opening ?? -1, 0.20, accuracy: 1e-6)
        XCTAssertEqual(grid?[2].seen, false, "dropped 40 ms picture must be .unseen")
        XCTAssertEqual(grid?[3].seen, true)
        XCTAssertEqual(grid?[3].opening ?? -1, 0.40, accuracy: 1e-6)
        XCTAssertEqual(grid?[4].seen, true)
        XCTAssertEqual(grid?[4].opening ?? -1, 0.50, accuracy: 1e-6)
    }

    func testLateCameraStartAndEarlyStopLeaveMissingEdgesUnseenInsteadOfShifting() {
        let start = ContinuousClock.now
        // 10 slots (0.40 s = 6,400 samples), centers at 20, 60, ..., 380 ms.
        // Camera starts late at 180 ms (slot 4) and stops after 260 ms (slot 6).
        let timed: [TimedLipPicture] = [
            TimedLipPicture(capturedAt: start + .milliseconds(180), picture: makePicture(0.4)),
            TimedLipPicture(capturedAt: start + .milliseconds(220), picture: makePicture(0.5)),
            TimedLipPicture(capturedAt: start + .milliseconds(260), picture: makePicture(0.6)),
        ]

        let grid = LipPictureGrid.place(timed, audioStart: start, sampleCount: 6_400)
        XCTAssertEqual(grid?.count, 10)
        for i in 0..<4 {
            XCTAssertEqual(grid?[i].seen, false, "slot \(i) before camera started must be unseen")
        }
        XCTAssertEqual(grid?[4].seen, true)
        XCTAssertEqual(grid?[4].opening ?? -1, 0.4, accuracy: 1e-6)
        XCTAssertEqual(grid?[5].seen, true)
        XCTAssertEqual(grid?[6].seen, true)
        for i in 7..<10 {
            XCTAssertEqual(grid?[i].seen, false, "slot \(i) after last ready picture must be unseen")
        }
    }

    func test30FPSCameraPicksClosestFramePer40msSlotWithoutDrift() {
        let start = ContinuousClock.now
        // 1.0 s = 25 slots; camera delivers 30 frames at 33.333 ms intervals.
        let timed: [TimedLipPicture] = (0..<30).map { idx in
            let ms = Int((Double(idx) * (1000.0 / 30.0)).rounded())
            return TimedLipPicture(capturedAt: start + .milliseconds(ms), picture: makePicture(Float(idx) * 0.01))
        }

        let grid = LipPictureGrid.place(timed, audioStart: start, sampleCount: 16_000)
        XCTAssertEqual(grid?.count, 25)
        XCTAssertTrue(grid?.allSatisfy(\.seen) == true, "every 40 ms slot has a 30 fps frame within 17 ms")
    }
}
