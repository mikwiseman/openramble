import XCTest
@testable import OpenRamble

/// A press on the tile, the control, the Action button, or a word to Siri.
@MainActor
final class PressFromOutsideTests: XCTestCase {
    private func press(_ app: Dictation, at now: ContinuousClock.Instant = .now, ready: Bool = true) async throws {
        try await IntentBridge.press(app, at: now, ready: { ready }) { await app.start() }
    }

    func testAPressStartsAndTheNextOneStops() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let now = ContinuousClock.now
        try await press(app, at: now)
        XCTAssertTrue(app.isRecording)
        try await press(app, at: now + .seconds(3))
        XCTAssertEqual(app.phase, .idle)
        XCTAssertEqual(rig.store.takes.last?.state, .written)
    }

    /// The tile shows nothing until the microphone is open, so people press
    /// it twice. The second press used to throw away what the first began.
    func testAnImpatientSecondPressDoesNotStopWhatTheFirstOneStarted() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let now = ContinuousClock.now
        try await press(app, at: now)
        try await press(app, at: now + .milliseconds(700))
        XCTAssertTrue(app.isRecording)
        await app.finish()
        XCTAssertEqual(rig.store.takes.count, 1)
    }

    func testAPressWhileTheMicrophoneOpensIsTheSamePress() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        var second: (any Error)?
        rig.recorder.duringStart = { [self] in
            do { try await press(app) } catch { second = error }
        }
        try await press(app)
        XCTAssertNil(second, "it is not a failure either, which would open the app")
        XCTAssertTrue(app.isRecording)
        await app.finish()
    }

    /// The control turns to "on" by itself, so its second press says "off".
    func testOffWhileTheMicrophoneOpensIsTheSamePress() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        rig.recorder.duringStart = { await IntentBridge.stop(app) }
        try await press(app)
        XCTAssertTrue(app.isRecording, "it used to end at once, and was thrown away as too short")
        await app.finish()
        XCTAssertEqual(rig.store.takes.count, 1)
    }

    /// The tile has turned into Stop by the time an impatient finger is back.
    func testOffRightAfterTheStartIsTheSamePressAndLaterItStops() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let now = ContinuousClock.now
        try await press(app, at: now)
        await IntentBridge.stop(app, at: now + .milliseconds(700))
        XCTAssertTrue(app.isRecording)
        await IntentBridge.stop(app, at: now + .seconds(3))
        XCTAssertEqual(app.phase, .idle)
        XCTAssertEqual(rig.store.takes.last?.state, .written)
    }

    func testStopEndsAtOnceWhatNoPressFromOutsideBegan() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let now = ContinuousClock.now
        try await press(app, at: now)
        await app.finish()
        await app.start()
        XCTAssertTrue(app.isRecording)
        await IntentBridge.stop(app, at: now + .milliseconds(700))
        XCTAssertEqual(app.phase, .idle)
        XCTAssertEqual(rig.store.takes.count, 2)
    }

    func testAPressThatCannotStartSaysWhy() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        func reason(_ work: () async throws -> Void) async -> IntentFailure? {
            do { try await work() } catch { return error as? IntentFailure }
            return nil
        }
        guard case .modelMissing = await reason({ try await press(app, ready: false) }) else { return XCTFail("no model") }
        rig.recorder.isAllowed = false
        guard case .microphone = await reason({ try await press(app) }) else { return XCTFail("never asked") }
        rig.recorder.isAllowed = true
        rig.recorder.failure = RecordingError.couldNotStart("in a call")
        guard case .failed = await reason({ try await press(app) }) else { return XCTFail("the microphone is taken") }
        XCTAssertEqual(app.phase, .idle)
        XCTAssertTrue(rig.store.takes.isEmpty)
    }
}
