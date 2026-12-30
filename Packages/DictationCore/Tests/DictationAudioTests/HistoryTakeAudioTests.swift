import AVFoundation
import DictationCore
import XCTest
@testable import DictationAudio

/// History must receive a proven-readable whole recording before the original
/// or rebuilt WAV is discarded and the in-memory samples are released.
@MainActor
final class HistoryTakeAudioTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appending(path: "history-take-audio-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// When no writer attached (memory-only capture), recognition succeeds from
    /// RAM. History must still receive a complete WAV rebuilt from the owned
    /// samples instead of the non-existent raw path.
    func testMemoryOnlyTakeRebuildsWholeAudioBeforeHistoryRuns() async throws {
        let samples = makeSpeech(count: 32_000)
        let capture = MemoryOnlySpeechCapture(directory: directory, samples: samples)
        let inserter = StubInserter()
        let overlay = StubOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "wrong path", audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: { _ in ASRResult(text: "Ship it Friday.", audioDuration: 2, processingDuration: 0.05) },
            inserter: inserter,
            overlay: overlay,
            sounds: StubSounds(),
            pipeline: { _ in TextPipeline() }
        )

        var receivedFrames: [AVAudioFramePosition?] = []
        var receivedTexts: [String] = []
        var receivedURLs: [URL] = []
        controller.onTakeFinished = { text, url, _, _, _ in
            receivedTexts.append(text)
            receivedURLs.append(url)
            receivedFrames.append(try? AVAudioFile(forReading: url).length)
            return true
        }
        controller.historyEndsWithApp = { false }

        try await dictate(controller)

        let inserted = await inserter.inserted
        XCTAssertEqual(inserted, ["Ship it Friday."])
        XCTAssertEqual(receivedTexts, ["Ship it Friday."])
        XCTAssertEqual(
            receivedFrames,
            [AVAudioFramePosition(samples.count)],
            "History must receive a complete rebuilt WAV when no writer attached"
        )
        let notices = await overlay.notices
        XCTAssertTrue(notices.isEmpty, "No error notice when rebuild succeeded: \(notices)")
        if let rebuiltURL = receivedURLs.first {
            try await waitUntil { !FileManager.default.fileExists(atPath: rebuiltURL.path) }
        }
    }

    /// When the live writer is still draining after recognition and insertion
    /// finish from RAM, History must wait for the sealed whole WAV rather than
    /// copying a partial or unsealed file, and the original must not be removed
    /// before History confirms it.
    func testDrainingWriterWaitsForWholeSealedAudioBeforeHistoryRuns() async throws {
        let capture = DrainingWriterSpeechCapture(directory: directory, slowWrite: .milliseconds(300))
        let inserter = StubInserter()
        let overlay = StubOverlay()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "wrong path", audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: { _ in ASRResult(text: "Ship it Friday.", audioDuration: 2, processingDuration: 0.05) },
            inserter: inserter,
            overlay: overlay,
            sounds: StubSounds(),
            pipeline: { _ in TextPipeline() }
        )

        var receivedFrames: [AVAudioFramePosition?] = []
        var existedDuringCallback = false
        controller.onTakeFinished = { _, url, _, _, _ in
            existedDuringCallback = FileManager.default.fileExists(atPath: url.path)
            receivedFrames.append(try? AVAudioFile(forReading: url).length)
            return true
        }
        controller.historyEndsWithApp = { false }

        try await dictate(controller)

        XCTAssertTrue(existedDuringCallback)
        XCTAssertEqual(
            receivedFrames,
            [32_001],
            "History must receive the complete sealed WAV from a draining writer"
        )
        let notices = await overlay.notices
        XCTAssertTrue(notices.isEmpty, "Unexpected notices: \(notices)")
        let rawURL = directory.appending(path: "draining-take.wav")
        try await waitUntil { !FileManager.default.fileExists(atPath: rawURL.path) }
    }

    private func makeSpeech(count: Int) -> [Float] {
        (0..<count).map { 0.1 * sin(Float($0) * Float.pi / 32) }
    }

    private func dictate(_ controller: DictationController) async throws {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.stop()
        try await waitUntil { controller.state == .idle }
        try await Task.sleep(for: .milliseconds(50))
    }

    private func waitUntil(_ predicate: @escaping @MainActor () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        while !predicate(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate())
    }
}

