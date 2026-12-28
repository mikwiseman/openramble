import Foundation
import XCTest
@testable import DictationCore

/// The gain of the mouth was counted with every picture that had his face in it, from the first one after he was away.
/// The app let 0.28 s more go by after each lost picture, and left pictures out in 100 of 621 takes with a stranger.
final class ReturningFaceTests: XCTestCase {
    /// One picture every 40 ms, `x` with his face.
    private struct Film: LipCameraCapturing {
        let faces: String
        var place: (@Sendable (Int) -> EyesFaceObservation?) = { _ in nil }
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            Take(sessionID: session, frames: faces.enumerated().map { index, face in
                let at = Double(index) / 25
                guard face == "x" else { return .unseen(at: at, faceObservation: place(index)) }
                return LipCutFrame(
                    timestampSeconds: at,
                    mouth88: [UInt8](repeating: UInt8(index * 5 % 250 + 1), count: LipCutFrame.eyesPixelsPerCrop),
                    faceSeen: true, faceObservation: place(index)
                )
            })
        }
        func cancelAll() {}
    }
    private struct Take: LipCameraTake {
        let sessionID: DictationSessionID
        let frames: [LipCutFrame]
        var cuts: AsyncStream<LipCutFrame> { AsyncStream { $0.finish() } }
        func cancel() async {}
        func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
            .init(cameraUID: nil, audioStartTimestamp: 0, audioEndTimestamp: audioEndTimestamp, cuts: frames)
        }
    }
    private final class Engine: EyesEngineRunning, @unchecked Sendable {
        let dimension = 256
        let fileSHA256: Data? = Data(count: 32)
        private let lock = NSLock()
        private var rows: [UInt8] = []
        func setCapturePictures(_: Bool) {}
        func setCaptureHalfInput(_: Bool) {}
        func begin() -> Bool { lock.withLock { rows = [] }; return true }
        func feed(pixels _: [UInt8], seen: [UInt8], count _: Int) -> Bool { lock.withLock { rows += seen }; return true }
        func finish(maxSteps: Int) -> [Float]? { Array(repeating: 1, count: maxSteps * dimension) }
        func readPictures() -> (pictures: [Float], seen: [UInt8], count: Int)? {
            lock.withLock { (Array(repeating: 1, count: rows.count * dimension), rows, rows.count) }
        }
        func readHalfInput(maxSteps: Int) -> [Float]? { Array(repeating: 2, count: maxSteps * 512) }
    }

    /// The pictures that have a say in the end, as a film is written above.
    private func used(_ film: Film) async -> String? {
        let engine = Engine()
        let take = EyesTakeSource(
            config: .init(isSwitchOn: true, isPlatformSupported: true, modelHasEncoderHints: true,
                          modelHintDimension: 256, eyesModelPath: "/test/mouth.eyes", isEyesModelFilePresent: true,
                          keyUpWaitLimit: .seconds(2)),
            camera: film, makeLiveEngine: { engine }, nowSeconds: { 0 },
            englishHelper: .init(open: { _ in nil }, read: { _, _, _, _, _ in nil })
        ).startTake(session: DictationSessionID())
        take.keyUp(at: Double(film.faces.count) / 25)
        let mouth = await take.englishMouth(final: true)
        take.end()
        return mouth.map { $0.seen.prefix(film.faces.count).map { $0 == 0 ? "." : "x" }.joined() }
    }

    func testEveryPictureWithHisFaceHasASay() async {
        for faces in [
            "..xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",              // the camera finds him a moment after the key
            "xxxxxxxxxx.x.xx.xxxxxxxxxxxxxxxx",              // lost for one picture, several times
            "xxxxxxxxxx..............xxxxxxxx",              // away for half a second
        ] {
            let used = await used(Film(faces: faces))
            XCTAssertEqual(used, faces)
        }
    }

    func testAFaceThatComesBackElsewhereHasToStayFirst() async {
        let him = EyesFaceObservation(faceCount: 1, centerX: 200, centerY: 200, size: 100)
        let other = EyesFaceObservation(faceCount: 1, centerX: 420, centerY: 200, size: 100)
        let faces = "xxxxxxxxxx....xxxxxxxxxxxxxxxxxx"
        let back = await used(Film(faces: faces) { _ in him })
        XCTAssertEqual(back, faces)
        let someone = await used(Film(faces: faces) { $0 < 12 ? him : other })
        XCTAssertEqual(someone, "xxxxxxxxxx...........xxxxxxxxxxx")
    }

    func testTwoFacesStillEndTheTrust() async {
        let him = EyesFaceObservation(faceCount: 1, centerX: 200, centerY: 200, size: 100)
        let two = EyesFaceObservation(faceCount: 2, centerX: 200, centerY: 200, size: 100)
        let seen = await used(Film(faces: "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx") { $0 == 10 ? two : him })
        XCTAssertEqual(seen, "xxxxxxxxxx........xxxxxxxxxxxxxx")
        // Two faces and no mouth among them: the same.
        let unsure = await used(Film(faces: "xxxxxxxxxx.xxxxxxxxxxxxxxxxxxxxx") { $0 == 10 ? two : him })
        XCTAssertEqual(unsure, "xxxxxxxxxx........xxxxxxxxxxxxxx")
    }

    /// While somebody still has to show that he stays, a lost picture starts that over.
    func testWhoHasToStayMustNotBeAwayMeanwhile() {
        var face = EyesSteadyFaceGuard(parameters: .asCounted)
        let him = EyesFaceObservation(faceCount: 1, centerX: 200, centerY: 200, size: 100)
        let two = EyesFaceObservation(faceCount: 2, centerX: 200, centerY: 200, size: 100)
        XCTAssertTrue(face.ingest(timestamp: 0, faceSeen: true, observation: him))
        XCTAssertFalse(face.ingest(timestamp: 0.04, faceSeen: true, observation: two))
        XCTAssertFalse(face.ingest(timestamp: 0.08, faceSeen: true, observation: him))
        XCTAssertFalse(face.ingest(timestamp: 0.12, faceSeen: false, observation: nil))
        for index in 0..<7 {
            XCTAssertFalse(face.ingest(timestamp: 1 + Double(index) * 0.04, faceSeen: true, observation: him))
        }
        XCTAssertTrue(face.ingest(timestamp: 1.28, faceSeen: true, observation: him))

        // A camera that stands still meanwhile proves nothing either.
        XCTAssertFalse(face.ingest(timestamp: 1.32, faceSeen: true, observation: two))
        XCTAssertFalse(face.ingest(timestamp: 1.36, faceSeen: true, observation: him))
        XCTAssertFalse(face.ingest(timestamp: 1.80, faceSeen: true, observation: him))
        XCTAssertFalse(face.ingest(timestamp: 1.96, faceSeen: true, observation: him))
        XCTAssertTrue(face.ingest(timestamp: 2.08, faceSeen: true, observation: him))
    }
}
