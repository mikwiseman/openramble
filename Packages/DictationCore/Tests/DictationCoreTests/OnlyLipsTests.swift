@testable import DictationCore
import XCTest

/// Somebody sits before the camera and moves their lips without a sound.
@MainActor
final class OnlyLipsTests: XCTestCase {
    private nonisolated static let guess = "send the blue folder to the printer"

    /// A Mac's microphone in a still room: all zeros, or the evenness of the room.
    private actor Microphone: AudioCapturing {
        private let file = URL.temporaryDirectory.appending(path: "without-a-sound-\(UUID().uuidString).wav")
        private let samples: [Float], seconds: Double
        init(samples: [Float], seconds: Double) { (self.samples, self.seconds) = (samples, seconds) }
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, seconds) }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(url: file, duration: seconds, samples: samples)
        }
        func abortRecording() async {}
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var times = 0
        var count: Int { lock.withLock { times } }
        func add() { lock.withLock { times += 1 } }
    }

    private struct Film: LipCameraCapturing, LipCameraTake, LipPieceJoining, LipAcousticClassifying {
        var sessionID = DictationSessionID()
        var start = 0.0
        /// The first pictures without a face, of a hundred.
        var hidden = 0
        var says = OnlyLipsTests.guess
        var asked = Asked()
        var reading: @Sendable () async -> Void = {}
        var isReady: Bool { true }
        var cuts: AsyncStream<LipCutFrame> { AsyncStream { $0.finish() } }
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            var take = self
            (take.sessionID, take.start) = (session, audioStartTimestamp)
            return take
        }
        func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
            let crop = [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop), first = audioEndTimestamp - 4
            return LipCutTakeSnapshot(
                cameraUID: "one", audioStartTimestamp: first, audioEndTimestamp: audioEndTimestamp,
                cuts: (0..<100).map {
                    let time = first + Double($0) / 25
                    return $0 < hidden ? .unseen(at: time) : .init(timestampSeconds: time, lip: crop, face: crop, faceSeen: true)
                }
            )
        }
        func cancel() async {}
        func cancelAll() {}
        func classify(samples _: [Float], sampleRate _: Int) -> LipReadingPolicy.AcousticCondition { .quiet }
        func joinPiece(_: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { nil }
        func look(_: LipLookRequest) async -> LipReading? {
            asked.add()
            await reading()
            return LipReading(sentence: says) { _ in nil }
        }
    }

    private struct Take {
        var typed: [String] = []
        var finished: [FinishedTake] = []
        var notices: [DictationNotice] = []
        var reports: [LipsReport.Outcome] = []
        var lessons = 0
        var unheard: [Unheard] = []
    }

    private nonisolated static let room: [Float] = (0..<64_000).map { 0.0004 * sin(Float($0) * 1.7) }

    private func dictate(
        _ film: Film, heard: String = "", isLocked: Bool = true, withCamera: Bool = true, samples: [Float] = room, seconds: Double = 4,
        whileWriting: (@MainActor (DictationController) async throws -> Void)? = nil
    ) async throws -> Take {
        let inserter = FakeInserter(), overlay = FakeOverlay()
        let controller = DictationController(
            capture: Microphone(samples: samples, seconds: seconds),
            transcribe: { _ in ASRResult(text: heard, audioDuration: seconds, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: heard, audioDuration: seconds, processingDuration: 0, usedSpeakerConditioning: isLocked)
            },
            inserter: inserter, overlay: overlay, sounds: FakeSounds(),
            disposer: RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 })
        )
        var out = Take()
        controller.onFinishedTake = { out.finished.append($0); return true }
        controller.onNotice = { out.notices.append($0) }
        controller.onLipsReport = { out.reports.append($0.outcome) }
        controller.onTakeFinishedAudio = { _, _, _ in out.lessons += 1 }
        controller.explainSilence = { _, unheard in
            out.unheard.append(unheard)
            return nil
        }
        if withCamera { controller.lipReading = {
            LipReadingSource(
                config: .init(isSwitchOn: true, developerModelPath: "/tmp/lips.gguf", isModelFilePresent: true, isPlatformSupported: true),
                camera: film, joiner: film, acoustics: film
            )
        } }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<1_600 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        let released = ContinuousClock.now
        controller.stop(releasedAt: released, pressedAt: released - .seconds(seconds))
        try await whileWriting?(controller)
        for _ in 0..<1_600 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)
        out.typed = await inserter.insertedTexts
        return out
    }

    func testTheReasonIsNamedOnlyWhereTheCameraSawThemAndNobodyWasLoud() async throws {
        let room = BlankWhisperTests.sound(breath: 0, voice: 0), loudRoom = BlankWhisperTests.sound(breath: 0, voice: 0, room: 0.05)
        for samples in [room, loudRoom] {
            let out = try await dictate(Film(), samples: samples)
            XCTAssertEqual(out.unheard, [.onlyLips])
            XCTAssertEqual(out.notices.map(\.message), ["Too quiet to hear. The recording is in Ramble."])
            XCTAssertEqual(out.finished.map(\.wasTooQuiet), [true])
            XCTAssertEqual(out.finished.map(\.voiceWasRefused), [false])
        }
        let looksAway = try await dictate(Film(hidden: 60), samples: room)
        XCTAssertEqual(looksAway.unheard, [.other])
        let withoutCamera = try await dictate(Film(), withCamera: false, samples: room)
        XCTAssertEqual(withoutCamera.unheard, [.other])
        let colleague = try await dictate(Film(), samples: BlankWhisperTests.sound(breath: 0.01, voice: 0.05))
        XCTAssertEqual(colleague.unheard, [.other])
        XCTAssertEqual(colleague.finished.map(\.voiceWasRefused), [true])
    }
}
