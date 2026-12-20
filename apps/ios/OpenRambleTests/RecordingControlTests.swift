import XCTest
@testable import OpenRamble

@MainActor
final class RecordingControlTests: XCTestCase {
    func testHistoryIsReadableUnlessExplicitlyCovered() async {
        let rig = await Rig()
        defer { rig.clean() }
        XCTAssertFalse(rig.dictation.coverHistoryText)
        rig.dictation.coverHistoryText = true
        XCTAssertTrue(rig.defaults.bool(forKey: Dictation.coverHistoryKey))
    }

    func testCopyLastSkipsAnotherVoice() async {
        let rig = await Rig()
        defer { rig.clean() }
        let mine = Take(duration: 1, text: "Mine", state: .written)
        var other = Take(duration: 2, text: "Other", state: .written)
        other.voiceLockSuppressed = true
        rig.store.insert(mine)
        rig.store.insert(other)
        XCTAssertEqual(rig.store.latestWritten?.id, mine.id)
    }

    func testDeletingVoiceProfileDoesNotSilentlyLearnTheNextSpeaker() async {
        let rig = await Rig()
        defer { rig.clean() }
        rig.dictation.voiceLockEnabled = true
        rig.dictation.resetVoiceLockProfile()
        XCTAssertFalse(rig.dictation.voiceLockEnabled)
        XCTAssertFalse(rig.defaults.bool(forKey: Dictation.voiceLockKey))
    }

    func testAStopDuringMicrophoneStartupIsNotLost() async {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        rig.recorder.duringStart = { await app.finish() }
        await app.start()
        XCTAssertEqual(app.phase, .idle)
        XCTAssertEqual(rig.store.takes.last?.state, .written)
    }

    func testHoldReleaseResumeThenTapStopMakesOneRecording() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        let t = ContinuousClock.now
        await rig.engine.say("First part.")
        await app.recordPress(down: true, at: t)
        let first = try XCTUnwrap(app.recordingID)
        await app.recordPress(down: false, at: t + .seconds(2))
        XCTAssertEqual(app.phase, .idle)
        XCTAssertEqual(app.heldTake?.id, first)
        await rig.engine.say("Second part.")
        await app.recordPress(down: true, at: t + .seconds(3))
        await app.recordPress(down: false, at: t + .milliseconds(3150))
        XCTAssertTrue(app.isRecording)
        XCTAssertEqual(app.continuingID, first)
        let interval = try XCTUnwrap(RunningTime.interval(for: app))
        if case let .recording(since) = app.phase {
            XCTAssertEqual(interval.lowerBound, since, "The resumed timer already includes the first part")
        }
        await app.recordPress(down: true, at: t + .seconds(5))
        await app.recordPress(down: false, at: t + .seconds(6))
        XCTAssertEqual(app.phase, .idle)
        XCTAssertNil(app.heldTake)
        XCTAssertEqual(rig.store.takes.count, 1)
        XCTAssertEqual(rig.store.take(first)?.text, "First part.\n\nSecond part.")
        XCTAssertGreaterThan(rig.store.take(first)?.duration ?? 0, 3.9)
        await app.recordPress(down: true)
        XCTAssertNotEqual(app.recordingID, first)
        await app.cancelPress()
        XCTAssertEqual(app.phase, .idle)
    }
}
