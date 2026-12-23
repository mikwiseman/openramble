import AVFoundation
import XCTest
@testable import OpenRamble

/// A call, Siri or an alarm in the middle of a take. The rule is the one of
/// MicrophoneBreakTest.kt.
@MainActor
final class MicrophoneBreakTests: XCTestCase {
    private let began = ContinuousClock.now

    private func step(
        _ away: inout MicrophoneBreak, after seconds: Double, isOnScreen: Bool = true
    ) -> MicrophoneBreak.Step {
        away.step(at: began + .seconds(seconds), isOnScreen: isOnScreen)
    }

    // MARK: - The rule

    func testATakeWaitsForAShortCallAndNotForALongOne() {
        var away = MicrophoneBreak(at: began, wasPaused: false)
        XCTAssertEqual(step(&away, after: 0), .wait)
        XCTAssertEqual(step(&away, after: 30), .wait, "a phone that rings until the mailbox answers")
        XCTAssertEqual(step(&away, after: 44.9), .wait)
        XCTAssertEqual(step(&away, after: 45), .finish)
        XCTAssertTrue((Duration.seconds(30) ... .seconds(60)).contains(MicrophoneBreak.limit))
    }

    func testItGoesOnWhenTheCallIsOverAndAsksAgainWhileTheMicrophoneIsStillTaken() {
        var away = MicrophoneBreak(at: began, wasPaused: false)
        away.isOver = true
        XCTAssertEqual(step(&away, after: 8), .goOn)
        XCTAssertEqual(step(&away, after: 8.05), .wait)
        XCTAssertEqual(step(&away, after: 9), .goOn)
        XCTAssertEqual(step(&away, after: 45), .finish)
    }

    func testAnAppThatSleptThroughALongCallDoesNotListenAgain() {
        var away = MicrophoneBreak(at: began, wasPaused: false)
        away.isOver = true
        XCTAssertEqual(step(&away, after: 600), .finish)
    }

    func testTheWordsAreWrittenWhileIOSStillLetsTheAppRun() {
        var away = MicrophoneBreak(at: began, wasPaused: false)
        XCTAssertEqual(step(&away, after: 19.9, isOnScreen: false), .wait)
        XCTAssertEqual(step(&away, after: 20, isOnScreen: false), .finish)
        XCTAssertLessThan(MicrophoneBreak.limitOffScreen, .seconds(30))
    }

    // MARK: - The take

