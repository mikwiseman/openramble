import AppKit
import DictationCore
import XCTest

@MainActor
final class AppStateQuitTests: XCTestCase {
    private func until(_ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < end else {
                XCTFail("Waiting for termination")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testIdleQuitClosesAdmissionBeforeReturning() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertTrue(state.isDictationReady)
        let result = state.prepareForTermination(confirmStop: { false }) { _ in XCTFail("Unexpected reply") }
        XCTAssertEqual(result, .terminateNow)
        harness.monitor.onPress?()
        state.startRecording(includingSystemAudio: false)
        XCTAssertEqual(state.dictationState, .idle)
        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertFalse(state.isDictationReady)
    }

    func testCancelledMeetingPromptReopensAdmission() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        state.startRecording(includingSystemAudio: false)
        try await until { state.meetingState == .recording }
        let result = state.prepareForTermination(confirmStop: {
            harness.monitor.onPress?()
            XCTAssertEqual(state.dictationState, .idle)
            return false
        }) { _ in XCTFail("Unexpected reply") }
        XCTAssertEqual(result, .terminateCancel)
        XCTAssertTrue(state.isDictationReady)
        XCTAssertEqual(state.meetingState, .recording)
        state.stopRecording()
        try await until { state.meetingState == .idle }
    }

    func testOneReplyAfterMeetingAndBothDictationsAreFiled() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModelMarker()
        harness.transcription.delay = .milliseconds(250)
        let state = harness.makeState()
        await state.refreshModelState()
        state.startRecording(includingSystemAudio: false)
        try await until { state.meetingState == .recording }
        harness.monitor.onPress?()
        try await until { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await until { await harness.capture.stopCount == 1 }
        harness.monitor.onPress?()
        try await until { await harness.capture.startCount == 2 }
        var replies: [Bool] = []
        let result = state.prepareForTermination(confirmStop: { true }) { allowed in
            XCTAssertEqual(state.meetingState, .idle)
            XCTAssertEqual(state.recordings.count, 1)
            XCTAssertEqual(state.history.count, 2)
            replies.append(allowed)
        }
        XCTAssertEqual(result, .terminateLater)
        harness.monitor.onPress?()
        try await until { !replies.isEmpty }
        XCTAssertEqual(replies, [true])
        let starts = await harness.capture.startCount
        XCTAssertEqual(starts, 2)
    }

    func testTimeoutDeclinesQuitWithoutAbortingAndAllowsAnotherPress() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.holdInsertions()
        harness.monitor.onPress?()
        try await until { state.dictationState == .listening }
        var replies: [Bool] = []
        XCTAssertEqual(state.prepareForTermination(timeout: .milliseconds(30), confirmStop: {
            XCTFail("No meeting"); return false
        }) { replies.append($0) }, .terminateLater)
        try await until { !replies.isEmpty }
        XCTAssertEqual(replies, [false])
        await harness.inserter.releaseInsertions()
        try await until { state.dictationState == .idle }
        XCTAssertEqual(state.history.count, 1)
        harness.monitor.onPress?()
        try await until { state.dictationState == .listening }
        state.cancelCurrentDictation()
        try await until { state.dictationState == .idle }
    }

    /// A file that never ends must not keep Ramble open for good.
    func testWhoeverAsksASecondTimeMayGo() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        await harness.inserter.holdInsertions()
        harness.monitor.onPress?()
        try await until { state.dictationState == .listening }
        var replies: [Bool] = []
        for count in 1...2 {
            XCTAssertEqual(state.prepareForTermination(timeout: .milliseconds(30), confirmStop: { false }) {
                replies.append($0)
            }, .terminateLater)
            try await until { replies.count == count }
        }
        XCTAssertEqual(replies, [false, true])
        await harness.inserter.releaseInsertions()
        try await until { state.dictationState == .idle }
    }

    /// What was said since the first Quit has not been waited for yet.
    func testNextTakeGetsItsOwnFirstQuit() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        for _ in 0..<2 {
            await harness.inserter.holdInsertions()
            harness.monitor.onPress?()
            try await until { state.dictationState == .listening }
            var answer: Bool?
            XCTAssertEqual(state.prepareForTermination(timeout: .milliseconds(30), confirmStop: { true }) {
                answer = $0
            }, .terminateLater)
            try await until { answer != nil }
            XCTAssertEqual(answer, false)
            await harness.inserter.releaseInsertions()
            try await until { state.dictationState == .idle }
        }
    }
}