private actor MemoryOnlySpeechCapture: AudioCapturing {
    private let url: URL
    private let samples: [Float]
    private var disposition = RecordingDisposition()

    init(directory: URL, samples: [Float]) {
        self.url = directory.appending(path: "take-1700000000-1.wav")
        self.samples = samples
    }

    func startRecording() async throws -> URL { url }

    func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
        self.disposition = disposition
        disposition.register([url])
        return url
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        throw AudioCaptureError.writeFailed("file-only stop is not used")
    }

    func freezeRecording() async throws -> CapturedRecording {
        finalizeMemoryOnlyCapturedRecording(
            url: url,
            frozen: FrozenPCM(samples: samples, totalSamples: samples.count, firstFrameAt: nil),
            sampleRate: 16_000,
            disposition: disposition
        )
    }

    func abortRecording() async {}
}

private actor DrainingWriterSpeechCapture: AudioCapturing {
    private let directory: URL
    private let slowWrite: Duration
    private var disposition = RecordingDisposition()

    init(directory: URL, slowWrite: Duration) {
        self.directory = directory
        self.slowWrite = slowWrite
    }

    func startRecording() async throws -> URL { directory.appending(path: "draining-take.wav") }

    func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
        self.disposition = disposition
        let url = try await startRecording()
        disposition.register([url])
        return url
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        throw AudioCaptureError.writeFailed("file-only stop is not used")
    }

    func freezeRecording() async throws -> CapturedRecording {
        let writes = AtomicCounter()
        let pause = Double(slowWrite.components.seconds) + Double(slowWrite.components.attoseconds) / 1e18
        let writer = WAVWriter(url: directory.appending(path: "draining-take.wav"), dataWriter: { handle, data in
            if writes.next() == 2 { Thread.sleep(forTimeInterval: pause) }
            try handle.write(contentsOf: data)
        })
        try writer.open()
        let disk = RecordingDiskState(writer: writer) { _ in }
        let sink = FrameSink()
        let enqueue = sink.start { await disk.append($0) }
        let attachment = RecordingDiskAttachment {}
        _ = attachment.attach(RecordingDiskPipeline(writer: writer, disk: disk, sink: sink, enqueue: enqueue))
        let pcm = RecordingPCMBuffer(maximumSamples: 5 * 60 * 16_000)
        let room = [Float](repeating: 0.001, count: 16_000)
        for chunk in [room, [0.1] + room] {
            let frame = pcm.beginFrame()!
            _ = attachment.append(chunk, frame: frame, at: .now, to: pcm)
            pcm.endFrame()
        }
        let frozen = await pcm.freeze()
        let pipeline = attachment.takePipeline()!
        return finalizeCapturedRecording(
            url: writer.fileURL,
            writer: writer,
            disk: disk,
            sink: pipeline.sink,
            frozen: frozen,
            sampleRate: 16_000,
            disposition: disposition
        )
    }

    func abortRecording() async {}
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

private actor StubInserter: TextInserting {
    private(set) var inserted: [String] = []
    nonisolated func frontmostApplication() -> TargetApplication? { nil }
    func insert(_ text: String, into application: TargetApplication?) async throws { inserted.append(text) }
    func pressReturn() async throws {}
}

private actor StubOverlay: OverlayPresenting {
    private(set) var notices: [DictationNotice] = []
    func present(_ state: DictationState, elapsed: TimeInterval) async {}
    func presentNotice(_ notice: DictationNotice) async { notices.append(notice) }
    func dismiss() async {}
}

private final class StubSounds: Sounding, @unchecked Sendable {
    func playAttention() async {}
}