    private func wait(_ what: String, until isSo: () -> Bool) async throws {
        for _ in 0..<500 where !isSo() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isSo(), what)
    }

    func testADeclinedCallLeavesOneTakeThatGoesOnByItself() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        let app = rig.dictation
        await app.start()
        let take = app.recordingID

        rig.recorder.onBreak?(true)
        XCTAssertTrue(app.isPaused, "it is shown as paused")
        XCTAssertTrue(rig.recorder.isPaused)
        XCTAssertNil(app.notice, "and nothing is said")
        rig.recorder.onBreak?(true)

        rig.recorder.onBreak?(false)
        try await wait("it goes on") { app.isRecording }
        XCTAssertEqual(rig.recorder.wentOn, 1)
        XCTAssertFalse(rig.recorder.isPaused)
        XCTAssertEqual(app.recordingID, take)
        await app.finish()
        XCTAssertEqual(rig.store.takes.count, 1)
        XCTAssertEqual(rig.store.takes.last?.state, .written)
    }

    func testAMicrophoneThatIsStillTakenIsAskedForAgain() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.dictation.start()
        rig.recorder.onBreak?(true)
        rig.recorder.refusals = 1
        rig.recorder.onBreak?(false)
        try await wait("it goes on") { rig.dictation.isRecording }
        XCTAssertEqual(rig.recorder.wentOn, 1)
        rig.dictation.discard()
    }

    func testAnAnsweredCallEndsTheTakeWithEverythingHeardBefore() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.dictation.start()
        rig.recorder.onBreak?(true)
        rig.dictation.waitForMicrophone(at: .now + .seconds(44))
        XCTAssertTrue(rig.dictation.isPaused)

        rig.dictation.waitForMicrophone(at: .now + MicrophoneBreak.limit)
        try await wait("it is written") { rig.store.takes.last?.state == .written }
        XCTAssertEqual(rig.store.takes.last?.duration, rig.recorder.seconds)

        rig.recorder.onBreak?(false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(rig.dictation.isRecording || rig.dictation.isPaused, "it does not listen again after the call")
        XCTAssertEqual(rig.recorder.wentOn, 0)
    }

    func testATakeThatIsOffTheScreenIsWrittenBeforeIOSStopsTheApp() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        rig.dictation.isOnScreen = { false }
        await rig.dictation.start()
        rig.recorder.onBreak?(true)
        rig.dictation.waitForMicrophone(at: .now + .seconds(19))
        XCTAssertTrue(rig.dictation.isPaused)
        rig.dictation.waitForMicrophone(at: .now + MicrophoneBreak.limitOffScreen)
        try await wait("it is written") { rig.store.takes.last?.state == .written }
    }

    func testATakeThePersonPausedStaysPausedAfterTheCall() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.dictation.start()
        rig.dictation.pauseRecording()
        rig.recorder.onBreak?(true)
        rig.recorder.onBreak?(false)
        try await wait("the microphone is back") { rig.recorder.wentOn == 1 }
        XCTAssertTrue(rig.dictation.isPaused)
        rig.dictation.resumeRecording()
        XCTAssertTrue(rig.dictation.isRecording)
        XCTAssertEqual(rig.recorder.wentOn, 1)
        rig.dictation.discard()
    }

    func testContinueDuringACallTakesTheMicrophoneOrSaysWhyNot() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.dictation.start()
        rig.recorder.onBreak?(true)
        rig.recorder.refusals = 1
        rig.dictation.resumeRecording()
        XCTAssertTrue(rig.dictation.isPaused)
        XCTAssertNotNil(rig.dictation.notice)
        rig.dictation.resumeRecording()
        XCTAssertTrue(rig.dictation.isRecording)
        rig.dictation.discard()
        XCTAssertFalse(rig.dictation.isPaused)
    }

    func testStopAndDiscardWorkDuringACall() async throws {
        let rig = await Rig()
        defer { rig.clean() }
        await rig.dictation.start()
        rig.recorder.onBreak?(true)
        await rig.dictation.finish()
        XCTAssertEqual(rig.store.takes.last?.state, .written)

        await rig.dictation.start()
        XCTAssertTrue(rig.dictation.isRecording, "the call before says nothing about this one")
        rig.recorder.onBreak?(true)
        rig.dictation.discard()
        XCTAssertEqual(rig.dictation.notice, .discardUndo)
        rig.recorder.onBreak?(false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(rig.dictation.isRecording)
        XCTAssertEqual(rig.recorder.wentOn, 0)
    }

    // MARK: - What iOS says

    /// The notifications iOS sends, as it documents them. Only a phone that
    /// rings can show when it sends them.
    func testTheRecorderTellsOfABreakAndOfItsEnd() {
        let reason = AVAudioSessionInterruptionReasonKey
        func heard(_ type: AVAudioSession.InterruptionType, _ more: [String: Any] = [:]) -> [Bool] {
            MicrophoneRecorder.breaks(in: [AVAudioSessionInterruptionTypeKey: type.rawValue].merging(more) { $1 })
        }
        XCTAssertEqual(heard(.began), [true])
        XCTAssertEqual(heard(.began, [reason: AVAudioSession.InterruptionReason.default.rawValue]), [true])
        XCTAssertEqual(heard(.ended), [false], "also without the hint to resume")
        XCTAssertEqual(
            heard(.began, [reason: AVAudioSession.InterruptionReason.routeDisconnected.rawValue]), [true, false],
            "headphones that are gone give nothing back, and the phone has a microphone"
        )
        XCTAssertEqual(MicrophoneRecorder.breaks(in: nil), [])
    }
}
