import XCTest

@testable import DictationCore

/// A microphone that notes which take had it, and when.
actor QueueCapture: AudioCapturing {
    private(set) var opened: [DictationSessionID] = []
    private(set) var closed: [DictationSessionID] = []
    private(set) var aborted: [DictationSessionID] = []
    private(set) var contained: [DictationSessionID] = []
    /// A real microphone refuses a second owner, unless the first one has given
    /// its take up already and is only on its way out.
    private(set) var owner: DictationSessionID?
    private var ownersTake: RecordingDisposition?
    private var sink: (@Sendable (LiveSegmentEvent) -> Void)?
    /// Samples of the open take that have left in pieces.
    private var cut = 0
    private var refusedStart = 0
    private var startGate: Gate?
    private var wakeGate: Gate?
    private(set) var waitingForWake = false
    private var slowFreeze = Duration.zero
    /// Seconds in the take with this number, the first one being 1.
    private var lengths: [Int: TimeInterval] = [:]
    private var whispers: [Int: ([Float], AimSigns?)] = [:]
    func whisper(
        _ samples: [Float], in number: Int, signs: AimSigns? = AimSigns([0.1, 0, 0, 0, 0.9, 0])?.ofOneMicrophone
    ) {
        whispers[number] = (samples, signs)
    }
    private var variedSound = false
    func varySound() { variedSound = true }

    nonisolated let paused = MeasurementBox<Bool>()
    nonisolated func setPaused(_ value: Bool) -> Bool {
        paused.set(value)
        return true
    }

    func refuseStart(_ number: Int) { refusedStart = number }
    func holdNextStart(until gate: Gate) { startGate = gate }
    func holdNextWake(until gate: Gate) { wakeGate = gate }
    func waitUntilAwake() async -> Bool {
        if let gate = wakeGate {
            wakeGate = nil
            waitingForWake = true
            await gate.pass()
            waitingForWake = false
        }
        return true
    }
    func freezeSlowly(_ time: Duration) { slowFreeze = time }
    private var failsNextFreeze = false
    func failNextFreeze() { failsNextFreeze = true }
    func setLength(_ seconds: TimeInterval, ofTake number: Int) { lengths[number] = seconds }
    func hear(_ event: LiveSegmentEvent) {
        if case let .commit(samples) = event { cut += samples.count }
        sink?(event)
    }

    func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { self.sink = sink }
    func startRecording() async throws -> URL { throw AudioCaptureError.notRecording }
    func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
        guard disposition.state == .active else { throw CancellationError() }
        guard owner == nil || ownersTake?.state != .active else {
            throw AudioCaptureError.engineUnavailable("recording is already in progress")
        }
        opened.append(session)
        if opened.count == refusedStart { throw AudioCaptureError.engineUnavailable("no microphone") }
        (owner, ownersTake) = (session, disposition)
        if let gate = startGate {
            startGate = nil
            await gate.pass()
        }
        return url(opened.count)
    }

    func freezeRecording(session: DictationSessionID, expectedURL: URL) async throws -> CapturedRecording {
        guard owner == session else { throw AudioCaptureError.notRecording }
        if slowFreeze > .zero { try await Task.sleep(for: slowFreeze) }
        guard owner == session else { throw AudioCaptureError.notRecording }
        owner = nil
        if failsNextFreeze {
            failsNextFreeze = false
            throw AudioCaptureError.writeFailed("damaged")
        }
        closed.append(session)
        let number = opened.firstIndex(of: session)! + 1
        if let (whisper, signs) = whispers[number] {
            var recording = CapturedRecording(url: expectedURL, duration: 4, samples: whisper)
            recording.aimSigns = signs
            return recording
        }
        let seconds = lengths[number] ?? 2
        var sound = Array(repeating: Float(number), count: Int(seconds * 16_000))
        if variedSound {
            // The first sample identifies the take. The rest is synthetic voiced sound.
            for i in sound.indices.dropFirst() { sound[i] = 0.2 * sin(Float(i) * 0.063) }
        }
        return CapturedRecording(
            url: expectedURL, duration: seconds,
            samples: sound,
            consumedSampleCount: cut
        )
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) { throw AudioCaptureError.notRecording }
    func abortRecording() async {}
    func abortRecording(session: DictationSessionID, expectedURL: URL?) async {
        aborted.append(session)
        if owner == session { owner = nil }
    }

    func containRecording(session: DictationSessionID, expectedURL: URL?) async {
        contained.append(session)
        if owner == session { owner = nil }
    }

    private func url(_ number: Int) -> URL { URL(fileURLWithPath: "/tmp/openramble-next-take-\(number).wav") }
}

/// Writes nothing before it is let. A take says its number in its samples.
private actor HeldRecognizer {
    private var words: [String]
    private var open: Set<Int> = []
    private var waiting: [Int: [CheckedContinuation<Void, Never>]] = [:]
    /// The takes it was asked about, in this order.
    private(set) var asked: [Int] = []

    init(_ words: [String]) { self.words = words }

    func write(_ samples: [Float]) async throws -> ASRResult {
        let number = Int(samples.first ?? 0)
        asked.append(number)
        if !open.contains(number) {
            await withCheckedContinuation { waiting[number, default: []].append($0) }
        }
        return ASRResult(text: words[number - 1], audioDuration: 2, processingDuration: 0.1)
    }

    func letWrite(_ number: Int) {
        open.insert(number)
        waiting.removeValue(forKey: number)?.forEach { $0.resume() }
    }
}

/// The Mac's way to paste, as far as the key goes: with the key down it waits
/// half a second, and gives up.
private final class QueueInserter: TextInserting, @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var waitingForRelease = false
    private var front = "Letter"
    private var landed: [String] = []
    private var refused: Set<String> = []
    private var isHoldingOn = false
    private var clicked = false
    private var waits = 0

    var pasted: [String] { lock.withLock { landed } }
    var isWaitingForRelease: Bool { lock.withLock { waitingForRelease } }
    func setHeld(_ value: Bool) { lock.withLock { held = value } }
    func setFront(_ app: String) { lock.withLock { front = app } }
    func refuse(_ text: String) { lock.withLock { _ = refused.insert(text) } }
    /// Keep the clipboard after the paste until told to let go.
    func holdOn(_ value: Bool) { lock.withLock { isHoldingOn = value } }
    /// They have just clicked, and the system still says the old window.
    func setClicked(_ value: Bool) { lock.withLock { clicked = value } }
    var isWaitingOutAClick: Bool { lock.withLock { waits > 0 && clicked } }

    func waitOutAClick() async {
        lock.withLock { waits += 1 }
        while lock.withLock({ clicked }) { try? await Task.sleep(for: .milliseconds(2)) }
    }

    func insert(_ text: String, into target: TargetApplication?) async throws {
        defer { lock.withLock { waitingForRelease = false } }
        for turn in 0... {
            if !lock.withLock({ held }) { break }
            lock.withLock { waitingForRelease = true }
            if turn == 50 { throw TextInsertionError.modifiersStillHeld }
            try await Task.sleep(for: .milliseconds(10))
        }
        try Task.checkCancellation()
        if lock.withLock({ refused.contains(text) }) { throw TextInsertionError.targetChanged }
        lock.withLock { landed.append("\(text) > \(target?.localizedName ?? "nowhere")") }
        while lock.withLock({ isHoldingOn }) { try await Task.sleep(for: .milliseconds(2)) }
    }

    func pressReturn() async throws {}
    func frontmostApplication() -> TargetApplication? {
        let app = lock.withLock { front }
        return TargetApplication(bundleIdentifier: app, processIdentifier: 1, localizedName: app)
    }
}

/// The next take is said while the last one is still being written.
@MainActor
final class NextTakeTests: XCTestCase {
    private var capture: QueueCapture!
    private var recognizer: HeldRecognizer!
    private var inserter: QueueInserter!
    private var overlay: FakeOverlay!
    private var sounds: FakeSounds!
    private var notices: [DictationNotice] = []

