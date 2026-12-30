@testable import DictationCore
import XCTest

/// The film of a line that is read for a lesson of the lips.
final class LipLessonFilmTests: XCTestCase {
    /// Twenty-five pictures a second from 10 s on, each with its own number in it.
    private func film(_ count: Int = 100, isSeen: (Int) -> Bool = { _ in true }) -> LipCutTakeSnapshot {
        let cuts = (0..<count).map { index -> LipCutFrame in
            let time = 10 + Double(index) / 25
            guard isSeen(index) else { return .unseen(at: time) }
            let pixels = [UInt8](repeating: UInt8(index + 1), count: LipCutFrame.pixelsPerCrop)
            return LipCutFrame(
                timestampSeconds: time, lip: pixels, face: pixels, faceSeen: true,
                faceObservation: .init(faceCount: 1, centerX: 300, centerY: 240, size: 150)
            )
        }
        return LipCutTakeSnapshot(
            cameraUID: nil, audioStartTimestamp: 10, audioEndTimestamp: 10 + Double(count) / 25, cuts: cuts
        )
    }

    private func words(_ times: ClosedRange<Double>...) -> [WordTimestamp] {
        times.map { WordTimestamp(text: "word", start: $0.lowerBound, end: $0.upperBound) }
    }

    func testTheLineIsWhereItsWordsAre() throws {
        let read = try XCTUnwrap(LipLessonFilm(film(), lasting: 4, words: words(0.8...1.2, 1.4...2.0, 2.2...3.2)))
        XCTAssertEqual(read.said, 20..<80)
        XCTAssertEqual(read.crops.frameCount, 100)
        XCTAssertEqual(read.crops.lip[20 * LipCutFrame.pixelsPerCrop], 21)
        // The microphone opened half a second after the camera.
        let later = try XCTUnwrap(LipLessonFilm(film(), lasting: 3.5, words: words(0.3...2.7)))
        XCTAssertEqual(later.said.count, 60)
        XCTAssertEqual(later.said.lowerBound, 20)
    }

    func testTheCameraMayComeAMomentAfterTheFirstWord() throws {
        let read = try XCTUnwrap(LipLessonFilm(film { $0 >= 12 }, lasting: 4, words: words(0.4...3.6)))
        // Its pictures begin with the face.
        XCTAssertEqual(read.said, 0..<78)
        XCTAssertNil(LipLessonFilm(film { $0 >= 25 }, lasting: 4, words: words(0.4...3.6)))
    }

    /// The first word came after the last picture.
    func testACameraThatStoppedBeforeTheSoundTeachesNothing() {
        XCTAssertNil(LipLessonFilm(film(), lasting: 4, words: words(4.08...4.2)))
    }

    func testALineTeachesOnlyWhereTheMouthWasSeen() {
        let line = words(0.4...3.6)
        XCTAssertNotNil(LipLessonFilm(film { !(40..<46).contains($0) }, lasting: 4, words: line))
        XCTAssertNil(LipLessonFilm(film { !(40..<55).contains($0) }, lasting: 4, words: line))
        // Whoever looks away before and after the words is seen all along.
        XCTAssertNotNil(LipLessonFilm(film { (10..<90).contains($0) }, lasting: 4, words: line))
        XCTAssertNil(LipLessonFilm(.empty, lasting: 4, words: line))
        XCTAssertNil(LipLessonFilm(film(), lasting: 0, words: []))
    }

    func testWithoutTimesTheWholeSoundCounts() throws {
        XCTAssertEqual(try XCTUnwrap(LipLessonFilm(film(), lasting: 4, words: [])).said, 0..<100)
        // A word that ends after the sound does.
        XCTAssertEqual(try XCTUnwrap(LipLessonFilm(film(), lasting: 4, words: words(0.4...4.5))).said, 10..<100)
    }

    // MARK: - The camera

