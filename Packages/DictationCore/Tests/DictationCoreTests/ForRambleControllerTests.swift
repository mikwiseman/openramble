import XCTest
@testable import DictationCore

/// "Ramble, only me." inside a dictation: it is carried out, and nothing of it is written.
@MainActor
final class ForRambleControllerTests: XCTestCase {
    private var capture: FakeCapture!
    private var inserter: FakeInserter!
    private var overlay: FakeOverlay!
    private var kept: [String] = []
    private var completed = 0
    private var notices: [DictationNotice] = []
    private var asked: [String] = []
    /// What was carried out, and the state the controller was in once the take was over.
    private var done: [(what: SpokenSwitch, state: DictationState)] = []
    /// The same for what wasn't surely said by the person.
    private var doubted: [(what: SpokenSwitch, state: DictationState)] = []
    private var isByThePerson = true
    /// Whether the switch turns at once, or a lesson comes first.
    private var turns = true
    private var turned = 0

    override func setUp() async throws {
        capture = FakeCapture()
        await capture.setBufferedSamples([Float](repeating: 0.1, count: 25_600))
        inserter = FakeInserter()
        overlay = FakeOverlay()
        (kept, completed, notices, asked, done) = ([], 0, [], [], [])
        (isByThePerson, turns, turned, doubted) = (true, true, 0, [])
    }