    private func makeController(
        _ words: [String] = ["First.", "Second.", "Third."],
        captureFreezeDeadline: Duration = .seconds(10),
        preparingStopDeadline: Duration = .milliseconds(500),
        microphoneStartDeadline: Duration = .seconds(5),
        now: @escaping @Sendable () -> Date = { Date() },
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) -> DictationController {
        capture = QueueCapture()
        recognizer = HeldRecognizer(words)
        inserter = QueueInserter()
        overlay = FakeOverlay()
        sounds = FakeSounds()
        notices = []
        let recognizer = recognizer!
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { try await recognizer.write($0) },
            inserter: inserter,
            overlay: overlay,
            sounds: sounds,
            now: now,
            monotonicNow: monotonicNow,
            captureFreezeDeadline: captureFreezeDeadline,
            preparingStopDeadline: preparingStopDeadline,
            microphoneStartDeadline: microphoneStartDeadline,
            recoveryForegroundGrace: .seconds(20)
        )
        controller.onNotice = { [weak self] in self?.notices.append($0) }
        return controller
    }

    private func press(_ controller: DictationController, in app: String = "Letter") {
        inserter.setHeld(true)
        inserter.setFront(app)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
    }

    private func release(_ controller: DictationController) {
        inserter.setHeld(false)
        controller.stop()
    }

    private func until(
        _ what: String, file: StaticString = #filePath, line: UInt = #line,
        _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("waited in vain for \(what)", file: file, line: line)
        throw CancellationError()
    }

    /// The first take is said, and the recognizer sits over it.
    private func sayTheFirst(_ controller: DictationController) async throws {
        press(controller)
        try await until("the microphone") { controller.state == .listening }
        release(controller)
        try await until("the recognizer") { await recognizer.asked == [1] }
        XCTAssertEqual(controller.state, .transcribing)
    }

    // MARK: - Nothing is lost

    /// Release a second key before the first reader returns a blank.
    private func queueBehindWhisper(
        tap: Bool, cancelNext: Bool = false, configure: (DictationController) -> Void
    ) async throws -> DictationController {
        let capture = QueueCapture(), first = Gate()
        inserter = QueueInserter()
        let whisper = BlankWhisperTests.sound(breath: 0.01, voice: 0)
        await capture.whisper(whisper, in: 1)
        if tap { await capture.setLength(0.08, ofTake: 2) }
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { samples in
                if samples == whisper {
                    await first.pass()
                    return ASRResult(text: "", audioDuration: 4, processingDuration: 0, usedSpeakerConditioning: true)
                }
                return ASRResult(text: "Second.", audioDuration: 2, processingDuration: 0)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recoveryForegroundGrace: .seconds(20)
        )
        controller.readWithoutVoiceLock = { samples, besidePeople in
            XCTAssertEqual(samples, whisper)
            XCTAssertFalse(besidePeople)
            return "Meet me at nine."
        }
        configure(controller)
        press(controller)
        try await until("listening") { controller.state == .listening }
        release(controller)
        try await until("first reader") { await first.isWaitedAt }
        press(controller, in: "Chat")
        try await until("next microphone") { await capture.opened.count == 2 }
        inserter.setHeld(false)
        let up = ContinuousClock.now
        controller.stop(releasedAt: up, pressedAt: up - (tap ? .milliseconds(80) : .seconds(2)))
        try await until("second release") { await capture.closed.count == 2 }
        if cancelNext { controller.cancel() }
        await first.open()
        return controller
    }

    func testAQueuedTakeKeepsTheWhisperAndChecksWhoseItIs() async throws {
        let cases: [(Bool, Float?, Bool)] = [
            (true, nil, false), (false, nil, false), (false, 0.1, false), (false, 0.7, false), (false, 0.1, true)
        ]
        for (tap, likeness, cancelNext) in cases {
            var kept: [FinishedTake] = []
            let controller = try await queueBehindWhisper(tap: tap, cancelNext: cancelNext) { controller in
                controller.onFinishedTake = { kept.append($0); return true }
                controller.onUnsureWordsWritten = { _, _ in XCTFail("Undo belongs to the new take now") }
                if let likeness {
                    controller.whisperVoice = { _ in
                        let step = WhisperMode.Step(spokenLong: 0.05, whisperedLong: likeness, loudness: 1, isVoiced: true)
                        return LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: Array(repeating: step, count: 50))
                    }
                }
            }
            try await until("both endings") { controller.state == .idle && !controller.isTakeWaiting }
            let other = likeness == 0.1
            XCTAssertEqual(kept.first?.text, "Meet me at nine.")
            XCTAssertEqual(kept.first?.holdReason, other ? .unverifiedWhisper : nil)
            let expected = other ? [] : ["Meet me at nine. > Letter"]
            XCTAssertEqual(inserter.pasted, expected + (tap || cancelNext ? [] : ["Second. > Chat"]))
        }
    }

    /// Neither a late reader nor a late voice comparison can put words in after Escape or timeout.
    func testEscapeAndTheDeadlineStillEndAQueuedWhisperReading() async throws {
        for checkVoice in [false, true] {
            for escape in [true, false] {
                let gate = Gate()
                let controller = try await queueBehindWhisper(tap: !checkVoice) { controller in
                    if checkVoice {
                        controller.whisperVoice = { _ in await gate.pass(); return nil }
                    } else {
                        controller.readWithoutVoiceLock = { _, _ in await gate.pass(); return "Late words." }
                    }
                }
                try await until("whisper check") {
                    if controller.state == .idle { return true }
                    return await gate.isWaitedAt
                }
                let waiting = await gate.isWaitedAt
                XCTAssertTrue(waiting)
                if escape {
                    controller.cancel() // second take
                    controller.cancel() // whisper
                }
                let limit = ContinuousClock.now + (escape ? .seconds(1) : DictationController.whisperPatience + .seconds(1))
                while controller.state != .idle, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertEqual(controller.state, .idle)
                await gate.open()
                XCTAssertEqual(inserter.pasted, checkVoice && !escape ? ["Second. > Chat"] : [])
            }
        }
    }

    func testScreenLockKeepsBothTakesWaitingButTheNextOneLands() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        press(controller, in: "Chat")
        try await until("the second microphone") { await capture.opened.count == 2 }

        controller.stopForSessionLock()
        try await until("both microphones to close") { await capture.closed.count == 2 }

        // Back at the keyboard before either take has its words.
        press(controller, in: "Notes")
        try await until("the third microphone") { await capture.opened.count == 3 }
        release(controller)
        for number in 1...3 { await recognizer.letWrite(number) }
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(notices.compactMap(\.recoverableText), ["First.", "Second."])
        XCTAssertEqual(notices.compactMap(\.insertionFailure), [.pasteNotRead, .pasteNotRead])
        XCTAssertEqual(inserter.pasted, ["Third. > Notes"])
    }

    func testScreenLockWhilePasteWaitsForAModifierKeepsTheWords() async throws {
        let controller = makeController()
        await recognizer.letWrite(1)
        press(controller)
        try await until("the microphone") { controller.state == .listening }
        controller.stop()
        try await until("the paste to wait for the modifier") { inserter.isWaitingForRelease }

        // A press that has no microphone yet must not open it behind the lock.
        press(controller)
        XCTAssertTrue(controller.isNextTakeOpen)
        controller.stopForSessionLock()
        XCTAssertFalse(controller.isTakeWaiting)
        inserter.setHeld(false)
        try await until("the words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, [])
        XCTAssertEqual(controller.pendingRecovery?.text, "First.")
        XCTAssertEqual(notices.first?.insertionFailure, .pasteNotRead)
    }

    func testTheNextTakeIsHeardAtOnceAndBothLandInOrderAndInTheirOwnWindows() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)

        press(controller, in: "Chat")
        try await until("the second microphone") { await capture.opened.count == 2 }
        XCTAssertEqual(controller.state, .transcribing, "the first one is still written")
        XCTAssertTrue(controller.isNextTakeOpen)
        release(controller)
        // The key is up, so nobody is recorded any more, whatever the first does.
        try await until("the microphone to close") { await capture.closed.count == 2 }
        XCTAssertFalse(controller.isNextTakeOpen)
        XCTAssertEqual(inserter.pasted, [])

        // A third one waits behind the second.
        press(controller, in: "Notes")
        try await until("the third microphone") { await capture.opened.count == 3 }
        release(controller)

        await recognizer.letWrite(3)
        await recognizer.letWrite(2)
        await recognizer.letWrite(1)
        try await until("all words") { inserter.pasted.count == 3 && controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Chat", "Third. > Notes"])
        let asked = await recognizer.asked
        XCTAssertEqual(asked, [1, 2, 3])
        XCTAssertEqual(notices, [])
        XCTAssertNil(controller.pendingRecovery)
    }

    /// A reply never needs the front application's modifier keys to be up.
    func testQuestionReplyDoesNotWaitForAnUnrelatedHold() async throws {
        let controller = makeController()
        let reply = ReadyLatch<String>()
        var asker = TargetApplication(bundleIdentifier: nil, processIdentifier: 7, localizedName: "Question")
        asker.takesWords = { reply.resolve($0) }
        controller.begin(handsFree: true, isEnabled: true, isModelReady: true, destination: { asker })
        try await until("the microphone") { controller.state == .listening }
        controller.stopHandsFree()
        try await until("the recognizer") { await recognizer.asked == [1] }
        press(controller, in: "Chat")
        try await until("the next microphone") { await capture.opened.count == 2 }
        await recognizer.letWrite(1)
        let first = await reply.wait(upTo: .seconds(5))
        XCTAssertEqual(first, "First.", "the second key is still down")
        release(controller)
        await recognizer.letWrite(2)
        try await until("the second dictation") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["Second. > Chat"])
    }

    /// "Ramble, only me." and at once the sentence itself.
    func testATakeThatWasForRambleLetsTheNextOneGoOn() async throws {
        let controller = makeController(["Ramble, only me.", "Second."])
        var done = 0
        controller.isForRamble = { text, _ in
            guard let what = SpokenSwitch.asked(in: text) else { return nil }
            return ForRamble(
                what: what, isByThePerson: { _ in true }, carryOut: { true }, whenOver: { done += 1 }, whenNotSure: {}
            )
        }
        try await sayTheFirst(controller)
        press(controller, in: "Chat")
        try await until("the second microphone") { await capture.opened.count == 2 }
        await recognizer.letWrite(1)
        // Nothing has to be pasted, so nobody waits for the key.
        try await until("the first to be done") { done == 1 }
        XCTAssertEqual(controller.state, .listening)
        release(controller)
        await recognizer.letWrite(2)
        try await until("the second words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["Second. > Chat"])
        XCTAssertEqual(notices, [])
        XCTAssertEqual(done, 1)
    }

    /// "Only me" is turned on while the first take still goes into its window. The second is said
    /// already, and what was read ahead of it was read for everybody, so it is read again.
    func testWhatWasReadAheadOfAFinishedTakeGoesToo() async throws {
        for turns in [false, true] {
            let controller = makeController()
            inserter.holdOn(true)
            try await sayTheFirst(controller)
            press(controller, in: "Chat")
            try await until("the second microphone") { await capture.opened.count == 2 }
            await capture.hear(.startSpeculative(samples: Array(repeating: 2, count: 32_000), baseOffset: 0))
            await recognizer.letWrite(1)
            await recognizer.letWrite(2)
            try await until("the second, read ahead") { await recognizer.asked.contains(2) }
            release(controller)
            try await until("the microphone to close") { await capture.closed.count == 2 }
            try await until("the first words") { inserter.pasted.count == 1 }
            XCTAssertEqual(controller.state, .inserting)
            if turns { controller.audienceChanged() }
            inserter.holdOn(false)
            try await until("the second words") { controller.state == .idle }
            XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Chat"])
            let asked = await recognizer.asked
            XCTAssertEqual(asked.count { $0 == 2 }, turns ? 2 : 1)
        }
    }

    /// The first one has the microphone until its last word is in memory.
    func testTheNextTakeOpensTheMicrophoneTheMomentTheLastOneLetsGo() async throws {
        let controller = makeController()
        await recognizer.letWrite(1)
        await recognizer.letWrite(2)
        await capture.freezeSlowly(.milliseconds(60))
        press(controller)
        try await until("the microphone") { controller.state == .listening }
        release(controller)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        release(controller)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Letter"])
    }

    /// The key is down for the second take when the first has its words. A held
    /// key would turn the paste into another shortcut, so the words wait for
    /// the release, however long that takes, and land before the second.
    func testWordsWaitForTheKeyOfTheNextTakeToComeUp() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        press(controller, in: "Chat")
        try await until("the second microphone") { await capture.opened.count == 2 }
        await recognizer.letWrite(1)
        await recognizer.letWrite(2)

        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(inserter.pasted, [])
        XCTAssertEqual(controller.state, .transcribing)
        XCTAssertEqual(notices, [])

        release(controller)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Chat"])
        XCTAssertEqual(notices, [])
    }

    /// The first words are ready just as the person clicks into another window
    /// and goes on there. Until the system knows that window they are not
    /// pasted, so the press finds them waiting, and both land.
    func testAClickAndTheKeyJustBeforeThePasteLoseNothing() async throws {
        let controller = makeController()
        inserter.setClicked(true)
        await recognizer.letWrite(1)
        await recognizer.letWrite(2)
        press(controller)
        try await until("the microphone") { controller.state == .listening }
        release(controller)
        try await until("the wait") { inserter.isWaitingOutAClick }

        press(controller, in: "Chat")
        try await until("the second microphone") { await capture.opened.count == 2 }
        inserter.setClicked(false)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(inserter.pasted, [], "the key is still down")
        XCTAssertEqual(notices, [])

        release(controller)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Chat"])
        XCTAssertEqual(notices, [])
    }

    /// The words are in place, and the paste still holds on to the clipboard.
    /// The microphone does not wait for that either.
    func testTheNextTakeIsHeardWhileAPasteFinishes() async throws {
        let controller = makeController()
        inserter.holdOn(true)
        await recognizer.letWrite(1)
        await recognizer.letWrite(2)
        press(controller)
        try await until("the microphone") { controller.state == .listening }
        release(controller)
        try await until("the first words") { inserter.pasted.count == 1 }
        XCTAssertEqual(controller.state, .inserting)

        press(controller, in: "Chat")
        try await until("the second microphone") { await capture.opened.count == 2 }
        XCTAssertEqual(controller.state, .inserting)
        release(controller)
        try await until("the microphone to close") { await capture.closed.count == 2 }
        inserter.holdOn(false)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Chat"])
        XCTAssertEqual(notices, [])
    }

    func testAQuickReleaseDuringPasteDoesNotShowPreparingAgain() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        inserter.holdOn(true)
        defer { inserter.holdOn(false) }
        await recognizer.letWrite(1)
        try await until("first paste") { !inserter.pasted.isEmpty }
        try await until("progress hidden") { await overlay.presentedStates.last == .inserting }
        let count = await overlay.presentedStates.count
        await capture.setLength(0.08, ofTake: 2)
        press(controller)
        release(controller)
        try await until("delayed microphone check") { await capture.closed.count == 2 }
        inserter.holdOn(false)
        try await until("both endings") { controller.state == .idle }
        try await until("the window closing") { await overlay.dismissCount > 0 }
        let shown = await overlay.presentedStates.dropFirst(count)
        XCTAssertFalse(shown.contains(.preparing))
        XCTAssertEqual(inserter.pasted, ["First. > Letter"])
    }

    /// A press at the end of a paste is promoted before the check for an unread paste runs.
    func testTheNextMicrophoneStillShowsItsStartWhenThePasteEndsAtOnce() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        try await until("the first stop") { await overlay.presentedStates.last == .transcribing }
        let gate = Gate()
        await capture.holdNextStart(until: gate)
        controller.amendTakeNotice = { [weak controller] notice in
            guard let controller else { return notice }
            controller.amendTakeNotice = nil
            XCTAssertEqual(controller.state, .inserting)
            controller.begin(handsFree: true, isEnabled: true, isModelReady: true)
            return notice
        }
        await recognizer.letWrite(1)
        try await until("the second microphone to start opening") { await capture.opened.count == 2 }
        // The real startup watchdog bounds the wait even if the panel never comes.
        try await until("the panel or the end of startup") {
            if controller.state != .preparing { return true }
            return await overlay.presentedStates.last == .preparing
        }
        let shown = await overlay.presentedStates.last
        await gate.open()
        XCTAssertEqual(shown, .preparing)
        guard controller.state != .idle else { return }
        try await until("listening") { controller.state == .listening }
        controller.cancel()
        try await until("cancelled") { controller.state == .idle }
    }

    /// The key goes down in the moment before the paste. A held key stops the
    /// paste, and those words wait. What the person says is a take all the same.
    func testAPressThatStopsThePasteIsStillATake() async throws {
        let controller = makeController()
        await recognizer.letWrite(1)
        await recognizer.letWrite(2)
        press(controller)
        try await until("the microphone") { controller.state == .listening }
        controller.stop()
        try await until("the paste") { controller.state == .inserting }
        press(controller)
        try await until("the second to be the one that runs") { controller.state == .listening }
        XCTAssertEqual(notices.map(\.recoverableText), ["First."])
        release(controller)
        try await until("the second words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["Second. > Letter"])
        XCTAssertEqual(controller.pendingRecovery?.text, "First.")
    }

    /// The second take waits longer than a stop may take. Its own time begins
    /// when it is its turn.
    func testWaitingForTheTakeBeforeIsNoTimeout() async throws {
        let controller = makeController(captureFreezeDeadline: .milliseconds(150))
        try await sayTheFirst(controller)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        release(controller)
        try await Task.sleep(for: .milliseconds(400))
        await recognizer.letWrite(1)
        await recognizer.letWrite(2)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Letter"])
        XCTAssertEqual(notices, [])
    }

    /// What the second take is recognized in while it is said waits until the
    /// first has its words: a person waits for those, and the recognizer can
    /// only be asked how its last words sounded.
    func testTheRecognizerFinishesTheFirstTakeBeforeItHearsTheNext() async throws {
        let controller = makeController()
        var handedOver = 0
        controller.onTakeReachesRecognizer = { handedOver += 1 }
        try await sayTheFirst(controller)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        await capture.hear(.startSpeculative(samples: [2, 2], baseOffset: 0))
        await capture.hear(.commit(Array(repeating: 2, count: 32_000)))
        try await Task.sleep(for: .milliseconds(50))
        var asked = await recognizer.asked
        XCTAssertEqual(asked, [1])
        XCTAssertEqual(handedOver, 0)

        // While the key is still down: the words of the first wait for it, and
        // the recognizer does not.
        await recognizer.letWrite(2)
        await recognizer.letWrite(1)
        try await until("the second to be recognized") { await recognizer.asked.count > 1 }
        asked = await recognizer.asked
        XCTAssertEqual(Set(asked.dropFirst()), [2])
        XCTAssertEqual(handedOver, 1)
        XCTAssertEqual(controller.state, .transcribing)
        release(controller)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(handedOver, 1)
        XCTAssertEqual(inserter.pasted.count, 2)
    }

    /// The words of the second take so far are its own: Escape can save them, and
    /// whoever follows the running take gets them once its turn comes.
    func testTheWordsOfTheNextTakeSoFarAreNotLost() async throws {
        let controller = makeController()
        var previews: [String] = []
        controller.onLivePreviewChange = { if let text = $0 { previews.append(text) } }
        try await sayTheFirst(controller)
        press(controller, in: "Chat")
        try await until("the second microphone") { await capture.opened.count == 2 }
        await capture.hear(.commit(Array(repeating: 2, count: 32_000)))
        XCTAssertNil(controller.waitingTakeDraft)

        await recognizer.letWrite(2)
        await recognizer.letWrite(1)
        try await until("the words of the second") { controller.waitingTakeDraft != nil }
        XCTAssertEqual(controller.waitingTakeDraft?.partialTranscript, "Second.")
        XCTAssertEqual(controller.waitingTakeDraft?.targetBundleIdentifier, "Chat")
        XCTAssertEqual(previews, [], "the first one is still the running take")
        release(controller)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(previews, ["Second."])
        XCTAssertNil(controller.waitingTakeDraft)
    }

    // MARK: - Taking the second one back

    func testEscapeTakesBackTheTakeThatWasSaidLast() async throws {
        for isOver in [false, true] {
            let controller = makeController()
            try await sayTheFirst(controller)
            press(controller)
            try await until("the second microphone") { await capture.opened.count == 2 }
            if isOver {
                release(controller)
                try await until("the microphone to close") { await capture.closed.count == 2 }
            }
            XCTAssertTrue(controller.isTakeWaiting)
            controller.cancel()
            inserter.setHeld(false)
            XCTAssertFalse(controller.isTakeWaiting)
            XCTAssertEqual(controller.state, .transcribing, "the first one goes on")
            // Once or twice: a microphone that answers after the Escape is
            // closed again, in case the first closing came too early for it.
            try await until("the second to be thrown away") { await !capture.aborted.isEmpty }
            let (opened, aborted, owner) = await (capture.opened, capture.aborted, capture.owner)
            XCTAssertEqual(Set(aborted), [opened[1]])
            XCTAssertNil(owner, "the microphone is off")

            await recognizer.letWrite(1)
            try await until("the first words") { controller.state == .idle }
            XCTAssertEqual(inserter.pasted, ["First. > Letter"])
            XCTAssertEqual(notices, [])
            let asked = await recognizer.asked
            XCTAssertEqual(asked, [1])
        }
    }

    /// The microphone opens slowly, and Escape comes first. Its late answer
    /// closes it once more, so that it can't stay on with nobody to stop it.
    func testAMicrophoneThatAnswersAfterTheEscapeIsClosedAgain() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        let gate = Gate()
        await capture.holdNextStart(until: gate)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        controller.cancel()
        inserter.setHeld(false)
        try await until("the second to be thrown away") { await capture.aborted.count == 1 }

        await gate.open()
        try await until("the late microphone to close") { await capture.aborted.count == 2 }
        let (opened, aborted, owner) = await (capture.opened, capture.aborted, capture.owner)
        XCTAssertEqual(aborted, [opened[1], opened[1]])
        XCTAssertNil(owner, "the microphone is off")

        await recognizer.letWrite(1)
        try await until("the first words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter"])
        XCTAssertEqual(notices, [])
    }

    /// A second Escape is about the one before.
    func testTheNextEscapeTakesBackTheFirst() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        press(controller)
        controller.cancel()
        controller.cancel()
        inserter.setHeld(false)
        try await until("the end") { controller.state == .idle }
        await recognizer.letWrite(1)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(inserter.pasted, [])
    }

    /// Right ⌘ and Return, "send" in a chat, right after a dictation: that is no
    /// take, and must not delete the words that are on their way.
    func testAShortcutDropsOnlyTheTakeItsKeyBegan() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        XCTAssertFalse(controller.dropNextTake(), "nothing of this press to drop")
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        XCTAssertTrue(controller.dropNextTake())
        inserter.setHeld(false)
        await recognizer.letWrite(1)
        try await until("the first words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter"])

        // One whose key is up is a take like any other.
        try await sayAgain(controller)
    }

    private func sayAgain(_ controller: DictationController) async throws {
        press(controller)
        try await until("the microphone") { controller.state == .listening }
        release(controller)
        press(controller)
        release(controller)
        XCTAssertTrue(controller.isTakeWaiting)
        XCTAssertFalse(controller.dropNextTake())
        XCTAssertTrue(controller.isTakeWaiting)
        controller.cancel()
        controller.cancel()
    }

    /// A tap is a change of mind, also here, and also when it had to wait
    /// longer than a dead microphone is given.
    func testATapWhileTheLastTakeIsWrittenSaysNothing() async throws {
        let clock = SteppedDate()
        let controller = makeController(now: { clock.now })
        try await sayTheFirst(controller)
        await capture.setLength(0.1, ofTake: 2)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        clock.advance(0.2)
        release(controller)
        clock.advance(10)
        await recognizer.letWrite(1)
        try await until("the first words") { controller.state == .idle }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(inserter.pasted, ["First. > Letter"])
        XCTAssertEqual(notices, [])
        XCTAssertEqual(controller.state, .idle)
    }

    /// The start reply can arrive on either side of handover. A delayed reply
    /// can still carry a whole word, even though the key is already up.
    func testLateStartUsesTheCapturedAudioThenTheHoldOfTheSecondTake() async throws {
        let cases: [(held: TimeInterval, audio: TimeInterval, warns: Bool)] = [
            (2, 0, true), (0.35, 0, false), (1.499, 0.1, false),
            (1.5, 0.349, true), (1.5, 0.35, false),
        ]
        for afterHandover in [false, true] {
            for (held, audio, warns) in cases {
                let clock = SteppedDate()
                let controller = makeController(now: { clock.now }, monotonicNow: { clock.instant })
                let gate = Gate()
                try await sayTheFirst(controller)
                await capture.holdNextStart(until: gate)
                await capture.setLength(audio, ofTake: 2)
                press(controller, in: "Chat")
                try await until("the second start") { await capture.opened.count == 2 }
                clock.advance(held)
                release(controller)
                clock.advance(0.05)
                if afterHandover {
                    await recognizer.letWrite(1)
                    try await until("the second take to run") { controller.followedAnotherTake }
                }
                await gate.open()
                try await until("both microphones to close") { await capture.closed.count == 2 }
                clock.advance(10)
                await recognizer.letWrite(2)
                await recognizer.letWrite(1)
                try await until("both takes to finish") { controller.state == .idle }

                let scenario = "hold \(held), audio \(audio), after handover \(afterHandover)"
                XCTAssertEqual(notices.map(\.reason), warns ? [.silentInput] : [], scenario)
                let expected = audio == 0.35 ? ["First. > Letter", "Second. > Chat"] : ["First. > Letter"]
                XCTAssertEqual(inserter.pasted, expected, scenario)
                if warns { try await until("the warning") { await sounds.attentionPlays == 1 } }
                let plays = await sounds.attentionPlays
                XCTAssertEqual(plays, warns ? 1 : 0, scenario)
            }
        }
    }

    func testAShortCaptureAtTheEndOfALongHoldDoesNotLoseTheNextTake() async throws {
        let clock = SteppedDate()
        let controller = makeController(monotonicNow: { clock.instant })
        try await sayTheFirst(controller)
        let gate = Gate()
        await capture.holdNextStart(until: gate)
        await capture.setLength(0.1, ofTake: 2)
        press(controller, in: "Chat")
        try await until("the second start") { await overlay.presentedStates.last == .preparing }
        clock.advance(1.9)
        await gate.open()
        try await until("the second microphone to wake") { await overlay.presentedStates.last == .listening }
        clock.advance(0.1)
        release(controller)
        try await until("the second microphone to close") { await capture.closed.count == 2 }

        press(controller, in: "Notes")
        try await until("the third microphone") { await capture.opened.count == 3 }
        await recognizer.letWrite(1)
        await recognizer.letWrite(3)
        XCTAssertTrue(inserter.pasted.isEmpty)
        release(controller)
        try await until("the last words") { controller.state == .idle }
        XCTAssertEqual(notices.map(\.reason), [.silentInput])
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Third. > Notes"])
    }

    func testQueuedWakeSurvivesHandsFreeHandoverAndEndsOnce() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        var hearing: [Bool] = []
        controller.onMicrophoneAwake = { hearing.append(true) }
        controller.onMicrophoneStopped = { hearing.append(false) }
        press(controller)
        try await until("the queued microphone to hear") { hearing == [true] }
        inserter.setHeld(false)
        controller.promoteToHandsFree()
        await recognizer.letWrite(1)
        try await until("handover") { controller.state == .listening }
        XCTAssertEqual(hearing, [true])
        controller.stopHandsFree()
        XCTAssertEqual(hearing, [true, false])
        await recognizer.letWrite(2)
        try await until("both takes") { controller.state == .idle }
        XCTAssertEqual(hearing, [true, false])
    }

    func testCancelClearsAnAwakeMicrophoneBeforeCleanup() async throws {
        for queued in [false, true] {
            let controller = makeController()
            if queued { try await sayTheFirst(controller) }
            var hearing: [Bool] = []
            controller.onMicrophoneAwake = { hearing.append(true) }
            controller.onMicrophoneStopped = { hearing.append(false) }
            press(controller)
            try await until("the microphone to hear") { hearing == [true] }
            controller.cancel()
            XCTAssertEqual(hearing, [true, false])
            inserter.setHeld(false)
            await recognizer.letWrite(1)
            try await until("cleanup") { controller.state == .idle }
            XCTAssertEqual(hearing, [true, false])
        }
    }

    func testALateWakeAndLossCannotChangeWhoIsListening() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        var hearing: [Bool] = []
        controller.onMicrophoneAwake = { hearing.append(true) }
        controller.onMicrophoneStopped = { hearing.append(false) }
        let gate = Gate()
        await capture.holdNextWake(until: gate)
        press(controller)
        try await until("the second microphone to wait") { await capture.waitingForWake }
        controller.cancel()
        XCTAssertTrue(hearing.isEmpty)
        try await until("the second microphone to close") { await capture.aborted.count == 1 }

        press(controller)
        try await until("the third microphone to hear") { hearing == [true] }
        let opened = await capture.opened
        await gate.open()
        try await until("the late wake") { !(await capture.waitingForWake) }
        controller.interrupt(session: opened[1], reason: "Earlier failure")
        XCTAssertEqual(hearing, [true])
        controller.preserveActiveRecording(session: opened[2], reason: "Disconnected")
        XCTAssertEqual(hearing, [true, false])
        inserter.setHeld(false)
        await recognizer.letWrite(1)
        try await until("the end") { controller.state == .idle }
        XCTAssertEqual(hearing, [true, false])
    }

    // MARK: - Hands-free

    func testSpacePausesTheOpenMicrophoneWhileThePreviousTakeIsWritten() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        var awake = false
        controller.onMicrophoneAwake = { awake = true }
        controller.begin(handsFree: true, isEnabled: true, isModelReady: true)
        XCTAssertFalse(controller.setPaused(true), "still opening")
        try await until("the second microphone") { awake }
        XCTAssertEqual(controller.state, .transcribing)
        XCTAssertTrue(controller.setPaused(true))
        XCTAssertEqual(capture.paused.get(), true)

        await recognizer.letWrite(1)
        try await until("handover") { controller.state == .listening }
        XCTAssertEqual(capture.paused.get(), true)
        XCTAssertTrue(controller.setPaused(false))
        XCTAssertEqual(capture.paused.get(), false)
        controller.stopHandsFree()
        XCTAssertFalse(controller.setPaused(true))
        await recognizer.letWrite(2)
        try await until("both takes") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Letter"])
    }

    func testADoubleTapWhileTheLastTakeIsWrittenListensHandsFree() async throws {
        let controller = makeController()
        var isHandsFree: [Bool] = []
        controller.onHandsFreeChange = { isHandsFree.append($0) }
        try await sayTheFirst(controller)
        press(controller)
        // The monitor keeps the release of a tap back, and the second tap
        // stands in for it.
        inserter.setHeld(false)
        controller.promoteToHandsFree()
        XCTAssertTrue(controller.isHandsFreeActive)
        controller.stop()
        XCTAssertTrue(controller.isNextTakeOpen, "a release means nothing to it")

        await recognizer.letWrite(1)
        try await until("the first words") { inserter.pasted.count == 1 }
        try await until("the second to be the one that runs") { controller.state == .listening }
        XCTAssertTrue(controller.isHandsFreeActive)
        controller.stopHandsFree()
        await recognizer.letWrite(2)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Letter"])
        XCTAssertFalse(controller.isHandsFreeActive)
        XCTAssertEqual(isHandsFree, [true, false], "Handover did not start a new recording")
    }

    func testHandsFreeStaysOnWhileTwoEarlierTakesAreWritten() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        release(controller)
        try await until("the second microphone to close") { await capture.closed.count == 2 }

        press(controller)
        inserter.setHeld(false)
        controller.promoteToHandsFree()
        try await until("the third microphone") { await capture.opened.count == 3 }
        await recognizer.letWrite(1)
        try await until("the second take") { await recognizer.asked == [1, 2] }
        XCTAssertTrue(controller.isHandsFreeActive)
        controller.stopHandsFree()
        try await until("the third microphone to close") { await capture.closed.count == 3 }
        await recognizer.letWrite(2)
        await recognizer.letWrite(3)
        try await until("all three takes") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted.count, 3)
    }

    func testAHandsFreeTakeEndsWhileTheLastOneIsWritten() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        press(controller)
        inserter.setHeld(false)
        controller.promoteToHandsFree()
        try await until("the second microphone") { await capture.opened.count == 2 }
        controller.stopHandsFree()
        XCTAssertFalse(controller.isHandsFreeActive, "the next press is a new take")
        try await until("the microphone to close") { await capture.closed.count == 2 }
        await recognizer.letWrite(1)
        await recognizer.letWrite(2)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted.count, 2)
    }

    // MARK: - When something goes wrong

    /// The first words cannot land. That is said, and the second take is none
    /// of its business.
    func testAFailedPasteOfTheFirstLeavesTheSecondAlone() async throws {
        let controller = makeController()
        inserter.refuse("First.")
        try await sayTheFirst(controller)
        press(controller, in: "Chat")
        try await until("the second microphone") { await capture.opened.count == 2 }
        release(controller)
        await recognizer.letWrite(1)
        try await until("the notice") { !notices.isEmpty }
        XCTAssertEqual(notices.first?.recoverableText, "First.")
        await recognizer.letWrite(2)
        try await until("the second words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["Second. > Chat"])
        XCTAssertEqual(controller.pendingRecovery?.text, "First.")
        XCTAssertEqual(notices.count, 1)
        let shown = await overlay.notices
        XCTAssertEqual(shown.count, 1, "the block belongs to the second take, and says it all the same")
        let plays = await sounds.attentionPlays
        XCTAssertEqual(plays, 1)
    }

    /// The accidental tap must not keep back what became of the first take. If that ends while the key is
    /// down again, the window says it afterwards.
    func testAnEndingIsShownAfterTheNextTakeWasDropped() async throws {
        for endsUnderTheKey in [false, true] {
            let controller = makeController(["", "Second."])
            try await sayTheFirst(controller)
            press(controller)
            try await until("the second microphone") { await capture.opened.count == 2 }
            if endsUnderTheKey {
                await recognizer.letWrite(1)
                try await until("the second one to listen") { controller.state == .listening }
                controller.cancel()
            } else {
                controller.dropNextTake()
                await recognizer.letWrite(1)
            }
            inserter.setHeld(false)
            try await until("the notice") { controller.state == .idle && !notices.isEmpty }
            try await until("the block to show it") { await overlay.notices.count == 1 }
            let shown = await overlay.notices
            XCTAssertEqual(shown.map(\.isOfEarlierTake), [endsUnderTheKey])
            XCTAssertEqual(shown.map(\.topic.outlastsTheNextTake), [true])
        }
    }

    /// The reader cannot hand over until a held key comes up. A stalled start
    /// must end that wait itself, also if the reader is still busy at release.
    func testAStalledQueuedStartCannotHoldTheFirstPaste() async throws {
        for released in [false, true] {
            let gate = Gate()
            let controller = makeController(
                preparingStopDeadline: .milliseconds(100),
                microphoneStartDeadline: released ? .seconds(5) : .milliseconds(150)
            )
            try await sayTheFirst(controller)
            await capture.holdNextStart(until: gate)
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            try await until("second start") { await gate.isWaitedAt }
            let second = try XCTUnwrap(controller.lastAdmission)
            if released {
                controller.stop(releasedAt: .now, pressedAt: .now - .seconds(1))
            } else {
                await recognizer.letWrite(1)
            }
            let limit = ContinuousClock.now + .seconds(1)
            while controller.isTakeWaiting, ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(2))
            }
            let stalled = controller.isTakeWaiting
            await gate.open()
            guard !stalled else {
                controller.cancel()
                await recognizer.letWrite(1)
                return XCTFail("the second microphone never timed out")
            }
            try await until("containment") { await capture.contained.contains(second) }
            if released { await recognizer.letWrite(1) }
            try await until("the first paste") { controller.state == .idle }
            XCTAssertEqual(inserter.pasted, ["First. > Letter"])
            XCTAssertEqual(notices.map(\.reason), [.microphoneStartTimedOut])
            XCTAssertTrue(controller.hasTakesLeftForRecovery)
        }
    }

    /// The second microphone does not open: the person hears of it while they
    /// hold the key, and the first take lands.
    func testAMicrophoneThatDoesNotOpenIsSaidAtOnce() async throws {
        let controller = makeController()
        await capture.refuseStart(2)
        try await sayTheFirst(controller)
        press(controller)
        try await until("the notice") { !notices.isEmpty }
        XCTAssertFalse(controller.isTakeWaiting)
        XCTAssertEqual(controller.state, .transcribing)
        // The first recognizer is still busy. VoiceOver must already be free to say why the second microphone failed.
        try await until("the block to report the failure") { await !overlay.notices.isEmpty }
        let last = await overlay.presentedStates.last
        XCTAssertEqual(last, .transcribing)
        release(controller)
        await recognizer.letWrite(1)
        try await until("the first words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter"])
        XCTAssertEqual(notices.count, 1)
    }

    func testTheQueuedClockFreezesWhenTheMicrophoneDisappears() async throws {
        let clock = SteppedDate()
        let controller = makeController(now: { clock.now })
        try await sayTheFirst(controller)
        try await until("the first stop") { await overlay.presentedStates.last == .transcribing }
        press(controller)
        try await until("the listening panel") { await overlay.presentedStates.last == .listening }
        clock.advance(14)
        inserter.setHeld(false)
        let second = await capture.opened[1]
        controller.preserveActiveRecording(session: second, reason: "Disconnected")
        clock.advance(2)
        try await until("the stopped panel") { await overlay.presentedStates.last == .transcribing }
        let frozen = await overlay.lastElapsed
        XCTAssertEqual(frozen, 14)

        await recognizer.letWrite(1)
        try await until("the interruption") { controller.state == .idle && !notices.isEmpty }
        XCTAssertEqual(notices.map(\.reason), [.recordingInterrupted])
        XCTAssertEqual(inserter.pasted, ["First. > Letter"])
    }

    /// The microphone goes away during the second take: what it heard until
    /// then is kept for another try, as in any take.
    func testAMicrophoneThatGoesAwayDuringTheNextTakeIsSaid() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        inserter.setHeld(false)
        let second = await capture.opened[1]
        controller.preserveActiveRecording(session: second, reason: "It is gone.")
        XCTAssertFalse(controller.isNextTakeOpen)
        await recognizer.letWrite(1)
        try await until("the notice") { controller.state == .idle && !notices.isEmpty }
        XCTAssertEqual(inserter.pasted, ["First. > Letter"])
        XCTAssertTrue(notices[0].message.hasPrefix("It is gone."))
        let owner = await capture.owner
        XCTAssertNil(owner)
    }

    /// What the second one heard is damaged. Its microphone is free all the same, so the third
    /// isn't spoken into nothing.
    func testADamagedTakeLetsGoOfTheMicrophoneToo() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        await capture.failNextFreeze()
        let second = await capture.opened[1]
        controller.preserveActiveRecording(session: second, reason: "It is gone.")
        press(controller)
        try await until("the third microphone, before the first is written") { await capture.opened.count == 3 }
        release(controller)
        inserter.setHeld(false)
        for number in 1...3 { await recognizer.letWrite(number) }
        try await until("the end") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Third. > Letter"])
    }

    /// The second take loses its microphone, or its file can't be written any
    /// more. The third is heard all the same, and the loss is said in its turn.
    func testATakeThatWasCutOffLetsGoOfTheMicrophoneAtOnce() async throws {
        for isFileLost in [false, true] {
            let controller = makeController()
            try await sayTheFirst(controller)
            press(controller, in: "Chat")
            try await until("the second microphone") { await capture.opened.count == 2 }
            let second = await capture.opened[1]
            if isFileLost {
                controller.interrupt(session: second, reason: "It is gone.")
            } else {
                controller.preserveActiveRecording(session: second, reason: "It is gone.")
            }
            try await until("the second microphone to close") { await capture.owner == nil }
            let (closed, contained) = await (capture.closed, capture.contained)
            XCTAssertEqual(isFileLost ? contained : Array(closed.dropFirst()), [second])
            release(controller)

            press(controller, in: "Notes")
            try await until("the third microphone") { await capture.opened.count == 3 }
            release(controller)
            try await until("the third microphone to close") { await capture.owner == nil }
            XCTAssertEqual(controller.state, .transcribing, "the first one is still written")
            XCTAssertEqual(notices, [])

            await recognizer.letWrite(3)
            await recognizer.letWrite(1)
            try await until("the end") { controller.state == .idle }
            XCTAssertEqual(inserter.pasted, ["First. > Letter", "Third. > Notes"])
            XCTAssertEqual(notices.map(\.reason), [isFileLost ? .captureInterrupted : .recordingInterrupted])
            XCTAssertTrue(notices.allSatisfy { $0.message.hasPrefix("It is gone.") })
        }
    }

    /// The bounded memory of the microphone is full: the take ends as if the
    /// key came up.
    func testTheMemoryLimitEndsTheNextTakeAndNotTheRunningOne() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        let second = await capture.opened[1]
        inserter.setHeld(false)
        XCTAssertTrue(controller.stopAtCaptureMemoryLimit(session: second))
        XCTAssertFalse(controller.stopAtCaptureMemoryLimit(session: second))
        await recognizer.letWrite(1)
        await recognizer.letWrite(2)
        try await until("all words") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted.count, 2)
    }

    func testOnlyTheTakeCutOffBySleepOrAFullBufferSaysItStoppedEarly() async throws {
        for sleep in [true, false] {
            let controller = makeController()
            var amended: [NoticeTopic?] = []
            controller.amendTakeNotice = { amended.append($0?.topic); return $0 }
            if !sleep { inserter.refuse("First.") }
            try await sayTheFirst(controller)
            let first = try XCTUnwrap(controller.currentSessionID)
            press(controller)
            try await until("next microphone") { await capture.opened.count == 2 }
            let second = try XCTUnwrap(controller.lastAdmission)
            let notice = DictationNotice(kind: .warning, topic: .stoppedEarly, message: "Cut off.")
            XCTAssertFalse(controller.stopEarly(session: first, saying: notice))
            XCTAssertTrue(controller.stopEarly(session: sleep ? nil : second, saying: notice))
            XCTAssertFalse(controller.stopEarly(session: second, saying: notice))
            inserter.setHeld(false)
            await recognizer.letWrite(1)
            await recognizer.letWrite(2)
            try await until("both endings") { controller.state == .idle }
            try await until("window finished") { await overlay.dismissCount > 0 }
            XCTAssertEqual(amended, [sleep ? nil : .notPasted, .stoppedEarly])
            let shown = await overlay.notices
            XCTAssertEqual(shown.filter { $0.topic == .stoppedEarly }.map(\.isOfEarlierTake), [false])
        }
    }

    /// Without a model or with dictation off a press is nothing, as ever.
    func testAPressThatMayNotDictateOpensNothing() async throws {
        let controller = makeController()
        try await sayTheFirst(controller)
        controller.begin(handsFree: false, isEnabled: false, isModelReady: true)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: false)
        XCTAssertFalse(controller.isTakeWaiting)
        await recognizer.letWrite(1)
        try await until("the first words") { controller.state == .idle }
        let opened = await capture.opened
        XCTAssertEqual(opened.count, 1)
    }

    /// Whoever watches the controller sees two takes, one after the other, each
    /// with the window its key went down in.
    func testObserversSeeTwoOrdinaryTakes() async throws {
        let controller = makeController()
        var states: [DictationState] = []
        var follows: [Bool] = []
        var targets: [String?] = []
        controller.onStateChange = { state in
            states.append(state)
            guard state == .preparing else { return }
            follows.append(controller.followedAnotherTake)
            targets.append(controller.takeTarget?.localizedName)
        }
        try await sayTheFirst(controller)
        press(controller, in: "Chat")
        try await until("the second microphone") { await capture.opened.count == 2 }
        release(controller)
        inserter.setFront("Reading")
        await recognizer.letWrite(1)
        await recognizer.letWrite(2)
        try await until("all words") { controller.state == .idle && inserter.pasted.count == 2 }
        let one: [DictationState] = [.preparing, .listening, .transcribing, .inserting, .idle]
        XCTAssertEqual(states, one + one)
        XCTAssertEqual(follows, [false, true])
        XCTAssertEqual(targets, ["Letter", "Chat"])
    }
}

