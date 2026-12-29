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

    func testSomebodyBehindThePersonIsNoReasonToThrowTheFilmAway() {
        // All the time, or for one picture: the person is nearer.
        for isThere in [{ (_: Int) in true }, { $0 == 20 }] {
            let taken = film { self.face(next: isThere($0) ? 60 : nil) }
            let read = LipFilm(taken)
            XCTAssertNil(read.problem)
            XCTAssertEqual(read.snapshot, taken)
        }
    }

    func testTwoWhoAreAboutAsNearAreNotReadWhereItLasts() {
        XCTAssertEqual(LipFilm(film { _ in self.face(next: 120) }).problem, .severalFaces)
        XCTAssertEqual(LipFilm(film { self.face(next: $0 < 12 ? 120 : nil) }).problem, .severalFaces)
        XCTAssertEqual(LipFilm(film { self.face(next: $0 < 4 ? 120 : nil) }).problem, .severalFaces)
        // The finder makes a mistake now and then.
        let short = LipFilm(film { self.face(next: $0 < 2 ? 120 : nil) })
        XCTAssertNil(short.problem)
        XCTAssertEqual(short.snapshot.cuts.map(\.faceSeen), (0..<50).map { $0 >= 2 })
        // Another face that nobody measured may be as near.
        XCTAssertEqual(LipFilm(film { _ in Face(faceCount: 2, centerX: 300, centerY: 240, size: 150) }).problem, .severalFaces)
    }

    func testAFaceThatIsTakenForThePersonsIsLeftOut() {
        // The finder loses the person for a moment and has only the poster.
        let read = LipFilm(film { (20..<24).contains($0) ? self.face(520, size: 60) : self.face(next: 60) })
        XCTAssertNil(read.problem)
        XCTAssertEqual(read.snapshot.cuts.map(\.faceSeen), (0..<50).map { !(20..<24).contains($0) })
        XCTAssertTrue(read.snapshot.cuts[21].lip.isEmpty)
    }

    func testSomebodyElsesMouthIsNotReadWhereThePersonIsMostlyLost() {
        // The person looks away and is found in five pictures; the one behind in all the others.
        XCTAssertEqual(LipFilm(film { $0 % 10 == 0 ? self.face() : self.face(520, size: 60) }).problem, .faceJumped)
        XCTAssertEqual(LipFilm(film { $0 % 10 == 0 ? self.face(next: 60) : self.face(520, size: 60) }).problem, .severalFaces)
        // The one beside them is about as large, and found much more often.
        XCTAssertEqual(LipFilm(film { $0 % 10 == 0 ? self.face() : self.face(560, size: 120) }).problem, .faceJumped)
        // Two take turns.
        XCTAssertEqual(LipFilm(film { $0 < 25 ? self.face() : self.face(520) }).problem, .faceJumped)
    }

    func testAPersonMayMoveAndComeBackAfterAGap() {
        let read = LipFilm(film { (10..<20).contains($0) ? nil : self.face(300 + Double($0) * 4, size: 150 + Double($0)) })
        XCTAssertNil(read.problem)
        XCTAssertEqual(read.snapshot.seenCount, 40)
    }

    func testAFilmWithoutAFaceSaysSo() {
        XCTAssertEqual(LipFilm(.empty).problem, .noPictures)
        XCTAssertEqual(LipFilm(film { _ in nil }).problem, .noFace)
        XCTAssertNil(LipFilm(film { _ in self.face(size: 40) }).problem, "small is no reason")
    }

    func testTheReaderGetsEverythingFromTheFirstFaceOn() throws {
        // The camera shows a face 0.2 s before the sound begins.
        let take = LipFilm(film { $0 < 10 ? nil : self.face() })
        let crops = try take.crops(ofSoundFrom: 10.6, lasting: 1.4).get()
        XCTAssertEqual(crops.firstFrameTimestamp, 10.4, accuracy: 1e-6)
        XCTAssertEqual(crops.frameCount, 40)
        XCTAssertEqual(crops.seenFraction, 1)
    }

    func testTheFaceIsNeededForHalfOfWhatWasSaid() {
        func answer(from first: Int) -> LipsReport.Outcome? {
            let read = LipFilm(film { $0 < first ? nil : self.face() }).crops(ofSoundFrom: 10, lasting: 2)
            guard case let .failure(why) = read else { return nil }
            return why
        }
        XCTAssertNil(answer(from: 25))
        XCTAssertEqual(answer(from: 26), .noFace, "what was seen before the sound doesn't make up for it")
        XCTAssertEqual(LipFilm(film { _ in self.face(next: 150) }).crops(ofSoundFrom: 10, lasting: 2), .failure(.severalFaces))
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