    private func makeController(_ heard: String, words: [ASRResult.Word] = [], usedLock: Bool = false) -> DictationController {
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: heard, audioDuration: 2, processingDuration: 0.05) },
            transcribeSamples: { _ in
                ASRResult(text: heard, words: words, audioDuration: 2, processingDuration: 0.05, usedSpeakerConditioning: usedLock)
            },
            readSamples: { _ in [Float](repeating: 0.1, count: 25_600) },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.onTakeFinished = { [weak self] text, _, _, _, _ in
            self?.kept.append(text)
            return true
        }
        controller.onDictationCompleted = { [weak self] _ in self?.completed += 1 }
        controller.onNotice = { [weak self] in self?.notices.append($0) }
        controller.isForRamble = { [weak self, weak controller] text, session in
            self?.asked.append(text)
            XCTAssertEqual(session, controller?.currentSessionID)
            guard let what = SpokenSwitch.asked(in: text) else { return nil }
            return ForRamble(
                what: what,
                isByThePerson: { samples in
                    XCTAssertEqual(samples.count, 25_600, "the whole take")
                    return self?.isByThePerson == true
                },
                carryOut: {
                    XCTAssertNotEqual(controller?.state, .idle)
                    self?.turned += 1
                    return self?.turns == true
                },
                whenOver: { self?.done.append((what, controller?.state ?? .preparing)) },
                whenNotSure: { self?.doubted.append((what, controller?.state ?? .preparing)) }
            )
        }
        return controller
    }

    private func dictate(_ controller: DictationController) async throws {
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

    private func written() async -> [String] { await inserter.insertedTexts }

    func testItIsCarriedOutOnceTheTakeIsOverAndNothingIsWrittenOrKept() async throws {
        try await dictate(makeController("Ramble, only me."))
        try await until { !done.isEmpty }
        XCTAssertEqual(done.map(\.what), [.onlyMe])
        XCTAssertEqual(done.map(\.state), [.idle])
        let written = await written()
        XCTAssertEqual(written, [])
        XCTAssertEqual(kept, [])
        XCTAssertEqual(completed, 0)
        XCTAssertEqual(notices, [])
        XCTAssertEqual(asked, ["Ramble, only me."], "once, when all is known about the take")
        XCTAssertEqual(turned, 1)
    }

    /// "What do I say to turn on Only me?" is a question about the command.
    func testQuestionGetsTheSpokenSwitchAsWords() async throws {
        let sentence = "Ramble, only me."
        let controller = makeController(sentence)
        let reply = ReadyLatch<String>()
        var asker = TargetApplication(bundleIdentifier: nil, processIdentifier: 7, localizedName: "Question")
        asker.takesWords = { reply.resolve($0) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        XCTAssertTrue(controller.answer(asker))
        controller.stopHandsFree()
        try await until { controller.state == .idle }

        XCTAssertEqual(turned, 0)
        XCTAssertEqual(reply.currentValue, sentence)
        XCTAssertEqual(kept, [sentence])
        let texts = await written()
        XCTAssertTrue(texts.isEmpty)
    }

    /// A colleague's sentence beside a silent person, or one that nobody can say it of.
    func testWhatIsNotSurelyThePersonsIsDictation() async throws {
        isByThePerson = false
        try await dictate(makeController("Ramble, everyone.", usedLock: true))
        let written = await written()
        XCTAssertEqual(written, ["Ramble, everyone."])
        XCTAssertEqual(kept, ["Ramble, everyone."])
        XCTAssertEqual(turned, 0)
        XCTAssertTrue(done.isEmpty)
        // The person may have said it all the same, so it isn't silent about it.
        XCTAssertEqual(doubted.map(\.what), [.everyone])
        XCTAssertEqual(doubted.map(\.state), [.idle])
    }

    /// "Only me" before a voice is taught opens the lesson. The sentence isn't lost.
    func testWhereSomethingComesFirstTheSentenceStaysInHistory() async throws {
        turns = false
        try await dictate(makeController("Ramble, only me."))
        try await until { !done.isEmpty }
        XCTAssertEqual(done.map(\.state), [.idle])
        let written = await written()
        XCTAssertEqual(written, [], "it is said to Ramble, not into the text")
        XCTAssertEqual(kept, ["Ramble, only me."])
        XCTAssertEqual(turned, 1)
        XCTAssertEqual(completed, 0)
        XCTAssertEqual(notices, [])
    }

    /// "Ramble, everyone loves it.", of which the voice filter left two words.
    func testWhatIsLeftOfALongerSentenceIsDictation() async throws {
        let words = ["Ramble,", "everyone", "loves", "it."].enumerated().map {
            ASRResult.Word(text: $1, start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3)
        }
        let controller = makeController(words.map(\.text).joined(separator: " "), words: words)
        controller.filterVoiceLockWords = { _, _ in .keepSubset(keptIndices: [0, 1]) }
        try await dictate(controller)
        let written = await written()
        XCTAssertEqual(written, ["Ramble, everyone"])
        XCTAssertEqual(turned, 0)
    }

    /// Nothing of the take may stay, but the switch still turns, and it is never pasted.
    func testHistoryDeletedMeanwhileDoesNotPasteIt() async throws {
        let gate = Gate()
        let controller = makeController("Ramble, only me.")
        controller.filterVoiceLockWords = { _, _ in
            await gate.pass()
            return .passThrough(.profileNotReady)
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .transcribing }
        controller.deleteTakesLeftForRecovery()
        XCTAssertTrue(controller.isRunningTakeDeleted)
        await gate.open()
        try await until { controller.state == .idle }
        let written = await written()
        XCTAssertEqual(written, [])
        XCTAssertEqual(kept, [])
        XCTAssertEqual(turned, 1)
    }

    func testAnOrdinarySentenceWithTheSameWordsIsWritten() async throws {
        try await dictate(makeController("Ramble, everyone loves it."))
        let written = await written()
        XCTAssertEqual(written, ["Ramble, everyone loves it."])
        XCTAssertEqual(kept, ["Ramble, everyone loves it."])
        XCTAssertEqual(completed, 1)
        XCTAssertTrue(done.isEmpty)
    }

    /// "Ramble, only me." may be what somebody wants to do to a text they selected.
    func testAnInstructionForASelectionIsNotAsked() async throws {
        let controller = makeController("Ramble, only me.")
        controller.transformBeforeInsert = { _, _ in "Edited." }
        try await dictate(controller)
        let written = await written()
        XCTAssertEqual(written, ["Edited."])
        XCTAssertEqual(asked, [])
        XCTAssertTrue(done.isEmpty)
    }

    /// The page that tries something out shows every word.
    func testATakeThatIsOnlyTriedIsNotAsked() async throws {
        let controller = makeController("Ramble, only me.")
        controller.isOnlyTried = { _ in true }
        try await dictate(controller)
        let written = await written()
        XCTAssertEqual(written, ["Ramble, only me."])
        XCTAssertEqual(asked, [])
        XCTAssertTrue(done.isEmpty)
    }

    /// Voice Lock left all of it out: it wasn't the person who said it.
    func testWhatVoiceLockLeftOutIsNotAsked() async throws {
        let controller = makeController("Ramble, everyone.")
        controller.filterVoiceLockWords = { _, _ in .suppressAll(score: 0) }
        try await dictate(controller)
        XCTAssertEqual(asked, [])
        XCTAssertTrue(done.isEmpty)
    }

    /// A whisper beside others is often blank at first, and the second reading writes it.
    func testAWhisperThatOnlyTheSecondReadingWroteIsAsked() async throws {
        let controller = makeController("", usedLock: true)
        let steps = [
            WhisperMode.Step(spokenLong: 0.22, whisperedLong: 0.4, loudness: 0.2, isVoiced: true),
            WhisperMode.Step(spokenLong: 0.14, whisperedLong: 0.4, loudness: 0.8, isVoiced: true),
        ]
        var source = SecondEarSource(
            taught: [], readers: [.english: { _, _ in "Ramble, only me." }], isEnglish: { _ in true }
        )
        source.limit = { _ in .seconds(5) }
        source.whisperVoice = { _ in
            LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps, spokenWholeSimilarity: 0.25)
        }
        controller.secondEar = { source }
        try await dictate(controller)
        try await until { !done.isEmpty }
        XCTAssertEqual(done.map(\.what), [.onlyMe])
        XCTAssertEqual(asked.last, "Ramble, only me.")
        let written = await written()
        XCTAssertEqual(written, [])
        XCTAssertEqual(kept, [])
    }

    /// Escape takes the sentence back like any other.
    func testATakeThatWasCancelledCarriesNothingOut() async throws {
        let gate = Gate()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in
                await gate.pass()
                return ASRResult(text: "Ramble, only me.", audioDuration: 2, processingDuration: 0.05)
            },
            inserter: inserter, overlay: overlay, sounds: FakeSounds()
        )
        controller.isForRamble = { [weak self] _, _ in
            ForRamble(what: .onlyMe, isByThePerson: { _ in true }, carryOut: { true }, whenOver: {
                self?.done.append((.onlyMe, .idle))
            }, whenNotSure: {})
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        controller.stop()
        try await until { controller.state == .transcribing }
        controller.cancel()
        await gate.open()
        try await until { controller.state == .idle }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(done.isEmpty)
    }
}
