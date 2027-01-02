import XCTest
@testable import DictationCore

/// A dictation with a whisper in it, from the key to the app.
@MainActor
final class WhisperNoteControllerTests: XCTestCase {
    private let claude = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop", processIdentifier: 7, localizedName: "Claude")
    private let mail = TargetApplication(bundleIdentifier: "com.apple.mail", processIdentifier: 8, localizedName: "Mail")
    private var capture: FakeCapture!
    private var inserter: FakeInserter!
    private var clock: HandClock!
    private var kept: [String] = []
    private var counted: [String] = []
    private var origins: [String] = []
    private var notices: [DictationNotice] = []
    private var policy = WhisperNotePolicy()
    /// What the sound of the next take says, and how often one was listened to.
    private var sound: Sound!

    /// The recognizer asks it for the answer about the sound, which on a real Mac comes first.
    private final class Box: @unchecked Sendable { @MainActor weak var controller: DictationController? }

    /// Time that only the test moves.
    private final class HandClock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = ContinuousClock.now
        var now: ContinuousClock.Instant { lock.withLock { time } }
        func advance(by duration: Duration) { lock.withLock { time += duration } }
    }

    private final class Sound: @unchecked Sendable {
        private let lock = NSLock()
        private var parts: WhisperedParts?
        private var takes: [Int] = []
        /// Where set, it has no answer before the test lets it go.
        var gate: Gate?
        init(_ parts: WhisperedParts?) { self.parts = parts }
        var listened: [Int] { lock.withLock { takes } }
        func says(_ parts: WhisperedParts?) { lock.withLock { self.parts = parts } }
        func listen(to samples: [Float]) async -> WhisperedParts? {
            await gate?.pass()
            return lock.withLock { takes.append(samples.count); return parts }
        }
    }

    override func setUp() async throws {
        capture = FakeCapture()
        inserter = FakeInserter()
        inserter.frontmost = claude
        clock = HandClock()
        sound = Sound(nil)
        policy = WhisperNotePolicy(bundleIdentifiers: [claude.bundleIdentifier!])
        (kept, counted, origins, notices) = ([], [], [], [])
    }

    private static let words = ["It", "was", "cold.", "My", "toes", "are", "numb.", "Bye."].enumerated().map { at, word in
        ASRResult.Word(text: word, start: Double(at) / 4, end: Double(at) / 4 + 0.2)
    }
    private static let text = words.map(\.text).joined(separator: " ")
    /// "My toes are numb" was whispered.
    private static let aside = WhisperedParts(parts: [0.7...1.75], isWhole: false)
    private static let whole = WhisperedParts(parts: [0...2], isWhole: true)
    private static let ordinary = WhisperedParts(parts: [], isWhole: false)

    private func makeController(says ending: String = "", hasTimes: Bool = true) -> DictationController {
        let (text, words) = (Self.text + ending, hasTimes ? Self.words : [])
        let sound = sound!, box = Box()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: text, audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: { _ in
                if sound.gate == nil { _ = await box.controller?.whispers?.waitUntilResolved() }
                return ASRResult(text: text, words: words, audioDuration: 2, processingDuration: 0.05)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(allowPressReturnCommand: true) },
            monotonicNow: { [clock] in clock!.now }
        )
        box.controller = controller
        controller.onTakeFinished = { [weak self] text, _, _, _, _ in self?.kept.append(text); return true }
        controller.onTextInserted = { [weak self] in self?.counted.append($0) }
        controller.onDictationCompleted = { [weak self] in self?.origins.append($0.finalText) }
        controller.onNotice = { [weak self] in self?.notices.append($0) }
        controller.whisperNotes = WhisperNoteSource(
            isWanted: { [weak self] in self?.policy.isEnabled(for: $0) == true },
            listen: { await sound.listen(to: $0) },
            line: { note, _ in "↳ " + note.quotes.joined(separator: " + ") }
        )
        return controller
    }

    private func dictate(_ controller: DictationController) async throws {
        await capture.setBufferedSamples([Float](repeating: 0.1, count: 32_000))
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .idle }
    }

    private func until(_ predicate: () async -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(60))
        while !(await predicate()), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        let isSo = await predicate()
        XCTAssertTrue(isSo)
    }

    private static let noted = "It was cold. My toes are numb. Bye.\n↳ My toes are numb\n"
    private static let allNoted = "It was cold. My toes are numb. Bye.\n↳ It was cold. My toes are numb. Bye\n"

    func testOnlyTheAppGetsTheNoteAndEverythingElseThePlainWords() async throws {
        sound.says(Self.aside)
        try await dictate(makeController())
        let written = await inserter.insertedTexts
        XCTAssertEqual(written, [Self.noted])
        XCTAssertEqual(sound.listened, [32_000], "the whole take, once")
        XCTAssertEqual(kept, [Self.text], "History")
        XCTAssertEqual(counted, [Self.text], "what is counted and learned from")
        XCTAssertEqual(origins, [Self.text], "what Copy last gives")
        XCTAssertEqual(notices, [])
    }

    func testAnAppThatWasNotPickedGetsPlainWordsAndNobodyListens() async throws {
        sound.says(Self.aside)
        inserter.frontmost = mail
        let controller = makeController()
        try await dictate(controller)
        policy = WhisperNotePolicy()
        inserter.frontmost = claude
        try await dictate(controller)
        let written = await inserter.insertedTexts
        XCTAssertEqual(written, [Self.text, Self.text])
        XCTAssertEqual(sound.listened, [])
    }

    func testAnEditorGetsTheNoteWithoutALineBreak() async throws {
        sound.says(Self.aside)
        inserter.frontmost = TargetApplication(bundleIdentifier: "com.google.antigravity", processIdentifier: 9, localizedName: "Antigravity")
        policy = WhisperNotePolicy(bundleIdentifiers: ["com.google.antigravity"])
        try await dictate(makeController())
        let written = await inserter.insertedTexts
        XCTAssertEqual(written, [Self.text + " ↳ My toes are numb "])
    }

    /// Picked when the key came up, and not any more when the words go in.
    func testTheLastMomentDecidesWhetherTheNoteGoesIn() async throws {
        sound.says(Self.aside)
        let controller = makeController()
        controller.onStateChange = { [weak self] in if $0 == .inserting { self?.policy = WhisperNotePolicy() } }
        try await dictate(controller)
        let written = await inserter.insertedTexts
        XCTAssertEqual(written, [Self.text])
    }

    func testWithANoteReturnIsNeverPressed() async throws {
        sound.says(Self.aside)
        let controller = makeController(says: " Send it.")
        try await dictate(controller)
        sound.says(Self.ordinary)
        try await dictate(controller)
        let written = await inserter.insertedTexts, presses = await inserter.returnPresses
        XCTAssertEqual(written, [Self.noted, Self.text])
        XCTAssertEqual(presses, 1, "only for the one without a note")
    }

    /// The words wait for the person without the note, whichever app they paste them into.
    func testWordsThatDidNotGoInWaitWithoutTheNote() async throws {
        sound.says(Self.aside)
        await inserter.setError(.targetChanged)
        try await dictate(makeController())
        XCTAssertEqual(notices.map(\.recoverableText), [Self.text])
        XCTAssertEqual(kept, [Self.text])
    }

    func testNobodyWaitsForTheSound() async throws {
        let gate = Gate()
        sound.gate = gate
        sound.says(Self.aside)
        try await dictate(makeController())
        let written = await inserter.insertedTexts
        XCTAssertEqual(written, [Self.text], "the words went in while it was still listening")
        await gate.open()
    }

    func testWithoutTimesOrAnAnswerTheWordsGoInAlone() async throws {
        sound.says(Self.aside)
        try await dictate(makeController(hasTimes: false))
        sound.says(nil)
        try await dictate(makeController())
        let written = await inserter.insertedTexts
        XCTAssertEqual(written, [Self.text, Self.text])
    }

    func testAQuietOfficeIsToldOnlyOnce() async throws {
        let controller = makeController()
        func said(_ parts: WhisperedParts?, after minutes: Double) async throws -> String? {
            sound.says(parts)
            clock.advance(by: .seconds(minutes * 60))
            try await dictate(controller)
            return await inserter.insertedTexts.last
        }
        var written = try await said(Self.whole, after: 0)
        XCTAssertEqual(written, Self.allNoted)
        written = try await said(Self.whole, after: 4)
        XCTAssertEqual(written, Self.text)
        written = try await said(nil, after: 0)
        XCTAssertEqual(written, Self.text, "nobody knows how this one was said")
        written = try await said(Self.whole, after: 4)
        XCTAssertEqual(written, Self.text, "the third in a row")
        written = try await said(Self.aside, after: 0)
        XCTAssertEqual(written, Self.noted, "a part is always told")
        written = try await said(Self.whole, after: 0)
        XCTAssertEqual(written, Self.allNoted, "an ordinary voice lay between")
        written = try await said(Self.whole, after: 6)
        XCTAssertEqual(written, Self.allNoted, "a while ago")
    }

    /// Words that never got there have told nobody anything.
    func testAWhisperThatDidNotGoInIsNotTheFirst() async throws {
        sound.says(Self.whole)
        let controller = makeController()
        await inserter.setError(.targetUnavailable)
        try await dictate(controller)
        await inserter.setError(nil)
        try await dictate(controller)
        let written = await inserter.insertedTexts
        XCTAssertEqual(written, [Self.allNoted])
    }
}