/// A person who presses, talks, taps twice, sends a shortcut and hits Escape at
/// any moment of the takes before.
@MainActor
final class NextTakeStormTests: XCTestCase {
    func testEveryTakeThatWasSaidLandsInOrderAndInItsWindow() async throws {
        for seed in 0..<60 {
            var random = StormGenerator(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 1)
            let capture = QueueCapture()
            await capture.freezeSlowly(.milliseconds(Int(random.next() % 3)))
            let inserter = QueueInserter()
            let writing = Duration.milliseconds(Int(random.next() % 12))
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { _ in
                    try await Task.sleep(for: writing)
                    return ASRResult(text: "Said.", audioDuration: 2, processingDuration: 0.1)
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                recoveryForegroundGrace: .seconds(20)
            )
            var notices: [String] = []
            controller.onNotice = { notices.append($0.message) }

            /// The windows of the takes that were said and not taken back.
            var said: [String] = []
            var isDown = false
            var isHandsFree = false
            func takeBack() {
                let isRunning = [.preparing, .listening, .transcribing].contains(controller.state)
                if controller.isTakeWaiting || isRunning { said.removeLast() }
                controller.cancel()
                inserter.setHeld(false)
                (isDown, isHandsFree) = (false, false)
            }
            for step in 0..<12 {
                switch (isDown, isHandsFree, random.next() % 8) {
                case (false, false, _):
                    // Escape is also hit when nobody speaks.
                    if random.next() % 6 == 0 { takeBack(); break }
                    let window = "Window \(step)"
                    inserter.setFront(window)
                    inserter.setHeld(true)
                    let isNew = !controller.isTakeWaiting && controller.state == .idle
                    controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
                    // One that was taken back a moment ago is still leaving.
                    guard isNew || controller.isNextTakeOpen else { inserter.setHeld(false); break }
                    said.append(window)
                    isDown = true
                case (true, _, 0):
                    takeBack()
                case (true, _, 1):
                    // What the app does for a shortcut.
                    if [.transcribing, .inserting].contains(controller.state) {
                        XCTAssertTrue(controller.dropNextTake(), "seed \(seed)")
                    } else {
                        controller.cancel()
                    }
                    said.removeLast()
                    inserter.setHeld(false)
                    isDown = false
                case (true, _, 2):
                    inserter.setHeld(false)
                    controller.promoteToHandsFree()
                    XCTAssertTrue(controller.isHandsFreeActive, "seed \(seed)")
                    (isDown, isHandsFree) = (false, true)
                case (true, _, _):
                    inserter.setHeld(false)
                    controller.stop()
                    isDown = false
                case (_, true, 0):
                    takeBack()
                case (_, true, _):
                    controller.stopHandsFree()
                    isHandsFree = false
                }
                let pause = Int(random.next() % 9)
                if pause > 0 { try await Task.sleep(for: .milliseconds(pause)) } else { await Task.yield() }
            }
            inserter.setHeld(false)
            controller.stop()
            controller.stopHandsFree()

            let deadline = ContinuousClock.now + .seconds(60)
            while controller.state != .idle || controller.isTakeWaiting, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            XCTAssertEqual(controller.state, .idle, "seed \(seed)")
            XCTAssertEqual(inserter.pasted, said.map { "Said. > \($0)" }, "seed \(seed)")
            XCTAssertEqual(notices, [], "seed \(seed)")
            XCTAssertFalse(controller.isHandsFreeActive, "seed \(seed)")
            try await Task.sleep(for: .milliseconds(5))
            let owner = await capture.owner
            XCTAssertNil(owner, "the microphone is off, seed \(seed)")
        }
    }
}

