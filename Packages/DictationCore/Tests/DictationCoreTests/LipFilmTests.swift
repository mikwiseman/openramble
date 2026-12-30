@testable import DictationCore
import XCTest

/// Which pictures of a take the lip reader may have.
final class LipFilmTests: XCTestCase {
    private typealias Face = EyesFaceObservation

    /// Twenty-five pictures a second, `value` in each of them.
    private func film(_ count: Int = 50, every step: Double = 0.04, _ face: (Int) -> Face?) -> LipCutTakeSnapshot {
        let cuts = (0..<count).map { index -> LipCutFrame in
            let time = 10 + Double(index) * step
            guard let face = face(index) else { return .unseen(at: time) }
            let pixels = [UInt8](repeating: UInt8(index + 1), count: LipCutFrame.pixelsPerCrop)
            return LipCutFrame(timestampSeconds: time, lip: pixels, face: pixels, faceSeen: true, faceObservation: face)
        }
        return LipCutTakeSnapshot(
            cameraUID: nil, audioStartTimestamp: 10, audioEndTimestamp: 10 + Double(count) * step, cuts: cuts
        )
    }

    private func face(_ x: Double = 300, size: Double = 150, next: Double? = nil) -> Face {
        Face(faceCount: next == nil ? 1 : 2, centerX: x, centerY: 240, size: size, nextSize: next)
    }

    func testAFaceThatIsTakenForThePersonsIsLeftOut() {
        // The finder loses the person for a moment and has only the poster.
        let read = LipFilm(film { (20..<24).contains($0) ? self.face(520, size: 60) : self.face(next: 60) })
        XCTAssertNil(read.problem)
        XCTAssertEqual(read.snapshot.cuts.map(\.faceSeen), (0..<50).map { !(20..<24).contains($0) })
        XCTAssertTrue(read.snapshot.cuts[21].lip.isEmpty)
    }

    /// The camera takes a moment to open. In a short take that is a large part of it, and no reason to leave the lips out.
    func testATakeMayBeginBeforeTheCameraIsOpen() {
        func isRead(
            _ seconds: Double, opensAfter late: Double, pictures rate: Double = 25, _ sees: @escaping (Double) -> Bool = { _ in true }
        ) -> Bool {
            let all = film(Int((seconds * rate).rounded()), every: 1 / rate) { _ in self.face() }
            let pictures = LipCutTakeSnapshot(
                cameraUID: nil, audioStartTimestamp: 10, audioEndTimestamp: 10 + seconds,
                cuts: all.cuts.compactMap { cut in
                    let time = cut.timestampSeconds - 10
                    return time < late - 1e-6 ? nil : sees(time) ? cut : .unseen(at: cut.timestampSeconds)
                }
            )
            return LipReadingCoordinator.isSeen(in: pictures, lasting: seconds, for: OnlyLips.mostlySeen, fromOpening: true)
        }
        for seconds in [2.0, 2.24, 2.5, 2.81, 3.0] { XCTAssertTrue(isRead(seconds, opensAfter: 0.6), "\(seconds)") }
        // A camera that slept can take two seconds, and one in a dim room gives fewer pictures.
        for seconds in [2.5, 3.0, 4.0, 5.0, 6.0] {
            for late in [0.5, 1.0, 1.5] {
                for rate in [25.0, 24.0, 18.0, 12.0] { XCTAssertTrue(isRead(seconds, opensAfter: late, pictures: rate), "\(seconds) \(late) \(rate)") }
            }
        }
        XCTAssertTrue(isRead(5, opensAfter: 1.7, pictures: 24) { Int($0 * 24) % 100 != 60 }, "one picture without the face")
        XCTAssertTrue(isRead(2, opensAfter: 1))
        XCTAssertFalse(isRead(2, opensAfter: 1.2), "less than a second is hardly ever a sentence")
        XCTAssertFalse(isRead(1.2, opensAfter: 0.7))
        XCTAssertTrue(isRead(9, opensAfter: 5.9))
        XCTAssertFalse(isRead(9, opensAfter: 6.2), "only the end of what was said")
        // The camera was open, and the mouth wasn't there.
        XCTAssertFalse(isRead(2.5, opensAfter: 0) { $0 >= 0.6 })
        XCTAssertFalse(isRead(5, opensAfter: 1.7) { $0 >= 2.5 })
        XCTAssertFalse(isRead(2.5, opensAfter: 0.6) { $0 < 1.8 }, "at the end")
        XCTAssertFalse(isRead(2.5, opensAfter: 0.6) { $0 < 1.2 || $0 >= 1.7 }, "in the middle")
        XCTAssertTrue(isRead(2.5, opensAfter: 0.6) { $0 < 1.2 || $0 >= 1.5 }, "a moment of it")
    }

    /// A dark room: a MacBook's camera then gives 15 pictures a second, or fewer.
    func testASlowCameraIsReadWithoutBlackPictures() throws {
        for step in [1.0 / 15, 1.0 / 10] {
            let crops = try LipFilm(film(30, every: step) { _ in self.face() }).crops(ofSoundFrom: 10, lasting: 1.9).get()
            XCTAssertEqual(crops.seenFraction, 1)
            XCTAssertFalse(crops.lip.contains(0))
        }
    }
}
