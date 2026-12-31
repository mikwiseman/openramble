import DictationCore
import XCTest

@MainActor
final class AppStateShortSpeechTests: XCTestCase {
    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for History")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testShortSpeechCanBeRecognizedAgainAndRespectsNever() async throws {
        for retention in [HistoryRetention.forever, .never] {
            let harness = try AppHarness()
            defer { harness.tearDown() }
            try harness.installModelMarker()
            let recognizer = ReadinessControlledRecognizer()
            await recognizer.setFileResult(ASRResult(text: "hello", audioDuration: 0.32, processingDuration: 0))
            harness.recognizer = recognizer
            await harness.capture.setDuration(0.32)
            await harness.capture.setBufferedSamples((0..<5120).map { sin(Float($0)) * 0.005 })
            let state = harness.makeState()
            state.historyRetention = retention
            try await until { state.isEngineReady }
            harness.monitor.onPress?()
            try await until { state.dictationState == .listening }
            // A touched key leaves nothing. A real hold keeps a sound without words.
            try await Task.sleep(for: .milliseconds(1_600))
            harness.monitor.onRelease?()
            try await until { state.dictationState == .idle }
            let entry = try XCTUnwrap(state.history.first)
            XCTAssertTrue(entry.text.isEmpty)
            let file = try XCTUnwrap(state.historyAudioURL(for: entry))
            if retention == .forever {
                state.retranscribeHistoryEntry(entry)
                try await until { !state.isRetranscribing }
                XCTAssertEqual(state.history.first?.id, entry.id)
                XCTAssertEqual(state.history.first?.text, "Hello")
            }
            state.forgetWhatStaysUntilQuit()
            XCTAssertEqual(FileManager.default.fileExists(atPath: file.path), retention == .forever)
        }
    }

    /// Releasing slightly early after speaking drops the short take; the
    /// `.tooShort` notice must still mark `wordsDidNotLand` so the attention
    /// sound plays and onboarding shows the hold-longer hint.
    func testReleasingTooEarlyMarksTooShortNoticeAsWordsDidNotLand() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModelMarker()
        harness.recognizer = ReadinessControlledRecognizer()
        await harness.capture.setDuration(0.30)
        await harness.capture.setBufferedSamples((0..<4_800).map { sin(Float($0)) * 0.1 })
        let state = harness.makeState()
        try await until { state.isEngineReady }

        harness.monitor.onPress?()
        try await until { state.dictationState == .listening }
        try await Task.sleep(for: .milliseconds(300))
        harness.monitor.onRelease?()
        try await until { state.dictationState == .idle }

        XCTAssertEqual(state.lastNotice?.topic, .tooShort)
        XCTAssertEqual(state.lastNotice?.wordsDidNotLand, true)
    }
}