private struct StormGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state >> 11
    }
}

private final class SteppedDate: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_000_000)
    private var tick = ContinuousClock.now
    var now: Date { lock.withLock { date } }
    var instant: ContinuousClock.Instant { lock.withLock { tick } }
    func advance(_ seconds: TimeInterval) {
        lock.withLock {
            date += seconds
            tick = tick.advanced(by: .seconds(seconds))
        }
    }
}

extension NextTakeTests {
    func testTheNextTakesHelperWaitsForTheFinalReadingToo() async throws {
        let controller = makeController()
        let asked = MeasurementBox<Bool>()
        controller.secondEar = {
            var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
            source.leading = LeadingEarSource(voice: { _ in .init(mark: [], lock: [1, 1, 1, 1]) }) { _, _, _ in
                asked.set(true)
                return nil
            }
            return source
        }
        try await sayTheFirst(controller)
        press(controller)
        try await until("the second microphone") { await capture.opened.count == 2 }
        await capture.hear(.unbroken(samples: Array(repeating: 2, count: 320_000), baseOffset: 0))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(asked.get(), "the previous take is still using the recognizer")
        await recognizer.letWrite(1)
        try await until("the second helper's turn") { asked.get() == true }
        await recognizer.letWrite(2)
        release(controller)
        try await until("both takes") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted.count, 2)
    }
}

