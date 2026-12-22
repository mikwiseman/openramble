@testable import DictationAudio
import DictationCore
import Foundation
import LocalASR
import XCTest

/// Speaks a recording to the real engine at the speed it was spoken, once with
/// its words on the capsule and once without, and compares the two.
///
/// The recordings are the files named in `OPENRAMBLE_LIVE_WORDS_CLIPS`, one path
/// a line; without it, one sentence in the system voice. With it the test also
/// prints what the words cost and how long the text takes after the key is up.
@MainActor
final class LiveWordsEndToEndTests: XCTestCase {
    private struct Take {
        var text = ""
        /// From the key going up to the text reaching the other application.
        var wait = Duration.zero
        /// The engine's time for the take, and for looks at it.
        var engine: TimeInterval = 0
        var looks: [TimeInterval] = []
        /// This process's processor time while the person spoke.
        var processor: TimeInterval = 0
        var shown: [String] = []
    }

    func testShownWordsStayAndTheTextDoesNotKnowOfThem() async throws {
        let transcriber = try await requireEndToEndTranscriber()
        let environment = ProcessInfo.processInfo.environment
        let list = environment["OPENRAMBLE_LIVE_WORDS_CLIPS"]
        let clips: [URL] = if let list {
            try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        } else {
            [try await SpeechFixtures.shared.speech(Phrase.declined, voice: .russian)]
        }
        try await transcriber.warmUpInference()
        for (index, clip) in clips.enumerated() {
            let samples = try AudioFileReader().samples(from: clip)
            // Which of the two goes first changes from clip to clip: whatever
            // the first take of a pair finds colder is shared fairly.
            var takes: [Bool: Take] = [:]
            for showing in index.isMultiple(of: 2) ? [false, true] : [true, false] {
                takes[showing] = await dictate(samples, showing: showing, with: transcriber)
            }
            let plain = try XCTUnwrap(takes[false]), shown = try XCTUnwrap(takes[true])
            XCTAssertFalse(plain.text.isEmpty)
            XCTAssertEqual(shown.text, plain.text, "the same words with and without the capsule")
            XCTAssertEqual(plain.shown, [])
            XCTAssertFalse(shown.shown.isEmpty)
            for (before, after) in zip(shown.shown, shown.shown.dropFirst()) {
                XCTAssertTrue(after.hasPrefix(before), "a shown word stays as it is")
            }
            if list != nil {
                let seconds = Double(samples.count) / 16_000
                for (name, take) in [("without", plain), ("with", shown)] {
                    print(
                        "LIVEWORDS", clip.deletingPathExtension().lastPathComponent, String(format: "%.1f", seconds), name,
                        "wait", String(format: "%.1f", take.wait / .milliseconds(1)),
                        "engine", String(format: "%.1f", take.engine * 1000),
                        "looks", take.looks.count, String(format: "%.1f", take.looks.reduce(0, +) * 1000),
                        "processor", String(format: "%.1f", take.processor * 1000)
                    )
                }
            }
        }
    }

    private func dictate(_ samples: [Float], showing: Bool, with transcriber: LocalTranscriber) async -> Take {
        let capture = SpokenCapture(samples: samples), inserter = RecordingInserter(), quietTake = QuietTake()
        let engine = Seconds(), looks = Seconds()
        let controller = DictationController(
            capture: capture,
            transcribe: { try await transcriber.transcribe(fileURL: $0) },
            transcribeSamples: { samples in
                let result = try await transcriber.transcribeTimed(samples: quietTake.raised(samples), speakerConditioning: nil)
                engine.add(result.processingDuration)
                return result
            },
            inserter: inserter, overlay: RecordingOverlay(), sounds: CountingSounds(),
            pipeline: { _ in TextPipeline() },
            hasSpeechAfter: { try await transcriber.hasSpeechAfter(cutSample: $0, in: $1) },
            scoreSpan: { transcriber.scoreSpanSynchronously($0, startMs: $1, endMs: $2) }
        )
        var take = Take()
        if showing {
            controller.liveWordsSource = {
                .init(looks: .init(breath: nil, steady: .seconds(2), shortest: .seconds(1), longest: .seconds(600))) { samples in
                    let result = try await transcriber.transcribeTimed(
                        samples: quietTake.raisedForALook(samples), speakerConditioning: nil, marks: false
                    )
                    looks.add(result.processingDuration)
                    return result
                }
            }
        }
        controller.onLiveWordsChange = { if let text = $0 { take.shown.append(text) } }
        // As the app does while it listens.
        let awake = Task {
            while !Task.isCancelled {
                transcriber.wakeGPUImmediately()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let busy = Self.processorTime()
        await capture.spoken()
        take.processor = Self.processorTime() - busy
        awake.cancel()
        let released = ContinuousClock.now
        controller.stop()
        transcriber.prewarmGPUImmediately()
        for _ in 0..<20_000 where await inserter.insertions.isEmpty { try? await Task.sleep(for: .milliseconds(1)) }
        if let insertion = await inserter.insertions.first {
            take.text = insertion.text
            take.wait = insertion.at - released
        }
        for _ in 0..<2_000 where controller.state != .idle { try? await Task.sleep(for: .milliseconds(1)) }
        take.engine = engine.all.reduce(0, +)
        take.looks = looks.all
        return take
    }

    private static func processorTime() -> TimeInterval {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return [usage.ru_utime, usage.ru_stime].reduce(0) { $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1e6 }
    }
}

private final class Seconds: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [TimeInterval] = []
    var all: [TimeInterval] { lock.withLock { storage } }
    func add(_ seconds: TimeInterval) { lock.withLock { storage.append(seconds) } }
}

/// A microphone that hears a recording at the speed it was spoken, and hands it
/// on the way `MicrophoneCapture` does.
private actor SpokenCapture: AudioCapturing {
    private static let block = 1_600
    private let samples: [Float]
    private var sink: (@Sendable (LiveSegmentEvent) -> Void)?
    private var looks: LiveLooks.Parameters?
    private var attachment: RecordingSegmentAttachment?
    private var speaking: Task<Void, Never>?
    private let file = FileManager.default.temporaryDirectory.appending(path: "live-words-\(UUID().uuidString).wav")

    init(samples: [Float]) { self.samples = samples }

    func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { self.sink = sink }
    func setLiveLooks(_ looks: LiveLooks.Parameters?) { self.looks = looks }

    func startRecording() async throws -> URL {
        let attachment = RecordingSegmentAttachment(looks: looks)
        attachment.setLiveSink(sink)
        self.attachment = attachment
        let samples = samples
        speaking = Task.detached(priority: .userInitiated) {
            let start = ContinuousClock.now
            var at = 0
            while at < samples.count {
                let end = min(at + Self.block, samples.count)
                try? await Task.sleep(until: start + .seconds(Double(end) / 16_000), clock: .continuous)
                attachment.submit(Array(samples[at..<end]))
                at = end
            }
        }
        return file
    }

    /// Waits until the recording is over.
    func spoken() async {
        while speaking == nil { try? await Task.sleep(for: .milliseconds(5)) }
        await speaking?.value
    }

    func freezeRecording() async throws -> CapturedRecording {
        CapturedRecording(
            url: file, duration: Double(samples.count) / 16_000, samples: samples,
            consumedSampleCount: attachment?.drainConsumedSampleCount() ?? 0
        )
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, Double(samples.count) / 16_000) }
    func takeBufferedSamples() async -> [Float]? { samples }
    func abortRecording() async {}
}
