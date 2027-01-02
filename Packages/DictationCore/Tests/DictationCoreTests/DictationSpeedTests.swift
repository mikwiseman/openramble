import XCTest
@testable import DictationCore

/// Speed ​​report: three marks from releasing the key.
@MainActor
final class DictationSpeedTests: XCTestCase {
    /// Inserter with mark script - you can't catch them from the outside.
    private actor MarkingInserter: TextInserting {
        private var marks: InsertionMarks
        private(set) var insertedTexts: [String] = []
        private var error: Error?

        init(marks: InsertionMarks) { self.marks = marks }

        func setError(_ error: Error) { self.error = error }

        func insert(_ text: String, into target: TargetApplication?) async throws {
            _ = try await insertReportingMarks(text, into: target)
        }

        func insertReportingMarks(
            _ text: String,
            into target: TargetApplication?
        ) async throws -> InsertionMarks {
            if let error { throw error }
            insertedTexts.append(text)
            return marks
        }

        func pressReturn() async throws {}
        nonisolated func frontmostApplication() -> TargetApplication? { nil }
    }

    /// Capture with scripted microphone warm-up.
    private actor TimedCapture: AudioCapturing {
        private let latency: Duration?
        private var url: URL?

        init(latency: Duration?) { self.latency = latency }

        func startRecording() async throws -> URL {
            let url = FileManager.default.temporaryDirectory
                .appending(path: "speed-\(UUID().uuidString).wav")
            FileManager.default.createFile(atPath: url.path, contents: Data([0]))
            self.url = url
            return url
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            guard let url else { throw AudioCaptureError.notRecording }
            return (url, 2)
        }

        func abortRecording() async {}
        func startupLatency() async -> Duration? { latency }
    }

