import Foundation
import XCTest

@testable import DictationCore

/// A press can be over while macOS still gets the microphone ready. What the room says
/// after that isn't for Ramble.
@MainActor
final class CalledOffTakeTests: XCTestCase {
    /// Each take waits at its gate before its microphone begins, or while it does.
    private final class Microphone: AudioCapturing, @unchecked Sendable {
        private let lock = NSLock()
        private var over: Set<DictationSessionID> = [], begun: [DictationSessionID] = []
        private var gates: [Gate], waits: Bool
        let beginsAtOnce: Bool
        init(gates: [Gate], beginsAtOnce: Bool = false) {
            (self.gates, self.beginsAtOnce, waits) = (gates, beginsAtOnce, false)
        }

        var takesThatBegan: Int { lock.withLock { begun.count } }
        var isWaiting: Bool { lock.withLock { waits } }

        func callOffStart(of session: DictationSessionID) -> Bool {
            lock.withLock {
                guard !begun.contains(session) else { return false }
                over.insert(session)
                return true
            }
        }

        private func begin(_ session: DictationSessionID) throws {
            try lock.withLock {
                guard !over.contains(session) else { throw AudioCaptureError.engineUnavailable("over") }
                begun.append(session)
            }
        }

        func startRecording() async throws -> URL { throw AudioCaptureError.notRecording }
        func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
            if beginsAtOnce { try begin(session) }
            let gate = lock.withLock {
                waits = true
                return gates.isEmpty ? nil : gates.removeFirst()
            }
            await gate?.pass()
            if !beginsAtOnce { try begin(session) }
            if lock.withLock({ through.map { session <= $0 } ?? false }) { throw CancellationError() }
            return URL(fileURLWithPath: "/tmp/called-off.wav")
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (URL(fileURLWithPath: "/tmp/called-off.wav"), 2)
        }

        func abortRecording() async {}
        /// As `RecordingSessionTombstones`: whoever is thrown away takes everybody before with them.
        private var through: DictationSessionID?
        func abortRecording(session: DictationSessionID, expectedURL _: URL?) async {
            lock.withLock { through = max(through ?? session, session) }
        }
        func containRecording(session _: DictationSessionID, expectedURL _: URL?) async {}
    }

    private var notices: [DictationNotice] = []
    private var inserter = ScriptedInserter()

    private func controller(_ microphone: Microphone) -> DictationController {
        inserter = ScriptedInserter()
        notices = []
        let controller = DictationController(
            capture: microphone,
            transcribe: { _ in ASRResult(text: "words", audioDuration: 2, processingDuration: 0.1) },
            inserter: inserter, overlay: CollectingOverlay(), sounds: FakeSounds()
        )
        controller.onNotice = { [weak self] in self?.notices.append($0) }
        return controller
    }

    private func press(_ controller: DictationController) {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
    }

    private func release(_ controller: DictationController, after hold: Duration) {
        let now = ContinuousClock.now
        controller.stop(releasedAt: now, pressedAt: now - hold)
    }

    private func wait(_ message: String, until isDone: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(60)
        while !isDone(), .now < end { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(isDone(), message)
    }

    func testTheMicrophoneNeverBeginsAfterTheKeyIsUp() async {
        for (hold, tells) in [(Duration.milliseconds(120), false), (.milliseconds(700), true)] {
            let gate = Gate(), microphone = Microphone(gates: [gate]), controller = controller(microphone)
            press(controller)
            await wait("macOS is asked") { microphone.isWaiting }
            release(controller, after: hold)
            await wait("over before macOS has answered") { controller.state == .idle }
            await gate.open()
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(microphone.takesThatBegan, 0)
            XCTAssertEqual(notices.map(\.reason), tells ? [.microphoneStartTimedOut] : [], "\(hold)")
            let inserted = await inserter.insertedTexts
            XCTAssertTrue(inserted.isEmpty)

            press(controller)
            await wait("the next press is an ordinary one") { controller.state == .listening }
            controller.cancel()
            await wait("over") { controller.state == .idle }
        }
    }

    func testNorAfterEscOrALockedScreen() async {
        for end in [{ $0.cancel() }, { $0.stopForSessionLock() }] as [@MainActor (DictationController) -> Void] {
            let gate = Gate(), microphone = Microphone(gates: [gate]), controller = controller(microphone)
            press(controller)
            await wait("macOS is asked") { microphone.isWaiting }
            end(controller)
            await wait("over") { controller.state == .idle }
            await gate.open()
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(microphone.takesThatBegan, 0)
        }
    }

    /// Tapped, pressed again and spoken, all while the first microphone still begins.
    func testAPressRightAfterATapIsHeard() async {
        let gate = Gate(), microphone = Microphone(gates: [gate], beginsAtOnce: true), controller = controller(microphone)
        press(controller)
        await wait("the microphone begins") { microphone.isWaiting }
        release(controller, after: .milliseconds(120))
        XCTAssertEqual(controller.state, .preparing)
        press(controller)
        XCTAssertTrue(controller.isNextTakeOpen)
        await gate.open()
        await wait("both have their microphone") { microphone.takesThatBegan == 2 }
        release(controller, after: .seconds(2))
        await wait("written") { controller.state == .idle && !controller.isNextTakeOpen }
        // The microphone of these tests says two seconds of anything, also for the tap.
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 2)
    }

    /// The key of the second take is up before the first one has given the microphone away.
    func testATakeThatWaitsForItsTurnDoesntBeginAfterItsKeyIsUp() async {
        let gate = Gate(), microphone = Microphone(gates: [gate], beginsAtOnce: true), controller = controller(microphone)
        press(controller)
        await wait("the microphone begins") { microphone.isWaiting }
        release(controller, after: .seconds(1))
        press(controller)
        release(controller, after: .milliseconds(120))
        await gate.open()
        await wait("over") { controller.state == .idle && !controller.isNextTakeOpen }
        XCTAssertEqual(microphone.takesThatBegan, 1)
        XCTAssertEqual(notices.filter { $0.reason == .microphoneStartTimedOut }.count, 0)
    }

    /// The keyboard holds a tap's release back, and on a busy Mac gives it with the next press.
    func testAPressInTheSameTurnAsTheLateRelease() async {
        let gate = Gate(), microphone = Microphone(gates: [gate]), controller = controller(microphone)
        press(controller)
        await wait("macOS is asked") { microphone.isWaiting }
        release(controller, after: .milliseconds(120))
        press(controller)
        await gate.open()
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(microphone.takesThatBegan, 1)
        release(controller, after: .seconds(2))
        await wait("written") { controller.state == .idle && !controller.isNextTakeOpen }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        XCTAssertEqual(notices.map(\.reason), [])
    }

    /// Esc takes back the second press, which never had a microphone. The first take stays.
    func testEscOnAWaitingPressLeavesTheTakeBeforeIt() async {
        let gate = Gate(), microphone = Microphone(gates: [gate], beginsAtOnce: true), controller = controller(microphone)
        press(controller)
        await wait("the microphone begins") { microphone.isWaiting }
        release(controller, after: .milliseconds(600))
        press(controller)
        XCTAssertTrue(controller.isNextTakeOpen)
        controller.cancel()
        XCTAssertFalse(controller.isNextTakeOpen)
        try? await Task.sleep(for: .milliseconds(50))
        await gate.open()
        await wait("over") { controller.state == .idle }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        XCTAssertEqual(notices.map(\.message), [])
    }
}
