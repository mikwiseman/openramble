import Foundation
import XCTest
@testable import DictationCore

final class EnglishEyesPrivacyTests: XCTestCase {
    private struct Camera: LipCameraCapturing {
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            Take(sessionID: session)
        }
        func cancelAll() {}
    }
    private struct Take: LipCameraTake {
        let sessionID: DictationSessionID
        var cuts: AsyncStream<LipCutFrame> { AsyncStream { $0.finish() } }
        func cancel() async {}
        func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
            let frames = (0..<30).map { index in
                LipCutFrame(
                    timestampSeconds: Double(index) / 25, mouth88: [UInt8](
                        repeating: UInt8(index * 5 + 1), count: LipCutFrame.eyesPixelsPerCrop
                    ), faceSeen: true
                )
            }
            return .init(cameraUID: nil, audioStartTimestamp: 0, audioEndTimestamp: audioEndTimestamp, cuts: frames)
        }
    }

    /// Retained deliberately after end, like a host pooling a handle.
    private final class Engine: EyesEngineRunning, @unchecked Sendable {
        let dimension = 256
        let fileSHA256: Data? = Data(count: 32)
        private let lock = NSLock()
        private var rows: [UInt8] = []
        private var pictures = false
        private var half = false
        func setCapturePictures(_ enabled: Bool) { lock.withLock { pictures = enabled } }
        func setCaptureHalfInput(_ enabled: Bool) { lock.withLock { half = enabled } }
        func begin() -> Bool { lock.withLock { rows = [] }; return true }
        func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool {
            lock.withLock { rows += seen }
            return true
        }
        func finish(maxSteps: Int) -> [Float]? { Array(repeating: 1, count: maxSteps * dimension) }
        func readPictures() -> (pictures: [Float], seen: [UInt8], count: Int)? {
            lock.withLock {
                guard pictures else { return nil }
                return (Array(repeating: 1, count: rows.count * dimension), rows, rows.count)
            }
        }
        func readHalfInput(maxSteps: Int) -> [Float]? {
            lock.withLock { half ? Array(repeating: 2, count: maxSteps * 512) : nil }
        }
    }

    private struct Yes: EnglishMouthGuard {
        let border: Float = 0.95
        func score(sound: EncoderTapFrames, mouth: [Float], face: [UInt8]) -> Float? { 1 }
    }

    private final class Live: TakeEncoderHintsProviding {
        let sessionID = DictationSessionID()
        let replaced: Bool
        init(replaced: Bool = false) { self.replaced = replaced }
        func hints(for stretch: TakeHintsStretch) async -> EncoderHints? { nil }
        func englishMouth(final: Bool) async -> EnglishMouth? {
            EnglishMouth(
                session: sessionID, eyesSHA256: Data(count: 32), pictures: Array(repeating: final && replaced ? 3 : 1, count: 50 * 256),
                seen: Array(repeating: 1, count: 50), halfInput: Array(repeating: 1, count: 25 * 512), firstStep: 0
            )
        }
    }

    private let samples = Array(repeating: Float(0.1), count: 32_000)
    private let first = ASRResult(text: "Owner", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)

    private func hearing() -> SecondEarSource {
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = LeadingEnglishSource(voice: { _ in
            .init(mark: [1], lock: (0..<25).flatMap { _ in [0.1, 0.1, 1, 1] })
        }, hearAhead: { _, _ in }) { _, _, _ in "Someone else" }
        return source
    }

    private func recorded(_ live: Live, _ read: @escaping EnglishEyesSource.Read) -> EnglishEyesTake {
        let helper = EnglishEyesSource(open: { _ in Yes() }, read: read)
        let take = EnglishEyesTake(session: live.sessionID, provider: live, source: helper)
        take.track.keep(.init(frames: Array(repeating: 1, count: 25 * 1024), frameCount: 25, dim: 1024),
                        samples: samples, from: 0)
        return take
    }

    func testRewoundCameraRowsInvalidateTheEyesTextButKeepTheAudioComparison() async {
        let live = Live(replaced: true), calls = MeasurementBox<Int>()
        let take = recorded(live) { _, _, _, film, _ in
            calls.set((calls.get() ?? 0) + 1)
            return film.pictures.first == 3 ? "New picture" : "Old picture"
        }
        let early = await live.englishMouth(final: false)
        XCTAssertEqual(early?.pictures.first, 1)
        let final = await take.answer(samples, first: first, by: hearing()) { [samples] in samples }
        XCTAssertEqual(final?.eyes, "New picture")
        let his = await final?.read(.forHim)
        XCTAssertEqual(his, "Someone else")
        XCTAssertEqual(calls.get(), 1)
        take.end()
    }

    func testNoSoundTapCannotStartACameraReadingFromAPause() async {
        let live = Live()
        let helper = EnglishEyesSource(open: { _ in Yes() }) { _, _, _, _, _ in XCTFail("no sound tap"); return nil }
        let take = EnglishEyesTake(session: live.sessionID, provider: live, source: helper)
        let nothing = ASRResult(text: "", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
        let answer = await take.answer(samples, first: nothing, by: hearing()) { [samples] in samples }
        XCTAssertNil(answer)
        XCTAssertTrue(take.reads.isOpen)
        take.end()
    }

    func testEndCancelsTheReaderHoldingTheFilmEvenIfAnotherPieceIsQueued() async throws {
        let started = MeasurementBox<Bool>(), cancelled = MeasurementBox<Bool>()
        let take = recorded(Live()) { _, _, _, _, _ in
            started.set(true)
            do { try await Task.sleep(for: .seconds(8)) }
            catch { cancelled.set(true) }
            return nil
        }
        let writing = TakeWriting(hearing(), samples: samples, early: nil, cleaner: nil, eyes: take)
        writing.look(first)
        for _ in 0..<500 where started.get() != true { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(started.get(), true)
        writing.begin(first)
        writing.cancel()
        take.end()
        for _ in 0..<500 where cancelled.get() != true { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(cancelled.get(), true)
        XCTAssertNil(take.track.sound(for: samples))
    }

    func testFailedCameraReadCannotReplaceTheOrdinaryDoorOrVoteForSilence() async {
        let take = recorded(Live()) { _, _, _, _, _ in nil }
        let failed = await take.answer(samples, first: first, by: hearing()) { [samples] in samples }
        XCTAssertEqual(failed?.choice, .today)
        let text = await failed?.text(lips: "")
        XCTAssertNil(text)
        XCTAssertTrue(take.reads.isOpen)
        take.end()
    }

    func testEndDropsBothCapturesEvenIfTheEngineIsStillAlive() async throws {
        let engine = Engine()
        let source = EyesTakeSource(
            config: .init(isSwitchOn: true, isPlatformSupported: true, modelHasEncoderHints: true,
                          modelHintDimension: 256, eyesModelPath: "/test/mouth.eyes", isEyesModelFilePresent: true,
                          keyUpWaitLimit: .seconds(2)),
            camera: Camera(), makeLiveEngine: { engine }, nowSeconds: { 0 },
            steadyFaceParameters: nil, englishHelper: .init(open: { _ in nil }, read: { _, _, _, _, _ in nil })
        )
        let take = source.startTake(session: DictationSessionID())
        take.keyUp(at: 1.2)
        let first = await take.englishMouth(final: true)
        XCTAssertEqual(first?.seen.count, 30)
        XCTAssertEqual(first?.faceSteps, 15)
        XCTAssertNotNil(engine.readPictures())
        take.end()
        for _ in 0..<100 where engine.readPictures() != nil { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(engine.readPictures() == nil)
        XCTAssertTrue(engine.readHalfInput(maxSteps: 15) == nil)
        let late = await take.englishMouth(final: true)
        XCTAssertNil(late)
    }
}