extension NextTakeTests {
    /// The words still go where they were said. Nothing of them stays.
    func testDeleteAllForgetsStoppedTakesButKeepsTheOpenMicrophone() async throws {
        let controller = makeController()
        var archived: [String] = []
        controller.onTakeFinished = { [weak controller] text, _, _, _, _ in
            if controller?.isRunningTakeDeleted != true { archived.append(text) }
            return true
        }
        try await sayTheFirst(controller)
        press(controller, in: "Chat")
        try await until("second") { await capture.opened.count == 2 }
        release(controller)
        try await until("second closed") { await capture.closed.count == 2 }
        press(controller, in: "Notes")
        try await until("third") { await capture.opened.count == 3 }
        XCTAssertTrue(controller.hasStoppedTakes)
        controller.deleteTakesLeftForRecovery()
        release(controller)
        for index in 1...3 { await recognizer.letWrite(index) }
        try await until("third finished") { controller.state == .idle && !controller.isTakeWaiting }
        XCTAssertEqual(archived, ["Third."])
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Chat", "Third. > Notes"])
        XCTAssertNil(controller.pendingRecovery)
    }
}

/// Every pair and triple with the recognizer held until the last release.
/// Missing permission means the host passes isEnabled = false and sends no stop.
@MainActor
final class QuickEndingsTests: XCTestCase {
    private enum Ending: CaseIterable {
        case words, empty, short, refused, failedPaste, cancelled, tap, denied

