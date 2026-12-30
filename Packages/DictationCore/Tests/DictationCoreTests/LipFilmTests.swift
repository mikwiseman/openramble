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

    /// A dark room: a MacBook's camera then gives 15 pictures a second, or fewer.
    func testASlowCameraIsReadWithoutBlackPictures() throws {
        for step in [1.0 / 15, 1.0 / 10] {
            let crops = try LipFilm(film(30, every: step) { _ in self.face() }).crops(ofSoundFrom: 10, lasting: 1.9).get()
            XCTAssertEqual(crops.seenFraction, 1)
            XCTAssertFalse(crops.lip.contains(0))
        }
    }
}