    private func settle(_ iterations: Int = 20) async {
        for _ in 0..<iterations {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A clock that produces known moments in turn.
    private final class ScriptedClock: @unchecked Sendable {
        private let origin = ContinuousClock.now
        private var offsets: [Duration]
        private var index = 0
        private let lock = NSLock()

        init(offsets: [Duration]) { self.offsets = offsets }

        func next() -> ContinuousClock.Instant {
            lock.lock()
            defer { lock.unlock() }
            let offset = index < offsets.count ? offsets[index] : offsets.last ?? .zero
            index += 1
            return origin.advanced(by: offset)
        }

        func instant(at offset: Duration) -> ContinuousClock.Instant {
            origin.advanced(by: offset)
        }
    }

    func testSpeedIsMeasuredFromTheKeyRelease() async throws {
        // t0 = 0 ms (release), t1 = 120 ms (engine returned text).
        let clock = ScriptedClock(offsets: [.milliseconds(0), .milliseconds(120)])
        let inserter = MarkingInserter(
            marks: InsertionMarks(
                pasteDispatchedAt: clock.instant(at: .milliseconds(150)),
                clipboardRestoredAt: clock.instant(at: .milliseconds(1150)),
                firstReadAt: clock.instant(at: .milliseconds(168))
            )
        )
        var report: DictationSpeedReport?
        let controller = DictationController(
            capture: TimedCapture(latency: .milliseconds(130)),
            transcribe: { _ in ASRResult(text: "\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} \u{043C}\u{0438}\u{0440}", audioDuration: 2, processingDuration: 0.1) },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            monotonicNow: { clock.next() }
        )
        controller.onSpeed = { report = $0 }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await settle()
        controller.stop()
        await settle()

        let speed = try XCTUnwrap(report)
        XCTAssertEqual(speed.toRecognizedText, .milliseconds(120))
        XCTAssertEqual(speed.toPasteDispatched, .milliseconds(150))
        XCTAssertEqual(speed.toClipboardRestored, .milliseconds(1150))
        XCTAssertEqual(speed.toFirstRead, .milliseconds(168))
        XCTAssertEqual(speed.microphoneStartup, .milliseconds(130))
    }
}

// MARK: - Phase breakdown

/// One "stop → text" number cannot say which stage owned the wait, and the
/// three stages fail for entirely different reasons. These tests pin the
/// attribution, because a diagnosis built on a mislabelled stage is worse
/// than no diagnosis.
@MainActor
final class DictationPhaseBreakdownTests: XCTestCase {
    private func settle() async {
        for _ in 0..<40 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private final class ScriptedClock: @unchecked Sendable {
        private let origin = ContinuousClock.now
        private let offsets: [Duration]
        private var index = 0
        private let lock = NSLock()

        init(offsets: [Duration]) { self.offsets = offsets }

        func next() -> ContinuousClock.Instant {
            lock.lock()
            defer { lock.unlock() }
            let offset = index < offsets.count ? offsets[index] : offsets.last ?? .zero
            index += 1
            return origin.advanced(by: offset)
        }
    }

    /// A cold engine is not a slow engine. The stage that waited for the model
    /// must carry the seconds, and recognition must keep only its own.
    func testPreparationWaitIsAttributedToPreparationNotToRecognition() async throws {
        // stop = 0 ms, capture frozen = 40 ms, model ready = 8040 ms,
        // text returned = 8100 ms.
        let clock = ScriptedClock(offsets: [
            .milliseconds(0), .milliseconds(40), .milliseconds(8040), .milliseconds(8100),
        ])
        var report: DictationSpeedReport?
        let controller = DictationController(
            capture: FakeCapture(),
            transcribe: { _ in
                ASRResult(text: "words", audioDuration: 2, processingDuration: 0.05)
            },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            monotonicNow: { clock.next() },
            prepareForTranscription: {}
        )
        controller.onSpeed = { report = $0 }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await settle()
        controller.stop()
        await settle()

        let phases = try XCTUnwrap(try XCTUnwrap(report).phases)
        XCTAssertEqual(phases.captureFreeze, .milliseconds(40))
        XCTAssertEqual(phases.enginePreparation, .milliseconds(8000))
        XCTAssertEqual(phases.recognition, .milliseconds(60))
        XCTAssertEqual(phases.engineProcessing, .milliseconds(50))
        XCTAssertEqual(phases.audioDuration, .seconds(2))
    }
}

// MARK: - The three microphones

/// The journal is where real takes are looked at later, to see whether three microphones help.
@MainActor
final class DictationSeveralMicrophonesReportTests: XCTestCase {
    private actor Capture: AudioCapturing {
        let isSeveral: Bool
        private let file = URL(fileURLWithPath: "/tmp/speed-several-test.wav")

        init(isSeveral: Bool) { self.isSeveral = isSeveral }

        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 2) }
        func freezeRecording() async throws -> CapturedRecording {
            var recording = CapturedRecording(url: file, duration: 2)
            recording.holdsSeveralMicrophones = isSeveral
            return recording
        }
        func abortRecording() async {}
    }

    func testTheReportSaysWhetherSeveralMicrophonesMadeTheSound() async throws {
        for isSeveral in [true, false] {
            var report: DictationSpeedReport?
            let controller = DictationController(
                capture: Capture(isSeveral: isSeveral),
                transcribe: { _ in ASRResult(text: "words", audioDuration: 2, processingDuration: 0.05) },
                inserter: FakeInserter(),
                overlay: FakeOverlay(),
                sounds: FakeSounds()
            )
            controller.onSpeed = { report = $0 }

            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<2_000 where report == nil {
                if controller.state == .listening { controller.stop() }
                try? await Task.sleep(for: .milliseconds(5))
            }

            XCTAssertEqual(try XCTUnwrap(report?.phases).severalMicrophones, isSeveral)
        }
    }
}

// MARK: - Waiting for the model

/// The panel is the only feedback channel during dictation. A stop-time model
/// load spends its whole length in the transcribing state, so the controller
/// has to say which of the two is happening — but only when the distinction is
/// visible to a person, never as a flicker on the warm path.
@MainActor
final class EnginePreparationWaitTests: XCTestCase {
    private func settle(_ rounds: Int = 60) async {
        for _ in 0..<rounds {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A load that fails still has to take its message back. Leaving "Waking
    /// the model…" on screen would outlive the take that owns it.
    func testAFailedPreparationRetractsItsAnnouncement() async throws {
        struct PreparationFailed: Error {}
        let announcements = Box<[Bool]>([])
        let controller = DictationController(
            capture: FakeCapture(),
            transcribe: { _ in ASRResult(text: "words", audioDuration: 1, processingDuration: 0.1) },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            prepareForTranscription: {
                try await Task.sleep(for: .milliseconds(60))
                throw PreparationFailed()
            },
            enginePreparationNoticeDelay: .milliseconds(10)
        )
        controller.onEnginePreparationWait = { announcements.value.append($0) }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await settle()
        controller.stop()
        await settle()

        XCTAssertEqual(announcements.value.last, false, "the panel never keeps a stale wait")
        XCTAssertEqual(announcements.value.filter { $0 }.count, 1)
    }
}

/// A reference box so a `@Sendable` callback can record what it saw.
private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