        var seconds: Double {
            switch self {
            case .short: 0.30
            case .tap: 0.10
            // The sound of a refused voice is measured, and two seconds of it take a busy Mac more than one.
            case .refused: 0.4
            default: 2
            }
        }

        var topic: NoticeTopic? {
            switch self {
            case .empty: .nothingRecognized
            case .short: .tooShort
            case .refused: .notYou
            case .failedPaste: .notPasted
            default: nil
            }
        }
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        let until = ContinuousClock.now + .seconds(10)
        while !(await condition()) {
            guard ContinuousClock.now < until else { throw CancellationError() }
            await Task.yield()
        }
    }

    private func runTakes(_ keys: [Ending]) async throws {
        let takes = keys.filter { $0 != .denied }
        let capture = QueueCapture(), inserter = QueueInserter(), overlay = FakeOverlay()
        let words = takes.enumerated().map { $1 == .empty ? "" : ["First.", "Second.", "Third."][$0] }
        await capture.varySound()
        let recognizer = HeldRecognizer(words)
        for (index, take) in takes.enumerated() {
            await capture.setLength(take.seconds, ofTake: index + 1)
            if take == .failedPaste { inserter.refuse(words[index]) }
        }
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { try await recognizer.write($0) },
            inserter: inserter, overlay: overlay, sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.filterVoiceLockWords = { _, samples in
            guard let marker = await samples()?.first else { return .unavailable }
            return takes[Int(marker) - 1] == .refused ? .suppressAll(score: 0.08) : .passThrough(.speakerMatched)
        }
        var notices: [DictationNotice] = [], kept: [FinishedTake] = []
        controller.onNotice = { notices.append($0) }
        controller.onFinishedTake = { kept.append($0); return true }

        var opened = 0
        for key in keys {
            let previous = controller.lastAdmission
            inserter.setFront("Field \(opened)")
            controller.begin(handsFree: false, isEnabled: key != .denied, isModelReady: true)
            if key == .denied {
                XCTAssertEqual(controller.lastAdmission, previous, "\(keys)")
                continue
            }
            XCTAssertNotEqual(controller.lastAdmission, previous, "\(keys)")
            opened += 1
            try await waitFor { await capture.opened.count == opened }
            try await waitFor { controller.state == .listening || controller.isNextTakeOpen }
            if key == .cancelled {
                let queued = controller.isNextTakeOpen
                controller.cancel()
                if !queued { try await waitFor { controller.state == .idle } }
            } else {
                let up = ContinuousClock.now
                controller.stop(releasedAt: up, pressedAt: up - .seconds(key.seconds))
            }
        }
        for number in takes.indices { await recognizer.letWrite(number + 1) }
        try await waitFor { controller.state == .idle && !controller.isTakeWaiting }
        let heard = await recognizer.asked, mics = await capture.opened
        let full = takes.indices.filter { takes[$0].seconds >= 0.35 && takes[$0] != .cancelled }
        XCTAssertEqual(mics.count, takes.count, "\(keys)")
        XCTAssertEqual(heard, full.map { $0 + 1 }, "\(keys)")
        XCTAssertEqual(kept.map(\.session), full.map { mics[$0] }, "\(keys)")
        XCTAssertEqual(kept.map(\.text), full.map { takes[$0] == .refused ? "" : words[$0] }, "\(keys)")
        XCTAssertEqual(inserter.pasted, full.filter { takes[$0] == .words }.map { "\(words[$0]) > Field \($0)" }, "\(keys)")
        XCTAssertEqual(notices.map(\.topic), takes.compactMap(\.topic), "\(keys)")
        XCTAssertEqual(notices.compactMap(\.recoverableText), full.filter { takes[$0] == .failedPaste }.map { words[$0] }, "\(keys)")
    }

    /// Each ending meets each other one directly before it, directly after it and with one in between. All 576 pairs
    /// and triples find nothing more, and take a busy Mac five minutes.
    func testEveryEndingBesideEveryOther() async throws {
        let all = Ending.allCases
        for (i, a) in all.enumerated() {
            for (j, b) in all.enumerated() { try await runTakes([a, b, all[(i + j) % all.count]]) }
        }
    }
}

extension NextTakeTests {
    /// A temporary copy until quit needs the same session routing as a History entry.
    func testRefusedVoiceIsReportedAfterTheNextTakeWithHistoryOff() async throws {
        let controller = makeController()
        await capture.varySound()
        controller.historyEndsWithApp = { true }
        controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0.08) }
        var audioOnly = false
        controller.onFinishedTake = { audioOnly = $0.text.isEmpty && $0.voiceWasRefused; return true }
        try await sayTheFirst(controller)
        press(controller)
        try await until("second microphone") { await capture.opened.count == 2 }
        await recognizer.letWrite(1)
        try await until("handover") { controller.state == .listening }
        XCTAssertTrue(audioOnly)
        controller.cancel()
        try await until("dismissal") { await overlay.dismissCount > 0 }
        let shown = await overlay.notices
        XCTAssertEqual(shown.map(\.topic), [.notYou])
        XCTAssertEqual(shown.map(\.isOfEarlierTake), [true])
    }
}

/// Block one panel update while the controller runs. The panel still hears the
/// two notices in order when it becomes responsive again.
private actor BusyPanel: OverlayPresenting {
    let gate = Gate()
    private let hold: DictationState
    init(hold: DictationState = .transcribing) { self.hold = hold }
    private(set) var notices: [DictationNotice] = []
    private(set) var dismissed = false
    func present(_ state: DictationState, elapsed: TimeInterval) async {
        if state == hold { await gate.pass() }
    }
    func dismiss() async { dismissed = true }
    func presentNotice(_ notice: DictationNotice) async { notices.append(notice) }
}

