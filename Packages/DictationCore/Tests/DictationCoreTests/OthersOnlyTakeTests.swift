import XCTest
@testable import DictationCore

/// A take in which only others talk, from the key to History.
@MainActor
final class OthersOnlyTakeTests: XCTestCase {
    private var inserter: FakeInserter!
    private var archived: [(text: String, leftOutByLock: Bool)] = []
    private var leftOut: [Duration] = []
    private var asked: [String] = []

    /// 6.4 s, 40 dB under full scale.
    private nonisolated static let sound = [Float](repeating: 0.01, count: 80 * 1_280)

    private actor Capture: AudioCapturing {
        let isJoined: Bool, sound: [Float]
        private let file = URL(fileURLWithPath: "/tmp/others-only-test.wav")

        init(isJoined: Bool, sound: [Float]) { (self.isJoined, self.sound) = (isJoined, sound) }

        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 6.4) }
        func takeBufferedSamples() async -> [Float]? { sound }
        func freezeRecording() async throws -> CapturedRecording {
            var recording = CapturedRecording(url: file, duration: 6.4, samples: sound)
            recording.holdsSeveralMicrophones = isJoined
            return recording
        }
        func abortRecording() async {}
    }

    private func take(
        like likeness: Float, own: Double?, level: Double? = -6, levelIsSlow: Bool = false,
        hears words: String = "the numbers for next week", knowsWhisper: Bool = true, isEnglish: Bool = true,
        isJoined: Bool = false, sound: [Float] = OthersOnlyTakeTests.sound, strangerAlone: Bool = false,
        prepare: (DictationController) -> Void = { _ in }
    ) async throws {
        let capture = Capture(isJoined: isJoined, sound: sound)
        inserter = FakeInserter()
        (archived, leftOut, asked) = ([], [], [])
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 6.4, processingDuration: 0.05) },
            transcribeSamples: { _ in
                ASRResult(text: words, audioDuration: 6.4, processingDuration: 0.05,
                          usedSpeakerConditioning: true, strangerAlone: strangerAlone)
            },
            readSamples: { _ in sound },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() },
            recoveryForegroundGrace: .seconds(20)
        )
        let steps = Array(repeating: WhisperMode.Step(
            spokenLong: likeness, whisperedLong: 0.1, loudness: 0, isVoiced: true
        ), count: 80)
        var source = SecondEarSource(
            taught: [], readers: [.english: { _, _ in nil }, .russian: { _, _ in nil }], isEnglish: { _ in isEnglish }
        )
        source.limit = { _ in .seconds(5) }
        let rows: [Float] = (0..<80).flatMap { _ in [0, likeness, 0, 1] }
        if knowsWhisper {
            source.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: rows, whisperSteps: steps) }
        } else {
            source.leadingEnglish = LeadingEnglishSource(
                voice: { _ in LeadingEarSource.Voice(mark: [], lock: rows) },
                hearAhead: { _, _ in }, read: { _, _, _ in nil }
            )
        }
        controller.secondEar = { source }
        controller.takeMicrophone = { "desk" }
        controller.voiceSampleDate = { _ in Date(timeIntervalSince1970: 1_000) }
        controller.inputLevel = {
            // The system gives no answer before the take is over.
            if levelIsSlow { try? await Task.sleep(for: .seconds(600)) }
            return level
        }
        controller.ownLoudness = { [weak self] in self?.asked.append("\($0) \($1)"); return own }
        controller.onOthersOnly = { [weak self] in self?.leftOut.append($0) }
        controller.onTakeFinished = { [weak self] text, _, _, leftOutByLock, _ in
            self?.archived.append((text, leftOutByLock))
            return true
        }
        prepare(controller)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await waitUntil { controller.state == .listening }
        controller.stop()
        try await waitUntil { controller.state == .idle }
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(60)
        while !predicate(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(predicate())
    }

    func testNothingOfOthersIsWrittenAndTheTakeStaysInHistory() async throws {
        try await take(like: 0.2, own: -20)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [])
        XCTAssertEqual(archived.count, 1, "it can be read again there")
        XCTAssertEqual(archived.first?.text, "")
        XCTAssertEqual(archived.first?.leftOutByLock, true)
        XCTAssertEqual(leftOut, [.seconds(6.4)], "the journal counts it")
    }

    func testAStrangerAlsoCaughtByLoudnessDoesNotStartAnUnlockedWhisperRetry() async throws {
        try await take(like: 0.2, own: -20, strangerAlone: true) {
            $0.onBlankTake = { _ in XCTFail("A recognized stranger is not a blank whisper") }
        }
        XCTAssertEqual(leftOut, [.seconds(6.4)])
        XCTAssertEqual(archived.map(\.text), [""])
        XCTAssertEqual(archived.first?.leftOutByLock, true)
    }

    /// A colleague's whisper beside a silent person. What Ramble has just called others' doesn't go in as a whisper
    /// that it can't tell from theirs, but waits for a click.
    func testTheWhisperOfOthersDoesNotGoInUnasked() async throws {
        let whisper = BlankWhisperTests.sound(breath: 0.01, voice: 0), long = whisper + whisper.prefix(80 * 1_280 - whisper.count)
        for (own, pasted) in [(-20.0, 0), (-60, 1)] {
            try await take(like: 0.17, own: own, knowsWhisper: false, sound: long) {
                $0.readWithoutVoiceLock = { _, _ in "the numbers for next week" }
                $0.signsOfOneMicrophone = { _ in AimSigns([0, 1, 0, 0, 0, 0]) }
            }
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted.count, pasted)
            XCTAssertEqual(leftOut.count, 1 - pasted)
            XCTAssertEqual(archived.count, 1)
        }
    }

    /// Words that were called others' in a soft take. The notice says that a voice was heard.
    func testASoftVoiceOfOthersIsNotCalledTooQuiet() async throws {
        let soft = Self.sound.map { $0 / 2 }
        var notices: [DictationNotice] = []
        try await take(like: 0.2, own: -20, sound: soft) { $0.onNotice = { notices.append($0) } }
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [])
        XCTAssertEqual(leftOut.count, 1)
        XCTAssertEqual(notices.map(\.topic), [.notYou])
    }

    func testWithoutAWhisperLessonItIsSoForEnglishWords() async throws {
        try await take(like: 0.17, own: -20, knowsWhisper: false)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [])
        XCTAssertEqual(archived.first?.leftOutByLock, true)

        try await take(like: 0.17, own: -20, hears: "цифры на следующую неделю", knowsWhisper: false, isEnglish: false)
        let russian = await inserter.insertedTexts
        XCTAssertEqual(russian.count, 1)
    }

    func testThePersonIsWrittenAsBefore() async throws {
        for (likeness, own, why) in [
            (Float(0.3), Double?(-20), "like them"), (0.2, -35, "as loud as they speak"),
            (0.2, nil, "a loudness that isn't known"),
        ] {
            try await take(like: likeness, own: own)
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted.count, 1, why)
            XCTAssertEqual(leftOut, [], why)
            XCTAssertEqual(asked, ["desk -6.0"], "once a take")
        }
    }

    /// One microphone heard the lesson. Joined, three are softer than that one.
    func testAJoinedSoundIsHeldAgainstNoLesson() async throws {
        try await take(like: 0.2, own: -20, isJoined: true)
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(leftOut, [])
    }

    func testNoTakeWaitsForTheInputLevel() async throws {
        for (level, isSlow) in [(Double?.none, false), (-6, true)] {
            try await take(like: 0.2, own: -20, level: level, levelIsSlow: isSlow)
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted.count, 1, "nothing is taken away then")
            XCTAssertEqual(asked, [])
        }
    }
}
