import CoreAudio
import DictationCore
import XCTest

/// A microphone that stands low: when Ramble says so, and that only a click moves it.
@MainActor
final class MicrophoneLevelTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    private static func level(_ position: Double, builtIn: Bool = true, canBeSet: Bool = true) -> MicrophoneLevel {
        // The built-in microphone of a MacBook goes from -12 to 12 dB.
        MicrophoneLevel(
            device: "mic", position: position, decibels: position * 24 - 12, isBuiltIn: builtIn, canBeSet: canBeSet
        )
    }

    func testWhatIsLow() {
        XCTAssertTrue(Self.level(0.25).isLow(lesson: nil))
        XCTAssertFalse(Self.level(0.5).isLow(lesson: nil))
        // The scale of another maker says nothing about a whisper, but nothing is nothing.
        XCTAssertFalse(Self.level(0.25, builtIn: false).isLow(lesson: nil))
        XCTAssertTrue(Self.level(0, builtIn: false).isLow(lesson: nil))
        // The lesson knows better: what was good enough then is good enough now.
        XCTAssertFalse(Self.level(0.25).isLow(lesson: -6))
        XCTAssertTrue(Self.level(0.25).isLow(lesson: 1.7))
        XCTAssertTrue(Self.level(0.5, builtIn: false).isLow(lesson: 6))
    }

    func testUpGoesFarEnoughForAWhisperAndNeverDown() {
        XCTAssertEqual(Self.level(0.25).turnedUp(lesson: 0.57), 0.8)
        XCTAssertEqual(Self.level(0.25).turnedUp(lesson: nil), 0.8)
        XCTAssertEqual(Self.level(0.9).turnedUp(lesson: 0.57), 0.9)
        XCTAssertEqual(Self.level(0.25).turnedUp(lesson: 0.95), 0.95)
        XCTAssertEqual(Self.level(0.25).turnedUp(lesson: 7), 1)
        XCTAssertTrue(Self.level(0.5).hasRoom)
        XCTAssertFalse(Self.level(0.8).hasRoom)
    }

    func testNothingMovesItButAClick() async {
        let microphone = FakeMicrophoneLevel(Self.level(0.25))
        harness.microphoneLevelDriver = microphone
        let state = harness.makeState()
        var settings = 0
        state.openSoundInputSettings = { settings += 1 }

        let level = await state.microphoneLevel()
        XCTAssertEqual(level.map(state.isLow), true)
        XCTAssertEqual(microphone.moves, [])

        await state.turnUpMicrophone()
        XCTAssertEqual(microphone.moves, [0.8])
        XCTAssertEqual(settings, 0)
        XCTAssertEqual(state.louderMicrophone, "Your microphone is now at 80%. Try again.")

        // A second click finds it turned up already.
        await state.turnUpMicrophone()
        XCTAssertEqual(microphone.moves, [0.8])
        XCTAssertEqual(settings, 0)
        XCTAssertNotNil(state.louderMicrophone)

        // The next dictation shows for itself whether it helped.
        state.noteTakeLevel()
        XCTAssertNil(state.louderMicrophone)
    }

    func testOneThatRefusesIsTurnedUpInTheMacsSettings() async {
        for microphone in [
            FakeMicrophoneLevel(Self.level(0.25, canBeSet: false)), FakeMicrophoneLevel(Self.level(0.25), refuses: true),
        ] {
            harness.microphoneLevelDriver = microphone
            let state = harness.makeState()
            var settings = 0
            state.openSoundInputSettings = { settings += 1 }
            await state.turnUpMicrophone()
            XCTAssertEqual(settings, 1)
            XCTAssertNil(state.louderMicrophone, "nothing was turned up")
        }
    }

    func testWhyNobodyWasHeard() throws {
        let state = harness.makeState()
        let usual = DictationNotice(kind: .info, message: "Nothing was recognized.", wordsDidNotLand: true)
        XCTAssertNil(state.explainSilence(usual, .tooQuiet), "nobody asked the microphone")
        state.takeLevel = Self.level(0.8)
        XCTAssertNil(state.explainSilence(usual, .tooQuiet), "it is turned up already")

        for position in [0.25, 0.5] {
            state.takeLevel = Self.level(position)
            let said = try XCTUnwrap(state.explainSilence(nil, .tooQuiet))
            XCTAssertEqual(
                said.message,
                "Too quiet to hear. Your microphone is at \(Int(position * 100))%. Turn it up and try again."
            )
            XCTAssertTrue(said.offersLouderMicrophone)
            XCTAssertTrue(said.wordsDidNotLand)
            XCTAssertEqual(OverlayContent.make(state: .idle, notice: said, elapsed: 0).noticeActionTitle, "Turn it up")
        }

        // Somebody was loud enough, so a low microphone may not hide the true reason.
        state.takeLevel = Self.level(0.25)
        XCTAssertNil(state.explainSilence(usual, .other))
        XCTAssertNil(state.explainSilence(usual, .refused))

        // A low one still hears the room. No sound at all has another reason, unless it is off.
        XCTAssertNil(state.explainSilence(usual, .deadSilent))
        state.takeLevel = Self.level(0)
        XCTAssertNotNil(state.explainSilence(usual, .deadSilent))

        // Lips without a sound: the microphone is the reason only where it stands low.
        state.takeLevel = Self.level(0.25)
        XCTAssertEqual(state.explainSilence(usual, .onlyLips)?.offersLouderMicrophone, true)
        state.takeLevel = Self.level(0.5)
        let lips = try XCTUnwrap(state.explainSilence(usual, .onlyLips))
        XCTAssertEqual(lips.message, "Ramble couldn’t read that from your lips. Try again, a bit more clearly.")
        XCTAssertTrue(lips.wordsDidNotLand)
        XCTAssertFalse(lips.hasButton)
        let dark = try XCTUnwrap(state.explainSilence(usual, .tooFewPictures))
        XCTAssertEqual(dark.message, "The camera saw too little. Try again with more light.")
        XCTAssertFalse(dark.hasButton)

        // Without History the person still reads how long the sound stays.
        state.historyRetention = .never
        state.takeLevel = Self.level(0.25)
        XCTAssertEqual(
            state.explainSilence(usual, .tooQuiet)?.message,
            "Nothing was recognized. Your microphone is at 25%. Turn it up, or come closer."
        )
    }

    func testTheButtonOnTheBlock() {
        let model = OverlayModel(announcer: FakeAnnouncer(), noticeDuration: .seconds(5))
        var (louder, again) = (0, 0)
        model.onLouderMicrophone = { louder += 1 }
        model.onNoticeAction = { _ in again += 1 }
        model.showNotice(DictationNotice(kind: .info, message: "Too quiet", offersLouderMicrophone: true))
        model.triggerNoticeAction()
        XCTAssertEqual(louder, 1)
        XCTAssertEqual(again, 0)
        XCTAssertNil(model.notice)

        // Turned up on a page: the offer goes, and any other message stays.
        model.showNotice(DictationNotice(kind: .info, message: "Too quiet", offersLouderMicrophone: true))
        model.endLouderOffer()
        XCTAssertNil(model.notice)
        model.showNotice(DictationNotice(kind: .info, message: "Something else"))
        model.endLouderOffer()
        XCTAssertNotNil(model.notice)
        XCTAssertEqual(louder, 1)
    }

    /// The click in the small window is answered there.
    func testTheBlockSaysWhatTheClickDid() async throws {
        harness.microphoneLevelDriver = FakeMicrophoneLevel(Self.level(0.25))
        let overlay = DictationOverlay(announcer: FakeAnnouncer())
        harness.overlayOverride = overlay
        let state = harness.makeState(), block = overlay.shownTake
        block.showNotice(DictationNotice(kind: .info, message: "Too quiet", offersLouderMicrophone: true))
        block.triggerNoticeAction()
        try await wait { block.outcome != nil }
        XCTAssertEqual(block.outcome, .louderMicrophone("Your microphone is now at 80%. Try again."))
        XCTAssertNil(block.notice)
        await overlay.dismiss()
        withExtendedLifetime(state) {}
    }

    /// Settings and the lesson follow it, also when a call or the Mac's settings move it.
    func testTheWindowFollowsIt() async throws {
        let microphone = FakeMicrophoneLevel(Self.level(0.25))
        harness.microphoneLevelDriver = microphone
        let microphones = Microphones()
        microphones.start(for: harness.makeState())
        defer { microphones.stop() }
        try await wait { microphones.level?.position == 0.25 }
        XCTAssertTrue(microphones.isLow)

        try await wait { microphone.isWatched }
        microphone.moveByHand(to: 0.7)
        try await wait { microphones.level?.position == 0.7 }
        XCTAssertFalse(microphones.isLow)

        // Drawn quickly, the last place counts.
        for step in stride(from: 0.7, through: 0.3, by: -0.1) { microphones.turn(to: step) }
        microphones.turn(to: 0.3)
        try await wait { microphones.isLow }
        XCTAssertEqual(microphone.level(of: nil)?.position, 0.3)

        microphones.turnUp()
        try await wait { !microphones.isLow }
        XCTAssertEqual(microphones.level?.position, 0.8)
        microphones.stop()
        XCTAssertFalse(microphone.isWatched)
    }

    /// The real one of the Mac that runs this, read and never moved.
    func testTheMacAnswers() {
        guard let level = SystemMicrophoneLevelDriver().level(of: nil) else { return }
        XCTAssertTrue((0 ... 1).contains(level.position))
        guard level.position > 0, let decibels = level.decibels,
              let place = SystemMicrophoneLevelDriver().position(at: decibels, of: level.device) else { return }
        XCTAssertEqual(place, level.position, accuracy: 0.05)
    }

    private func wait(
        _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < end else { return XCTFail("timed out", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// A microphone's control that only a test can touch.
final class FakeMicrophoneLevel: MicrophoneLevelDriving, @unchecked Sendable {
    private let lock = NSLock()
    private var now: MicrophoneLevel
    private var made: [Double] = []
    private var listener: (@Sendable () -> Void)?
    private let refuses: Bool

    init(_ level: MicrophoneLevel, refuses: Bool = false) {
        now = level
        self.refuses = refuses
    }

    var moves: [Double] { lock.withLock { made } }
    var isWatched: Bool { lock.withLock { listener != nil } }

    func moveByHand(to position: Double) {
        lock.withLock { () -> (@Sendable () -> Void)? in
            now.position = position
            now.decibels = position * 24 - 12
            return listener
        }?()
    }

    func level(of id: AudioDeviceID?) -> MicrophoneLevel? { lock.withLock { now } }
    func position(at decibels: Double, of device: String) -> Double? { (decibels + 12) / 24 }

    func set(_ position: Double, of device: String) {
        lock.withLock { made.append(position) }
        if !refuses { moveByHand(to: position) }
    }

    func watch(_ device: String, changed: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        lock.withLock { listener = changed }
        return { [weak self] in self?.lock.withLock { self?.listener = nil } }
    }
}