extension NextTakeTests {
    /// A loss may have to wait through two fast presses. A routine notice can
    /// replace another routine one, but cannot take the place of that loss.
    func testAnUndeliveredLossSurvivesANewSessionAndARoutineNotice() async throws {
        let capture = QueueCapture(), panel = BusyPanel(hold: .listening)
        let recognizer = HeldRecognizer(["", "", "Third."])
        await capture.failNextFreeze()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { try await recognizer.write($0) },
            inserter: QueueInserter(), overlay: panel, sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        var told: [NoticeTopic] = []
        controller.onNotice = { told.append($0.topic) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("busy panel") { await panel.gate.isWaitedAt }
        try await until("first microphone") { controller.state == .listening }
        controller.stop()
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("next microphone") { controller.state == .listening }
        controller.stop()
        try await until("second reader") { await recognizer.asked == [2] }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("third microphone") { await capture.opened.count == 3 }
        controller.stop()
        await recognizer.letWrite(2)
        await recognizer.letWrite(3)
        try await until("three endings") { controller.state == .idle }
        await panel.gate.open()
        try await until("dismissal") { await panel.dismissed }
        XCTAssertEqual(told, [.speechIsLost, .noSound])
        let shown = await panel.notices
        XCTAssertEqual(shown.map(\.topic), [.speechIsLost])
        XCTAssertEqual(shown.map(\.isOfEarlierTake), [true])
    }

    func testEarlierNoticeSurvivesTwoEndingsWhileThePanelIsBusy() async throws {
        let capture = QueueCapture(), panel = BusyPanel(), recognizer = HeldRecognizer(["", "Second."])
        let inserter = QueueInserter()
        inserter.refuse("Second.")
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { try await recognizer.write($0) },
            inserter: inserter, overlay: panel, sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        var told: [NoticeTopic] = []
        controller.onNotice = { told.append($0.topic) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("listening") { controller.state == .listening }
        controller.stop()
        try await until("busy panel") { await panel.gate.isWaitedAt }
        try await until("first recognition") { await recognizer.asked == [1] }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("second microphone") { await capture.opened.count == 2 }
        controller.stop()
        for number in 1...2 { await recognizer.letWrite(number) }
        try await until("both endings") { controller.state == .idle }
        XCTAssertEqual(told, [.noSound, .notPasted])
        await panel.gate.open()
        try await until("second notice") { await panel.notices.last?.topic == .notPasted }
        let shown = await panel.notices
        XCTAssertEqual(shown.map(\.topic), told)
        XCTAssertEqual(shown.map(\.isOfEarlierTake), [true, false])
    }
}

extension NextTakeTests {
    /// Hiding the progress indicator does not mean the new words are in.
    func testEarlierNoticeWaitsForThePasteOutcome() async throws {
        let controller = makeController(["", "Second."])
        controller.explainSilence = { usual, _ in
            DictationNotice(kind: .warning, topic: .tooQuiet, wordsDidNotLand: true)
        }
        try await sayTheFirst(controller)
        press(controller)
        try await until("next microphone") { await capture.opened.count == 2 }
        await recognizer.letWrite(1)
        try await until("handover") { controller.state == .listening }
        try await until("the earlier notice") { await overlay.notices.count == 1 }
        inserter.holdOn(true)
        defer { inserter.holdOn(false) }
        release(controller)
        await recognizer.letWrite(2)
        try await until("paste") { !inserter.pasted.isEmpty }
        try await until("the end of progress") {
            if await overlay.dismissCount > 0 { return true }
            return await overlay.presentedStates.last == .inserting
        }
        let shown = await overlay.notices, finished = await overlay.dismissCount
        XCTAssertEqual(shown.map(\.topic), [.tooQuiet])
        XCTAssertEqual(shown.map(\.isOfEarlierTake), [true])
        XCTAssertEqual(finished, 0, "dismiss would release the earlier notice before the paste can fail")
        inserter.holdOn(false)
        try await until("idle") { controller.state == .idle }
        try await until("finish") { await overlay.dismissCount == 1 }
    }
}
extension NextTakeTests {
    func testDeleteAllExcludesStoppedSoundFromVoiceOffers() async throws {
        let controller = makeController()
        var offered: [DictationSessionID] = []
        controller.onTakeFinishedAudio = { session, _, _ in offered.append(session) }

        try await sayTheFirst(controller)
        controller.deleteTakesLeftForRecovery()
        await recognizer.letWrite(1)
        try await until("first delivery") { controller.state == .idle }

        press(controller)
        try await until("the next microphone") { controller.state == .listening }
        let second = try XCTUnwrap(controller.currentSessionID)
        release(controller)
        await recognizer.letWrite(2)
        try await until("the next voice check") { offered.contains(second) }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Letter"])
        XCTAssertEqual(offered, [second])
    }
}

/// The window hides progress during insertion. Only dismissal finishes a take.
@MainActor
private final class EndingPanel: OverlayPresenting {
    enum Saying: Equatable { case earlier(NoticeTopic), undo, waiting(String) }
    var rule = SmallWindowRule<Saying>()
    var dismissals = 0
    var listening = 0
    var delay: DictationState?
    let gate = Gate()

    func present(_ state: DictationState, elapsed: TimeInterval) async {
        if state == .listening { listening += 1 }
        if listening == 2, state == delay { await gate.pass() }
        switch state {
        case .preparing, .listening: rule.begin()
        case .transcribing: rule.write()
        case .inserting: rule.insert()
        case .idle: rule.finish()
        }
    }

    func dismiss() async {
        rule.finish()
        dismissals += 1
    }

    func presentNotice(_ notice: DictationNotice) async {
        if notice.isOfEarlierTake, notice.topic.outlastsTheNextTake {
            rule.owe(.earlier(notice.topic), isPermanent: notice.topic.isPermanentLoss)
        }
    }
}

extension NextTakeTests {
    /// An empty take or a refused voice, then Undo or words waiting to paste.
    /// Try each behind both a held key and a paused hands-free microphone.
    func testTheEarlierNoticeWaitsForTheSecondAnswerAndIsSaidOnlyOnce() async throws {
        for refused in [false, true] {
            for waiting in [false, true] {
                for handsFree in [false, true] {
                    try await checkEndings(refused: refused, waiting: waiting, handsFree: handsFree)
                }
            }
        }
    }

    /// The app has heard of the paste before the window catches up.
    func testUndoSurvivesADelayedWindowAndPrecedesTheEarlierNotice() async throws {
        for delay in [DictationState.listening, .transcribing, .inserting] {
            try await checkEndings(refused: false, waiting: false, handsFree: false, delay: delay)
        }
    }

    func testADelayedUndoCannotReachANewerMicrophone() async throws {
        try await checkEndings(refused: false, waiting: false, handsFree: false, delay: .inserting, pressAgain: true)
    }

    private func checkEndings(
        refused: Bool, waiting: Bool, handsFree: Bool, delay: DictationState? = nil, pressAgain: Bool = false
    ) async throws {
        let panel = EndingPanel(), first = Gate(), capture = QueueCapture()
        panel.delay = delay
        let whisper = BlankWhisperTests.sound(breath: 0.01, voice: 0)
        await capture.varySound()
        inserter = QueueInserter()
        if waiting { inserter.refuse("Second.") } else { await capture.whisper(whisper, in: 2) }
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { samples in
                if samples == whisper {
                    return ASRResult(text: "", audioDuration: 4, processingDuration: 0, usedSpeakerConditioning: true)
                }
                let number = samples.first
                if number == 1 { await first.pass() }
                let words = number == 1 ? (refused ? "Other." : "") : number == 2 ? "Second." : "Third."
                return ASRResult(text: words, audioDuration: 2, processingDuration: 0)
            },
            inserter: inserter, overlay: panel, sounds: FakeSounds(), recoveryForegroundGrace: .seconds(20)
        )
        controller.filterVoiceLockWords = { _, samples in
            if refused, await samples()?.first == 1 { return .suppressAll(score: 0.08) }
            return .passThrough(.speakerMatched)
        }
        controller.readWithoutVoiceLock = { _, _ in "Second." }
        var kept: [String] = []
        controller.onFinishedTake = { kept.append($0.text); return true }
        controller.onNotice = { notice in
            if let text = notice.recoverableText { panel.rule.hold(.waiting(text)) }
        }
        controller.onUnsureWordsWritten = { _, _ in
            XCTAssertFalse(pressAgain, "The next take owns the window")
            panel.rule.say(.undo, .quiet)
        }

        press(controller)
        try await until("first microphone") { controller.state == .listening }
        if delay != nil { try await until("first panel") { panel.listening == 1 } }
        release(controller)
        try await until("first reader") { await first.isWaitedAt }
        var awake = false
        controller.onMicrophoneAwake = { awake = true }
        inserter.setFront("Chat")
        controller.begin(handsFree: handsFree, isEnabled: true, isModelReady: true)
        try await until("queued microphone") { awake }
        if delay != nil { try await until("next panel") { panel.listening == 2 } }
        if handsFree {
            XCTAssertTrue(controller.setPaused(true))
            XCTAssertTrue(controller.setPaused(false))
            controller.stopHandsFree()
        } else {
            controller.stop()
        }
        try await until("second release") { await capture.closed.count == 2 }
        if delay == .inserting { inserter.holdOn(true) }
        defer { inserter.holdOn(false) }
        await first.open()
        if delay != nil {
            try await until("slow window") { await panel.gate.isWaitedAt }
            inserter.holdOn(false)
            try await until("paste complete") { controller.state == .idle }
            if pressAgain {
                press(controller, in: "Notes")
                try await until("new microphone") { controller.state == .listening }
                await panel.gate.open()
                try await until("new panel") { panel.listening == 3 }
                release(controller)
                try await until("new ending") { controller.state == .idle && panel.dismissals == 1 }
                // The window has had no finish yet on which to deliver the
                // first notice. It still owes that one, but no Undo.
                let owed = try XCTUnwrap(panel.rule.said)
                XCTAssertEqual(owed.saying, .earlier(.nothingRecognized))
                panel.rule.end(owed.id)
                XCTAssertFalse(panel.rule.isShown)
                XCTAssertEqual(inserter.pasted, ["Second. > Chat", "Third. > Notes"])
                return
            }
            await panel.gate.open()
        }
        try await until("both endings") { controller.state == .idle && panel.dismissals == 1 }
        if let delay, panel.rule.said?.saying != .undo {
            XCTFail("Undo missing after a delayed \(delay) update")
            return
        }
        XCTAssertEqual(panel.rule.said?.saying, waiting ? .waiting("Second.") : .undo)
        if waiting { panel.rule.release() } else { panel.rule.end(try XCTUnwrap(panel.rule.said?.id)) }
        XCTAssertEqual(panel.rule.said?.saying, .earlier(refused ? .notYou : .nothingRecognized))
        panel.rule.end(try XCTUnwrap(panel.rule.said?.id))
        XCTAssertFalse(panel.rule.isShown)

        press(controller, in: "Notes")
        try await until("third microphone") { controller.state == .listening }
        release(controller)
        try await until("third ending") { controller.state == .idle && panel.dismissals == 2 }
        XCTAssertEqual(kept, ["", "Second.", "Third."])
        XCTAssertEqual(inserter.pasted, (waiting ? [] : ["Second. > Chat"]) + ["Third. > Notes"])
        XCTAssertFalse(panel.rule.isShown)
    }
}

private final class DelayedLikenessCleaner: VoiceCleanerTakeRunning {
    func hear(_: [Float]) {}
    func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
    func likeness(of samples: [Float]) async -> Float? {
        // The score comes back after the text, well within its 150 ms allowance.
        try? await Task.sleep(for: .milliseconds(15))
        return samples.first == 1 ? 0.08 : 0.85
    }
    func cancel() {}
}

extension NextTakeTests {
    /// Stop the second take before the first reader returns. The first can
    /// skip an improvement to its text, but still has to check whose it is.
    func testReleasingTheNextTakeStillChecksWhoSpoke() async throws {
        enum Check: CaseIterable { case draft, question, edit, cleaner, whisper, otherWhisper, othersOnly }
        for check in Check.allCases {
            let first = Gate(), capture = QueueCapture()
            await capture.varySound()
            if check == .otherWhisper {
                var samples = BlankWhisperTests.sound(breath: 0.01, voice: 0)
                samples[0] = 1
                await capture.whisper(samples, in: 1, signs: AimSigns([0, 1, 0, 0, 0, 0]))
            }
            if check == .othersOnly { await capture.setLength(6.4, ofTake: 1) }
            inserter = QueueInserter()
            let controller = DictationController(
                capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { samples in
                    let isFirst = samples.first == 1
                    if isFirst { await first.pass() }
                    return ASRResult(
                        text: isFirst ? "Meet at the station on Friday." : "Second.",
                        audioDuration: Double(samples.count) / 16_000, processingDuration: 0,
                        usedSpeakerConditioning: true
                    )
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                recoveryForegroundGrace: .seconds(20)
            )
            controller.isEnglish = { _ in true }
            if check == .othersOnly {
                controller.takeMicrophone = { "desk" }
                controller.voiceSampleDate = { _ in Date(timeIntervalSince1970: 1_000) }
                controller.inputLevel = { -6 }
                controller.ownLoudness = { _, _ in -3 }
            }
            if check == .whisper || check == .otherWhisper || check == .othersOnly {
                var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
                ear.whisperVoice = { samples in
                    guard samples.first == 1 else { return nil }
                    let step = WhisperMode.Step(
                        spokenLong: 0.1, whisperedLong: check == .whisper ? 0.8 : 0.1,
                        loudness: 0, isVoiced: true
                    )
                    let steps = Array(repeating: step, count: samples.count / 1_280)
                    return LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps)
                }
                controller.secondEar = { [ear] in ear }
            }
            if check != .othersOnly && check != .otherWhisper {
                controller.otherVoiceWaits = { true }
                if check == .cleaner {
                    controller.voiceCleaner = { VoiceCleanerSource { DelayedLikenessCleaner() } }
                } else {
                    controller.draftHoldSource = { _, _ in
                        DraftHoldSource(
                            analyzeAudio: { _ in
                                DraftHoldAudioSummary(rmsDBFS: -20, voicedSeconds: 2, isWhisperAudio: false)
                            },
                            recordedLikeness: { samples in
                                if check == .whisper { return 0.8 }
                                return await DelayedLikenessCleaner().likeness(of: samples)
                            },
                            spokenLikeness: { _ in 0.22 }
                        )
                    }
                }
            }
            if check == .edit {
                controller.transformBeforeInsert = { _, _ in XCTFail("edited"); return "Rewritten." }
            }
            var kept: [FinishedTake] = []
            controller.onFinishedTake = { kept.append($0); return true }
            if check == .question {
                var asker = TargetApplication(bundleIdentifier: nil, processIdentifier: 777, localizedName: "Question")
                asker.takesWords = { _ in XCTFail("answered") }
                controller.begin(handsFree: false, isEnabled: true, isModelReady: true, destination: { asker })
            } else {
                press(controller)
            }
            try await until("first microphone") { controller.state == .listening }
            release(controller)
            try await until("first reader") { await first.isWaitedAt }
            press(controller, in: "Chat")
            try await until("second microphone") { await capture.opened.count == 2 }
            inserter.setHeld(false)
            let up = ContinuousClock.now
            controller.stop(releasedAt: up, pressedAt: up - .seconds(2))
            try await until("second release") { await capture.closed.count == 2 }
            await first.open()
            try await until("both endings") { controller.state == .idle && !controller.isTakeWaiting }
            XCTAssertEqual(inserter.pasted, ["Second. > Chat"], "\(check)")
            if check == .othersOnly {
                XCTAssertEqual(kept.first?.text, "", "\(check)")
            } else {
                XCTAssertEqual(kept.first?.isOtherVoice, true, "\(check)")
            }
        }
    }
}

extension NextTakeTests {
    /// A scan can finish without a score. On its own this isn't a timeout.
    /// After the next release the bounded speaker review may still get a score.
    func testANilVoiceStillGetsTheQueuedSpeakerReview() async {
        let controller = makeController()
        controller.hasWhisperedVoiceMark = { true }
        let sound = [Float](repeating: 0.1, count: 16_000)
        let other = WhisperMode.Step(spokenLong: 0.18, whisperedLong: 0.1, loudness: 1, isVoiced: true)
        for blank in [false, true] {
            let clock = HandClock()
            let scope = TakeScope(end: clock.start + .seconds(5), clock: clock)
            let first = await controller.isSomebodyElsesWhisper(sound, by: { _ in nil }, in: scope, refused: .none)
            XCTAssertFalse(first)
            scope.endOptionalWaits()
            let held = await controller.isSomebodyElsesWhisper(
                sound, by: { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: [other]) },
                in: scope, refused: .none, retryUntil: blank ? .now + .seconds(1) : nil
            )
            XCTAssertTrue(held, "blank: \(blank)")
        }
    }