    private final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [(DictationSessionID, LipCutTakeSnapshot)] = []
        func add(_ session: DictationSessionID, _ film: LipCutTakeSnapshot) { lock.withLock { all.append((session, film)) } }
        var films: [(DictationSessionID, LipCutTakeSnapshot)] { lock.withLock { all } }
    }

    private struct Camera: LipCameraCapturing {
        let film: LipCutTakeSnapshot
        var isThere = true
        var isTheMacsOwn: Bool { true }
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            isThere ? Take(sessionID: session, film: film) : nil
        }
        func cancelAll() {}

        struct Take: LipCameraTake {
            let sessionID: DictationSessionID
            let film: LipCutTakeSnapshot
            var cuts: AsyncStream<LipCutFrame> {
                AsyncStream { out in
                    film.cuts.forEach { out.yield($0) }
                    out.finish()
                }
            }
            func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot { film }
            func cancel() async {}
        }
    }

    func testTheDictationGetsTheSameFilmAndTheLessonACopy() async throws {
        let kept = Kept(), seen = film(5)
        let camera = LipLessonCamera(Camera(film: seen)) { kept.add($0, $1) }
        XCTAssertTrue(camera.isTheMacsOwn)
        let session = DictationSessionID()
        let started = await camera.startCapture(session: session, audioStartTimestamp: 10)
        let take = try XCTUnwrap(started)
        XCTAssertEqual(take.sessionID, session)
        var cuts = 0
        for await _ in take.cuts { cuts += 1 }
        XCTAssertEqual(cuts, 5)
        XCTAssertTrue(kept.films.isEmpty)
        let finished = await take.finish(audioEndTimestamp: 11)
        XCTAssertEqual(finished, seen)
        XCTAssertEqual(kept.films.map(\.0), [session])
        XCTAssertEqual(kept.films.map(\.1), [seen])
    }

    func testACancelledTakeAndACameraThatIsNotThereHandOnNothing() async throws {
        let kept = Kept()
        let started = await LipLessonCamera(Camera(film: film(5))) { kept.add($0, $1) }
            .startCapture(session: DictationSessionID(), audioStartTimestamp: 10)
        await started?.cancel()
        let none = await LipLessonCamera(Camera(film: .empty, isThere: false)) { kept.add($0, $1) }
            .startCapture(session: DictationSessionID(), audioStartTimestamp: 10)
        XCTAssertNil(none)
        XCTAssertTrue(kept.films.isEmpty)
    }

    /// Ramble learns lips by itself only from what is surely the person's.
    func testADictationTeachesOnlyInTheOwnersVoice() {
        func take(
            _ text: String = "Words that went in.", heard: String = "words that went in", seconds: Double? = 4, isWhole: Bool = true,
            leftOut: Bool = false, tookWords: Bool? = nil, unsure: Bool = false, refused: Bool = false, isLate: Bool = false, isOther: Bool = false, held: DraftHoldReason? = nil
        ) -> FinishedTake {
            FinishedTake(
                session: DictationSessionID(), text: text, audio: URL(filePath: "/dev/null"), hasWholeAudio: isWhole, target: nil,
                leftOutByLock: leftOut, lockTookWords: tookWords, lockCouldNotCheck: unsure, voiceWasRefused: refused, microphone: nil,
                words: heard.split(separator: " ").enumerated().map { WordTimestamp(text: String($1), start: Double($0), end: Double($0) + 1) },
                duration: seconds, isLate: isLate, isOtherVoice: isOther, holdReason: held
            )
        }
        XCTAssertTrue(take().mayTeachLips)
        XCTAssertTrue(take(seconds: 12).mayTeachLips)
        XCTAssertTrue(take(leftOut: true, tookWords: false).mayTeachLips, "heard through the person's voice, and nothing was taken out")
        for no in [
            take(" "), take(seconds: nil), take(seconds: 12.1), take(isWhole: false), take(unsure: true),
            take(leftOut: true), take(leftOut: true, tookWords: true), take(tookWords: true),
            take(refused: true), take(isLate: true), take(isOther: true), take(held: .onlyLips),
            // The lips or the second one chose another sentence, or nobody knows what was heard.
            take(heard: "birds sat with him"), take(heard: ""),
        ] { XCTAssertFalse(no.mayTeachLips) }
    }
}