    func testSpeakerReviewEndsOnEscapeOrItsOwnDeadline() async {
        for escape in [true, false] {
            let clock = HandClock(), gate = Gate(), scope = TakeScope(clock: clock)
            scope.endOptionalWaits()
            let answer = Task {
                await scope.checkSpeaker { await gate.pass(); return true }
            }
            await clock.hasSleeper(until: clock.start + .milliseconds(150))
            if escape { scope.cancel() } else { clock.advance(by: .milliseconds(150)) }
            let value = await answer.value
            XCTAssertNil(value)
            await gate.open()
        }
    }
}

extension NextTakeTests {
    func testAStalledEditLetsTheNextTwoTakesThroughAndCannotWriteLate() async throws {
        let clock = HandClock(), edit = Gate()
        let controller = makeController()
        controller.takeClock = clock
        controller.transformBeforeInsert = { _, _ in await edit.pass(); return "Late revision." }
        try await sayTheFirst(controller)
        await recognizer.letWrite(1)
        try await until("rewriter") { await edit.isWaitedAt }
        for number in 2...3 {
            press(controller, in: "Field \(number)")
            try await until("next microphone") { await capture.opened.count == number }
            release(controller)
            try await until("next release") { await capture.closed.count == number }
            await recognizer.letWrite(number)
        }
        clock.advance(by: .seconds(180))
        let limit = ContinuousClock.now + .seconds(2)
        while controller.state != .idle, ContinuousClock.now < limit { await Task.yield() }
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(notices.map(\.topic), [.editFailed])
        XCTAssertEqual(controller.pendingEditInstruction, "First.")
        await edit.open()
        try await until("both later takes") { controller.state == .idle && !controller.isTakeWaiting }
        XCTAssertEqual(inserter.pasted, ["Second. > Field 2", "Third. > Field 3"])
    }
}

extension NextTakeTests {
    func testDroppingTheThirdKeyRestoresWritingDuringTheFirstPaste() async throws {
        let controller = makeController()
        inserter.holdOn(true)
        defer { inserter.holdOn(false) }
        try await sayTheFirst(controller)
        await recognizer.letWrite(1)
        try await until("first paste") { !inserter.pasted.isEmpty }
        press(controller)
        try await until("second microphone") { await capture.opened.count == 2 }
        release(controller)
        try await until("second release") { await capture.closed.count == 2 }
        press(controller)
        try await until("third microphone") { await capture.opened.count == 3 }
        try await until("third panel") { await overlay.presentedStates.last == .listening }
        XCTAssertTrue(controller.dropNextTake())
        inserter.setHeld(false)
        try await until("second panel") {
            if await overlay.dismissCount > 0 { return true }
            return await overlay.presentedStates.last == .transcribing
        }
        let dismissals = await overlay.dismissCount
        XCTAssertEqual(dismissals, 0)
        inserter.holdOn(false)
        await recognizer.letWrite(2)
        try await until("both endings") { controller.state == .idle }
        XCTAssertEqual(inserter.pasted, ["First. > Letter", "Second. > Letter"])
    }

    func testLockDropsAnUnopenedKeyWithoutRelabellingTheFirstNotice() async throws {
        let gate = Gate(), controller = makeController([""], preparingStopDeadline: .seconds(5))
        await capture.holdNextStart(until: gate)
        press(controller)
        try await until("first microphone opening") { await gate.isWaitedAt }
        release(controller)
        press(controller)
        XCTAssertTrue(controller.isNextTakeOpen)
        controller.stopForSessionLock()
        inserter.setHeld(false)
        controller.interrupt(reason: "Microphone disconnected.")
        await gate.open()
        try await until("first and only ending") { await overlay.dismissCount == 1 }
        let shown = await overlay.notices
        XCTAssertEqual(shown.map(\.isOfEarlierTake), [false])
        let opened = await capture.opened
        XCTAssertEqual(opened.count, 1)
    }
}

extension NextTakeTests {
    /// The first take had already finished when the next one began. Its
    /// notice is still queued behind a call to the window server.
    func testAnUndeliveredLossSurvivesANewPressAfterIdle() async throws {
        let capture = QueueCapture(), panel = BusyPanel(hold: .listening)
        await capture.failNextFreeze()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in ASRResult(text: "Second.", audioDuration: 2, processingDuration: 0) },
            inserter: QueueInserter(), overlay: panel, sounds: FakeSounds()
        )
        var told: [NoticeTopic] = []
        controller.onNotice = { told.append($0.topic) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("busy panel") { await panel.gate.isWaitedAt }
        controller.stop()
        try await until("lost recording") { controller.state == .idle }
        XCTAssertEqual(told, [.speechIsLost])
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("second microphone") { controller.state == .listening }
        controller.stop()
        try await until("second ending") { controller.state == .idle }
        await panel.gate.open()
        try await until("dismissal") { await panel.dismissed }
        let shown = await panel.notices
        XCTAssertEqual(shown.map(\.topic), [.speechIsLost])
        XCTAssertEqual(shown.map(\.isOfEarlierTake), [true])
    }
}

extension NextTakeTests {
    /// A failed microphone has already spoken to the host. A failed
    /// paste has its card there too, but the window still owes the loss.
    func testAnUnreadMicrophoneLossSurvivesTheEarlierPastesFailure() async throws {
        let capture = QueueCapture(), panel = BusyPanel(), recognizer = HeldRecognizer(["First."])
        let inserter = QueueInserter()
        await capture.refuseStart(2)
        inserter.refuse("First.")
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { try await recognizer.write($0) },
            inserter: inserter, overlay: panel, sounds: FakeSounds()
        )
        var told: [NoticeTopic] = []
        controller.onNotice = { told.append($0.topic) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("first microphone") { controller.state == .listening }
        controller.stop()
        try await until("busy panel") { await panel.gate.isWaitedAt }
        try await until("first reader") { await recognizer.asked == [1] }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("failed microphone") { !told.isEmpty }
        await recognizer.letWrite(1)
        try await until("failed paste") { controller.state == .idle }
        XCTAssertEqual(told, [.speechIsLost, .notPasted])
        XCTAssertEqual(controller.pendingRecovery?.text, "First.")
        await panel.gate.open()
        try await until("dismissal") { await panel.dismissed }
        let shown = await panel.notices
        XCTAssertEqual(shown.map(\.topic), [.speechIsLost])
        XCTAssertEqual(shown.map(\.isOfEarlierTake), [false])
    }

    func testAnEmptyFirstTakeIsEarlierThanAFailedMicrophone() async throws {
        let controller = makeController([""])
        await capture.refuseStart(2)
        try await sayTheFirst(controller)
        press(controller)
        try await until("failed microphone") { await overlay.notices.count == 1 }
        inserter.setHeld(false)
        await recognizer.letWrite(1)
        try await until("both endings") { await overlay.dismissCount == 1 }
        let shown = await overlay.notices
        XCTAssertEqual(shown.map(\.topic), [.speechIsLost, .noSound])
        XCTAssertEqual(shown.map(\.isOfEarlierTake), [false, true])
    }
}
