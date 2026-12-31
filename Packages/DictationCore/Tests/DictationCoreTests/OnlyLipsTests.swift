@testable import DictationCore
import XCTest

/// A dictation that nobody heard: where the mouth spoke, the best that Ramble has is written at once.
@MainActor
final class OnlyLipsTests: XCTestCase {
    private nonisolated static let guess = "send the blue folder to the printer"
    /// What the reader makes of a mouth that listens or chews.
    private nonisolated static let circles = "okay okay okay okay okay"

    func testOneOrTwoWordsAndAnUnsureReaderAreNoGuess() {
        func isSure(_ sentence: String, _ sureness: Double) -> Bool {
            OnlyLips.isSure(LipReading(sentence: sentence, sureness: sureness) { _ in nil })
        }
        XCTAssertTrue(isSure("call him tomorrow", -0.32))
        XCTAssertFalse(isSure("call him tomorrow", -0.33))
        XCTAssertFalse(isSure("call him", -0.01))
        XCTAssertFalse(OnlyLips.isSure(LipReading(sentence: Self.guess) { _ in nil }), "a reader that doesn't say how sure it is")
    }

    /// An ear that isn't sure whose words it has, or whether they are words at all, and a mouth that says the same.
    func testAnEarKnowsTheWordsBetterWhereTheLipsSayTheSame() {
        func written(_ sureness: Double, _ heard: String?) -> String? {
            OnlyLips.sentence(LipReading(sentence: Self.guess, sureness: sureness) { _ in nil }, besides: .init(text: heard))
        }
        let heard = "Send the blue folder to the painter."
        XCTAssertEqual(written(-0.2, heard), heard)
        XCTAssertEqual(written(-0.6, heard), heard, "they agree, so neither of them has to be sure")
        XCTAssertEqual(written(-0.2, "Thank you for watching."), Self.guess)
        XCTAssertEqual(written(-0.6, "Thank you for watching."), Self.guess, "it may be a colleague's, and the mouth spoke")
        XCTAssertNil(written(-0.7, "Thank you for watching."))
        XCTAssertEqual(written(-0.2, nil), Self.guess)
        XCTAssertNil(OnlyLips.sentence(LipReading(sentence: "okay", sureness: -0.6) { _ in nil }, besides: .init(text: "Okay.")))
    }

    /// The question is whether somebody spoke. How sure the reader is of the words says less.
    func testAMouthThatSpokeIsWrittenWhereEnglishIsExpected() {
        func written(_ sureness: Double, _ sentence: String = Self.guess, afterRussian: Bool = false) -> String? {
            OnlyLips.sentence(LipReading(sentence: sentence, sureness: sureness) { _ in nil }, besides: .init(expectsEnglish: !afterRussian))
        }
        XCTAssertEqual(written(-0.65), Self.guess)
        XCTAssertNil(written(-0.66), "a mouth that laughs or coughs")
        for still in [Self.circles, "thank you", "yeah yeah thank you thank you thank you", "i know i know i know i know"] {
            XCTAssertNil(written(-0.4, still), still)
        }
        XCTAssertEqual(written(-0.6, "call him tomorrow"), "call him tomorrow")
        XCTAssertNil(written(-0.33, afterRussian: true), "it reads English off every mouth")
        XCTAssertEqual(written(-0.32, afterRussian: true), Self.guess)
        // Somebody else spoke aloud at this Mac.
        let refused = OnlyLips.Ear(words: [.init(text: "Something", certainty: 0.9, start: 0, end: 1)], refusedAVoice: true)
        XCTAssertNil(OnlyLips.sentence(LipReading(sentence: Self.guess, sureness: -0.33) { _ in nil }, besides: refused))
    }

    /// An ear knows more words than unsure lips. But beside people who talk it may have heard them.
    func testAWeakGuessOfAnEarBeatsUnsureLips() {
        func written(
            _ heard: String, _ text: String? = nil, says: String = Self.guess, sureness: Double = -0.5, isOne: Bool = true, afterRussian: Bool = false
        ) -> String? {
            var ear = OnlyLips.Ear(
                text: text, words: heard.split(separator: " ").map { .init(text: String($0), certainty: 0.2, start: 0, end: 1) }, expectsEnglish: !afterRussian
            )
            ear.heardOneWhisper = isOne
            return OnlyLips.sentence(LipReading(sentence: says, sureness: sureness) { _ in nil }, besides: ear)
        }
        let heard = "Meet me by the river after seven"
        XCTAssertEqual(written(heard), heard)
        XCTAssertEqual(written(heard, sureness: -0.32), Self.guess, "lips that are sure know better than a guess")
        XCTAssertEqual(written(heard, isOne: false), Self.guess)
        XCTAssertEqual(written(heard, says: "meet and the riverside", isOne: false), heard, "a little like it")
        XCTAssertNil(written(heard, sureness: -0.7), "nobody saw the mouth speak")
        for noise in ["you", "Thank you.", "Thank you. Thank you. Thank you.", ""] { XCTAssertEqual(written(noise), Self.guess, noise) }
        XCTAssertEqual(written("", "Bring the papers tomorrow."), "Bring the papers tomorrow.")
        // A whisper in another language, read without Voice Lock.
        XCTAssertEqual(written("", "Встретимся завтра у реки", afterRussian: true), "Встретимся завтра у реки")
        XCTAssertNil(written("", afterRussian: true))
        // The English model writes English for that one, too, and doubts it.
        XCTAssertEqual(written(heard, "Встретимся завтра у реки", afterRussian: true), "Встретимся завтра у реки")
        XCTAssertNil(written(heard, afterRussian: true))
    }

    /// An ear that is certain of a whisper only needs a mouth that moved. The two may have little in common then.
    func testACertainWhisperNeedsAMouthThatMoved() {
        let words = "Meet me by the river after seven".split(separator: " ").map(String.init)
        func written(
            _ sureness: Double, certainty: Double = 0.6, whisper: Double = 0.1, count: Int = 7, says: String = Self.guess, afterRussian: Bool = false,
            ofThree: Bool = false
        ) -> String? {
            let signs = AimSigns([whisper / 2, whisper / 2, 0.9 - whisper, 0, 0.1, 0])
            return OnlyLips.sentence(LipReading(sentence: says, sureness: sureness) { _ in nil }, besides: .init(
                words: words.prefix(count).enumerated().map { .init(text: $1, certainty: $0 < 3 ? 0.1 : certainty, start: 0, end: 1) },
                signs: ofThree ? signs : signs?.ofOneMicrophone, expectsEnglish: !afterRussian
            ))
        }
        let heard = words.joined(separator: " ")
        XCTAssertEqual(written(-0.65), heard, "the one in the middle decides")
        XCTAssertNil(written(-0.66), "a mouth that listens")
        XCTAssertNil(written(-0.4, says: Self.circles), "or chews")
        XCTAssertEqual(written(-0.9, says: "me and my river after"), heard, "it said nearly that")
        XCTAssertEqual(written(-0.32), Self.guess, "it is sure of something else")
        XCTAssertEqual(written(-0.65, certainty: 0.59), Self.guess)
        XCTAssertEqual(written(-0.65, whisper: 0.09), Self.guess, "a colleague who talks is heard with certainty, too")
        // Three microphones say a little of everything beside a colleague who talks.
        XCTAssertEqual(written(-0.65, ofThree: true), Self.guess)
        XCTAssertNil(written(-0.66, ofThree: true))
        XCTAssertEqual(written(-0.65, whisper: 0.5, ofThree: true), heard)
        XCTAssertEqual(written(-0.65, count: 2), Self.guess)
        XCTAssertNil(written(-0.65, certainty: 0.79, afterRussian: true), "it writes English for a Russian whisper, too, and doubts it")
        XCTAssertEqual(written(-0.65, certainty: 0.8, afterRussian: true), heard)
        XCTAssertNil(OnlyLips.sentence(LipReading(sentence: Self.guess, sureness: -0.7) { _ in nil }, besides: .init()))
    }

    // MARK: - In a dictation

    /// A Mac's microphone in a still room: all zeros, or the evenness of the room.
    private actor Microphone: AudioCapturing {
        private let file = URL.temporaryDirectory.appending(path: "without-a-sound-\(UUID().uuidString).wav")
        private let samples: [Float], seconds: Double, signs: AimSigns?, lost: Duration?
        init(samples: [Float], seconds: Double, signs: AimSigns?, lost: Duration? = nil) {
            (self.samples, self.seconds, self.signs, self.lost) = (samples, seconds, signs, lost)
        }
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, seconds) }
        func freezeRecording() async throws -> CapturedRecording {
            var recording = CapturedRecording(url: file, duration: seconds, samples: samples, lostAudio: lost)
            recording.aimSigns = signs
            return recording
        }
        func abortRecording() async {}
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var times = 0
        var count: Int { lock.withLock { times } }
        func add() { lock.withLock { times += 1 } }
        private var stopped = false
        /// Whether somebody stopped the reader.
        var isStopped: Bool {
            get { lock.withLock { stopped } }
            set { lock.withLock { stopped = newValue } }
        }
    }

    private struct Film: LipCameraCapturing, LipCameraTake, LipPieceJoining, LipAcousticClassifying {
        var sessionID = DictationSessionID()
        var start = 0.0
        /// The first pictures without a face, of a hundred.
        var hidden = 0
        /// When the camera gave its first picture, in seconds after the sound began, and how long that sound is.
        var opens = 0.0, seconds = 4.0
        /// Only every so many of its 25 pictures a second came.
        var each = 1
        var faceObservation: EyesFaceObservation? = nil
        var says = OnlyLipsTests.guess
        var sureness = -0.2
        var asked = Asked()
        var reading: @Sendable () async -> Void = {}
        var isReady: Bool { true }
        var cuts: AsyncStream<LipCutFrame> { AsyncStream { $0.finish() } }
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            var take = self
            (take.sessionID, take.start) = (session, audioStartTimestamp)
            return take
        }
        func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
            let crop = [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop), first = audioEndTimestamp - seconds
            return LipCutTakeSnapshot(
                cameraUID: "one", audioStartTimestamp: first, audioEndTimestamp: audioEndTimestamp,
                cuts: stride(from: 0, to: Int(seconds * 25), by: each).filter { Double($0) / 25 >= opens }.map {
                    let time = first + Double($0) / 25
                    return $0 < hidden
                        ? .unseen(at: time)
                        : .init(timestampSeconds: time, lip: crop, face: crop, faceSeen: true, faceObservation: faceObservation)
                }
            )
        }
        func cancel() async {}
        func cancelAll() {}
        func classify(samples _: [Float], sampleRate _: Int) -> LipReadingPolicy.AcousticCondition { .quiet }
        func joinPiece(_: LipPieceJoinRequest) async throws -> LipPieceJoinResult? { nil }
        func look(_: LipLookRequest) async -> LipReading? {
            asked.add()
            await reading()
            // The real one is done with a take that it was told to stop.
            guard !Task.isCancelled, !asked.isStopped else {
                asked.isStopped = true
                return nil
            }
            return LipReading(sentence: says, sureness: sureness) { [says] sentences in
                sentences.map { text in Array(repeating: text == says ? -0.1 : -4, count: text.split(separator: " ").count + 1) }
            }
        }
    }

    private struct Take {
        var typed: [String] = []
        var finished: [FinishedTake] = []
        var notices: [DictationNotice] = []
        var reports: [LipsReport.Outcome] = []
        var lessons = 0
        var unheard: [Unheard] = []
        /// What Rewrite was asked, and what waits for a click after the take.
        var rewritten: [String] = [], instruction: String?, recovery: String?
        /// How often the app was told that words are in which nobody heard.
        var unsure = 0

        /// What went in, however it was written.
        var words: [String] { typed.map { $0.lowercased().filter { $0 != "." } } }
        /// It went in like every other dictation, and stands in History. Nothing learns from it.
        func wasWritten(_ sentence: String = OnlyLipsTests.guess) -> Bool {
            words == [sentence] && notices.isEmpty && unsure == 1 && lessons == 0 && finished.count == 1
                && finished.allSatisfy { $0.holdReason == nil && !$0.isOtherVoice && $0.leftOutByLock && !$0.mayTeachLips && $0.text == typed.first }
        }
    }

    private nonisolated static let room: [Float] = (0..<64_000).map { 0.0004 * sin(Float($0) * 1.7) }

    private func dictate(
        _ film: Film, heard: String = "", isLocked: Bool = true, isOn: Bool = true, withCamera: Bool = true, samples: [Float] = room, seconds: Double = 4,
        signs: [Double]? = nil, ofOne: [Double]? = nil, expectsEnglish: Bool = true, matcher: (any LipVoiceMatching)? = nil, clock: any LipDeadlineClock = HandClock(),
        rewrites: Bool = false, knowsMouth: Bool = false, english: [TwoReaders.Word] = [], englishTakes: Duration = .zero,
        lock: VoiceLockWordFilterResult? = nil, unlocked: String? = nil, like: Float? = nil, lost: Duration? = nil,
        answering: TargetApplication? = nil,
        whileWriting: (@MainActor (DictationController) async throws -> Void)? = nil
    ) async throws -> Take {
        let inserter = FakeInserter(), overlay = FakeOverlay()
        let controller = DictationController(
            capture: Microphone(samples: samples, seconds: seconds, signs: signs.flatMap { AimSigns($0) }, lost: lost),
            transcribe: { _ in ASRResult(text: heard, audioDuration: seconds, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: heard, audioDuration: seconds, processingDuration: 0, usedSpeakerConditioning: isLocked)
            },
            inserter: inserter, overlay: overlay, sounds: FakeSounds(),
            disposer: RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 }),
            recoveryForegroundGrace: .seconds(20)
        )
        var out = Take()
        controller.onFinishedTake = { out.finished.append($0); return true }
        controller.onNotice = { out.notices.append($0) }
        controller.onLipsReport = { out.reports.append($0.outcome) }
        controller.onTakeFinishedAudio = { _, _, _ in out.lessons += 1 }
        controller.readsLipsWithoutASound = { isOn }
        if let lock { controller.filterVoiceLockWords = { _, _ in lock } }
        if let unlocked { controller.readWithoutVoiceLock = { _, _ in unlocked } }
        if let like { controller.voiceMarksForLostWords = { _ in LeadingEarSource.Voice(mark: [1], lock: [], spokenWholeSimilarity: like) } }
        controller.onUnsureWordsWritten = { _, _ in out.unsure += 1 }
        controller.explainSilence = { _, unheard in
            out.unheard.append(unheard)
            return nil
        }
        let known = LipTakeCoordinator(knowsMouth: true)
        if withCamera { controller.lipReading = {
            var source = LipReadingSource(
                config: .init(isSwitchOn: true, developerModelPath: "/tmp/lips.gguf", isModelFilePresent: true, isPlatformSupported: true),
                camera: film, joiner: film, acoustics: film, isVoiceLockOn: { true }, coordinator: knowsMouth ? known : nil, voiceMatcher: matcher
            )
            source.deadlineClock = clock
            return source
        } }
        if let ofOne { controller.signsOfOneMicrophone = { _ in AimSigns(ofOne) } }
        if signs != nil || ofOne != nil {
            // An English model that hears nothing either, and the ears that ask the lips beside it.
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.sureEnglish = { _ in
                try? await Task.sleep(for: englishTakes)
                return english
            }
            ear.lipListeners = LipListeners(judge: { sentences, _ in
                knowsMouth ? sentences.map { .init(chances: [-0.1], written: $0) } : nil
            }, likeness: { _ in [0.1] })
            controller.secondEar = { ear }
            (controller.expectsEnglish, controller.takeClock) = (expectsEnglish, clock)
        }
        if rewrites {
            controller.transformBeforeInsert = { text, _ in
                out.rewritten.append(text)
                return "Blue."
            }
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        let released = ContinuousClock.now
        if let answering {
            XCTAssertTrue(controller.answer(answering))
            controller.stopHandsFree()
        } else {
            controller.stop(releasedAt: released, pressedAt: released - .seconds(seconds))
        }
        try await whileWriting?(controller)
        for _ in 0..<20_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)
        out.typed = await inserter.insertedTexts
        (out.instruction, out.recovery) = (controller.pendingEditInstruction, controller.pendingRecovery?.text)
        return out
    }

    /// In a still room, in one that is dead silent for the microphone, and beside a colleague
    /// whose words Voice Lock took out.
    func testWhatTheLipsSaidIsWrittenAtOnce() async throws {
        for (samples, locked) in [(Self.room, true), (Self.room, false), ([Float](repeating: 0, count: 64_000), true)] {
            let film = Film()
            let out = try await dictate(film, isLocked: locked, samples: samples)
            XCTAssertEqual(film.asked.count, 1)
            XCTAssertTrue(out.wasWritten(), "\(out)")
            XCTAssertEqual(out.reports.last, .onlyLips)
        }
    }

    /// Three whispers of 29 December that ended without a word, each at another door: the small network heard
    /// nobody, it heard a whisper after a dictation in another language, and with one microphone it couldn't
    /// say. A mouth that speaks opens all of them, and one that doesn't none.
    func testEveryDoorThatClosesLeadsToTheLips() async throws {
        let nobody = [0.0, 0, 0, 0, 1, 0], whisper = [1.0, 0, 0, 0, 0, 0], unsure = [TwoReaders.Word(text: "Send", certainty: 0.2, start: 0, end: 1)]
        for (name, signs, ofOne, expectsEnglish) in [
            ("nobody spoke", nobody, nil, true), ("nobody spoke, after Russian", nobody, nil, false),
            ("another language", whisper, nil, false), ("not aimed", nil, [0.2, 0, 0.1, 0, 0.7, 0], true),
            ("spoken aloud", [0, 0, 1, 0, 0, 0], nil, true),
        ] as [(String, [Double]?, [Double]?, Bool)] {
            for sound in [Self.room, BlankWhisperTests.sound(breath: 0.01, voice: 0), BlankWhisperTests.sound(breath: 0.01, voice: 0.05)] {
                let film = Film(), out = try await dictate(
                    film, samples: sound, signs: signs, ofOne: ofOne, expectsEnglish: expectsEnglish, english: unsure
                )
                XCTAssertTrue(out.wasWritten(), "\(name): \(out)")
                XCTAssertEqual(out.reports.last, .onlyLips, name)
                XCTAssertEqual(film.asked.count, 1, "\(name): read once")
                for still in [Film(sureness: -0.7), Film(says: Self.circles), Film(hidden: 100)] {
                    let nothing = try await dictate(still, samples: sound, signs: signs, ofOne: ofOne, expectsEnglish: expectsEnglish, english: unsure)
                    XCTAssertEqual(nothing.typed, [], name)
                    XCTAssertEqual(nothing.unsure, 0, name)
                }
            }
        }
    }

    /// The whisper is too soft for Voice Lock, and the English model hears it when it is turned up.
    func testTheEarsWordsAreWrittenWhereTheLipsSayThem() async throws {
        let heard = "Send the blue folder to the painter".split(separator: " ").enumerated().map {
            TwoReaders.Word(text: String($1), certainty: 0.5, start: Double($0) / 2, end: Double($0) / 2 + 0.4)
        }
        for sureness in [-0.2, -0.6] {
            let out = try await dictate(Film(sureness: sureness), signs: [0, 0, 0, 0, 1, 0], english: heard)
            XCTAssertTrue(out.wasWritten("send the blue folder to the painter"), "\(out)")
        }
        let another = "Thank you all for watching this".split(separator: " ").map { TwoReaders.Word(text: String($0), certainty: 0.9, start: 0, end: 1) }
        let still = try await dictate(Film(sureness: -0.7), signs: [0, 0, 0, 0, 1, 0], english: another)
        XCTAssertEqual(still.typed, [], "it writes something for every room")
        let silent = try await dictate(Film(sureness: -0.6), signs: [0, 0, 0, 0, 1, 0], english: another)
        XCTAssertTrue(silent.wasWritten(), "the mouth spoke without a sound: \(silent)")
        let whispered = try await dictate(Film(sureness: -0.6), ofOne: [0.1, 0.05, 0, 0, 0.7, 0], english: another)
        XCTAssertTrue(whispered.wasWritten("thank you all for watching this"), "\(whispered)")
    }

    /// The small network heard a whisper, a colleague's or only the person's breath, so the lips
    /// were asked beside the English model first. That takes nothing from them: neither where they
    /// were too slow for it, nor where their mouth didn't make the sound.
    func testAWhisperInTheTakeLeavesTheLipsTheirGuess() async throws {
        struct AnotherMouth: LipVoiceMatching {
            func match(samples _: [Float], sampleRate _: Int, crops _: LipCropSequence, snapshot _: LipCutTakeSnapshot) async -> LipVoiceMatchGate.Signal? { nil }
        }
        for (signs, expectsEnglish) in [([1.0, 0, 0, 0, 0, 0], true), ([0, 1, 0, 0, 0, 0], true), ([1, 0, 0, 0, 0, 0], false)] {
            let clock = HandClock(), slow = Film(reading: {
                clock.advance(by: LipPatience.longest(for: 4))
                // Whoever waits for the clock goes first.
                try? await Task.sleep(for: .milliseconds(100))
            })
            let late = try await dictate(slow, signs: signs, expectsEnglish: expectsEnglish, clock: clock)
            XCTAssertTrue(late.wasWritten(), "\(signs) \(expectsEnglish)")
            XCTAssertEqual(late.reports.last, .onlyLips)
        }
        let film = Film()
        let others = try await dictate(film, signs: [1, 0, 0, 0, 0, 0], matcher: AnotherMouth())
        XCTAssertTrue(others.wasWritten())
        XCTAssertEqual(film.asked.count, 1)
        // Beside the ears half a face is enough. For a sentence of the lips alone it isn't.
        for hidden in [60, 30] {
            let unseen = try await dictate(Film(hidden: hidden), signs: [1, 0, 0, 0, 0, 0])
            XCTAssertEqual(unseen.typed, [], "\(hidden)")
            XCTAssertEqual(unseen.reports.last, .noFace, "\(hidden)")
        }
    }

    /// AirPods, or the lid closed: nothing was aimed. The network hears in one microphone, too, that
    /// somebody whispers, and then the lips are asked beside the ears.
    func testAWhisperOfOneMicrophoneAsksTheLipsToo() async throws {
        let whisper = [0.1, 0.05, 0.7, 0.15, 0, 0], heard = "Send the blue folder to the printer."
        XCTAssertEqual(AimSigns(whisper)?.isWhisper, false, "with three it would have to be surer")
        for (ofOne, isAsked, reason) in [
            (whisper, true, LipsReport.Outcome.noSay), ([0, 0, 0.9, 0.1, 0, 0], false, .spokenAloud), ([0.2, 0, 0.1, 0, 0.7, 0], false, .notAimed),
        ] {
            let film = Film()
            let out = try await dictate(film, heard: heard, isOn: false, ofOne: ofOne)
            XCTAssertEqual(film.asked.count, isAsked ? 1 : 0, "\(ofOne)")
            XCTAssertEqual(out.typed, [heard], "\(ofOne)")
            XCTAssertEqual(out.reports.last, reason, "\(ofOne)")
        }
        let film = Film()
        _ = try await dictate(film, heard: heard, isOn: false, withCamera: false, ofOne: whisper)
        XCTAssertEqual(film.asked.count, 0)
    }

    /// The network hears a colleague's voice and no whisper, and Voice Lock leaves nothing or the colleague's
    /// words. The lips of a mouth that is known are asked all the same (`SeenSpeaking`).
    func testAWhisperThatNobodyNoticedIsReadFromTheLips() async throws {
        let voice = [0, 0, 0.95, 0.05, 0, 0.0], nobody = [0.02, 0, 0.1, 0, 0.88, 0], colleague = "We went to the beach with all of them."
        for ofOne in [voice, nobody] {
            for heard in ["", colleague] {
                let film = Film(), out = try await dictate(film, heard: heard, isOn: false, ofOne: ofOne, knowsMouth: true)
                XCTAssertEqual(film.asked.count, 1, "read once")
                // Voice Lock heard nobody there. The lips are sure of it, so nobody is asked.
                XCTAssertEqual(out.words, [Self.guess], heard)
                XCTAssertEqual(out.finished.map(\.holdReason), [nil])
                XCTAssertEqual(out.unsure, heard.isEmpty ? 1 : 0)
                XCTAssertEqual(out.finished.map(\.mayTeachLips), [false])
                XCTAssertEqual(out.reports.last, .hadASay)
            }
        }
        // A mouth that is still, or says what was heard anyway.
        let still = try await dictate(Film(sureness: -0.6), heard: colleague, isOn: false, ofOne: voice, knowsMouth: true)
        XCTAssertEqual(still.typed, [colleague])
        XCTAssertEqual(still.reports.last, .spokenAloud)
        let same = try await dictate(Film(), heard: Self.guess, isOn: false, ofOne: voice, knowsMouth: true)
        XCTAssertEqual(same.typed.map { $0.lowercased().filter { $0 != "." } }, [Self.guess])
        // Alone in the room the lips aren't even begun with.
        let alone = Film()
        _ = try await dictate(alone, heard: colleague, isOn: false, ofOne: [0, 0, 0.05, 0.95, 0, 0], knowsMouth: true)
        XCTAssertEqual(alone.asked.count, 0)
    }

    /// A Mac that needed two seconds for the last ten can't read twenty in time. A film of four is asked for as ever.
    func testALongFilmThatCannotBeInTimeIsNotBegun() async {
        let film = Film(), coordinator = LipTakeCoordinator()
        let source = LipReadingSource(
            config: .init(isSwitchOn: true, developerModelPath: "/tmp/lips.gguf", isModelFilePresent: true, isPlatformSupported: true),
            camera: film, joiner: film, acoustics: film, isVoiceLockOn: { true }
        )
        func outcome(_ seconds: Int) async -> LipsReport.Outcome? {
            let crop = [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop), pictures = LipCutTakeSnapshot(
                cameraUID: "one", audioStartTimestamp: 0, audioEndTimestamp: Double(seconds),
                cuts: (0..<25 * seconds).map { .init(timestampSeconds: Double($0) / 25, lip: crop, face: crop, faceSeen: true) }
            )
            let read = await LipReadingCoordinator.look(
                at: { pictures }, whispered: [Float](repeating: 0.01, count: seconds * 16_000), usedVoiceLock: true, source: source,
                sessionID: DictationSessionID(), until: .now + .seconds(3), by: coordinator
            )
            return if case let .failure(why) = read { why } else { nil }
        }
        let first = await outcome(20)
        XCTAssertNil(first, "nobody knows yet how fast it is")
        XCTAssertNotNil(coordinator.pace.perSecond)
        coordinator.lipsTook(.seconds(2), for: 10, isDone: true)
        let long = await outcome(20)
        XCTAssertEqual(long, .tooLate)
        XCTAssertEqual(film.asked.count, 1)
        let short = await outcome(4)
        XCTAssertNil(short)
        XCTAssertLessThan(coordinator.pace.perSecond ?? 1, 0.2, "and the short one shows how fast it is now")
    }

    /// A guess made with no voice at all should stay local, as for Rewrite.
    func testQuestionDoesNotSendALipReadingWithNoSpeech() async throws {
        let reply = ReadyLatch<String>()
        var asker = TargetApplication(bundleIdentifier: nil, processIdentifier: 7, localizedName: "Question")
        asker.takesWords = { reply.resolve($0) }
        let out = try await dictate(Film(), samples: .init(repeating: 0, count: 64_000), answering: asker)
        XCTAssertNil(reply.currentValue)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.map(\.holdReason), [.onlyLips])
        XCTAssertEqual(out.finished.map { $0.text.lowercased() }, [Self.guess])
    }

    /// With Rewrite it would be an instruction. That never goes into the text itself.
    func testAGuessedInstructionIsNoTextToPaste() async throws {
        let out = try await dictate(Film(), rewrites: true)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.rewritten, [])
        XCTAssertNil(out.instruction)
        XCTAssertEqual(out.finished.map { $0.text.lowercased() }, [Self.guess], "it is in History")
        XCTAssertEqual(out.notices.map(\.topic), [.nothingRecognized])
        XCTAssertNil(out.recovery)
        XCTAssertEqual(out.notices.map(\.holdReason), [.onlyLips])
        XCTAssertEqual(out.notices.map(\.recoverableText), [nil])
        XCTAssertEqual(out.finished.map(\.holdReason), [.onlyLips])
    }

    /// The person wants their words, also where Ramble isn't sure of them.
    func testUnsureLipsAreWrittenOnlyWhereEnglishIsExpected() async throws {
        let film = Film(sureness: -0.6), out = try await dictate(film, signs: [0, 0, 0, 0, 1, 0])
        XCTAssertTrue(out.wasWritten(), "\(out)")
        XCTAssertEqual(out.reports.last, .onlyLips)
        let russian = try await dictate(film, signs: [0, 0, 0, 0, 1, 0], expectsEnglish: false)
        XCTAssertEqual(russian.typed, [])
        XCTAssertEqual(russian.reports.last, .notSure)
        // The whisper stands out from the room, and an ear guesses at it.
        let heard = "Meet me by the river after seven".split(separator: " ").map { TwoReaders.Word(text: String($0), certainty: 0.2, start: 0, end: 1) }
        let whispered = try await dictate(film, samples: BlankWhisperTests.sound(breath: 0.01, voice: 0), signs: [0, 0, 0, 0, 1, 0], english: heard)
        XCTAssertTrue(whispered.wasWritten("meet me by the river after seven"), "\(whispered)")
        // A colleague who talks softly has little pitch, too, but the network hears no whisper.
        let soft = try await dictate(film, samples: BlankWhisperTests.sound(breath: 0.01, voice: 0), signs: [0.09, 0, 0.9, 0, 0, 0], english: heard)
        XCTAssertTrue(soft.wasWritten(), "\(soft)")
    }

    func testWithoutASureGuessTheTakeEndsAsBefore() async throws {
        let usual = try await dictate(Film(), isOn: false)
        XCTAssertEqual(usual.finished.map(\.text), [""])
        for (film, reason) in [
            (Film(sureness: -0.7), LipsReport.Outcome.notSure), (Film(says: "you know"), .notSure), (Film(hidden: 25), .noFace),
        ] {
            let out = try await dictate(film)
            XCTAssertEqual(out.typed, [])
            XCTAssertEqual(out.finished.map(\.text), [""])
            XCTAssertEqual(out.finished.map(\.holdReason), [nil])
            XCTAssertEqual(out.notices.map(\.topic), usual.notices.map(\.topic))
            XCTAssertEqual(out.reports.last, reason)
            XCTAssertEqual(out.unheard, [reason == .notSure ? .refused : .tooQuiet], "words the lips weren't sure of weren't too quiet")
        }
    }

    /// A camera in the dark gives fewer pictures, and a busy Mac loses some. The times of the others stay right, so the lips are still asked. Where that brings
    /// nothing, nobody is told that they were too quiet or unclear.
    func testTooFewPicturesAreNamedAsTheReason() async throws {
        let read = try await dictate(Film(each: 3))
        XCTAssertTrue(read.wasWritten())
        for (film, reason) in [(Film(each: 3, sureness: -0.7), LipsReport.Outcome.notSure), (Film(each: 7), .noFace)] {
            let out = try await dictate(film)
            XCTAssertEqual(out.typed, [])
            XCTAssertEqual(out.reports.last, reason)
            XCTAssertEqual(out.unheard, [.tooFewPictures])
        }
        // Somebody spoke, and Voice Lock didn't know them.
        let voice = BlankWhisperTests.sound(breath: 0.01, voice: 0.05)
        let refused = try await dictate(Film(each: 3, sureness: -0.7), samples: voice)
        XCTAssertEqual(refused.notices.map(\.topic), [.notYou])
        // Low frame rate alongside another obstacle (such as two faces in the picture) must not blame the light.
        let twoFaces = EyesFaceObservation(faceCount: 2, centerX: 100, centerY: 100, size: 80, nextSize: 75)
        let crowded = try await dictate(Film(each: 3, faceObservation: twoFaces))
        XCTAssertEqual(crowded.typed, [])
        XCTAssertEqual(crowded.reports.last, .severalFaces)
        XCTAssertEqual(crowded.unheard, [.tooQuiet])
    }

    /// A camera needs a moment to open, and the person has begun by then.
    func testAShortTakeIsReadThoughTheCameraOpenedLate() async throws {
        for seconds in [2.0, 2.5, 3.0] {
            let film = Film(opens: 0.6, seconds: seconds)
            let out = try await dictate(film, samples: Array(Self.room.prefix(Int(seconds * 16_000))), seconds: seconds)
            XCTAssertTrue(out.wasWritten(), "\(seconds): \(out)")
            XCTAssertEqual(out.reports.last, .onlyLips)
            // Where an ear heard the words, too, theirs are written: they have the first one.
            let heard = "So " + Self.guess
            let both = try await dictate(film, samples: Array(Self.room.prefix(Int(seconds * 16_000))), seconds: seconds, signs: [0, 0, 0, 0, 1, 0], english: heard
                .split(separator: " ").map { TwoReaders.Word(text: String($0), certainty: 0.5, start: 0, end: 1) })
            XCTAssertEqual(both.words, [heard.lowercased()])
        }
        let late = try await dictate(Film(opens: 1.6, seconds: 2.5), samples: Array(Self.room.prefix(40_000)), seconds: 2.5)
        XCTAssertEqual(late.typed, [])
        XCTAssertEqual(late.reports.last, .noFace)
    }

    /// It was asleep, and took two seconds. Only the beginning is missing then, and nobody looked away.
    func testALongerTakeIsReadFromTheCamerasFirstPictureOn() async throws {
        for (seconds, opens) in [(3.0, 1.5), (4.0, 1.7), (4.0, 2.4)] {
            let film = Film(opens: opens, seconds: seconds), samples = Array(Self.room.prefix(Int(seconds * 16_000)))
            let out = try await dictate(film, samples: samples, seconds: seconds)
            XCTAssertTrue(out.wasWritten(), "\(seconds) \(opens): \(out)")
            XCTAssertEqual(out.reports.last, .onlyLips)
            // Beside a whisper half of the take has to show the face, so they are asked once more, alone.
            let whispered = try await dictate(film, samples: samples, seconds: seconds, signs: [0, 0, 0, 0, 1, 0])
            XCTAssertTrue(whispered.wasWritten(), "\(seconds) \(opens): \(whispered)")
        }
    }

    func testNobodyAsksThemWhereItIsOffOrSomebodyWasHeard() async throws {
        let off = Film()
        let without = try await dictate(off, isOn: false)
        XCTAssertEqual(off.asked.count, 0)
        XCTAssertEqual(without.reports.count, 1)

        let heard = Film()
        let out = try await dictate(heard, heard: "Send the green folder to Peter.")
        XCTAssertEqual(out.typed, ["Send the green folder to Peter."])
        XCTAssertFalse(out.reports.contains(.onlyLips) || out.reports.contains(.notSure))

        // A key that was only touched.
        let touched = Film()
        _ = try await dictate(touched, samples: Array(Self.room.prefix(8_000)), seconds: 0.5)
        XCTAssertEqual(touched.asked.count, 0)
    }

    func testTheReasonIsNamedOnlyWhereTheCameraSawThemAndNobodyWasLoud() async throws {
        let room = BlankWhisperTests.sound(breath: 0, voice: 0), loudRoom = BlankWhisperTests.sound(breath: 0, voice: 0, room: 0.05)
        for samples in [room, loudRoom] {
            let out = try await dictate(Film(), isOn: false, samples: samples)
            XCTAssertEqual(out.unheard, [.onlyLips])
            XCTAssertEqual(out.notices.map(\.topic), [.nothingRecognized])
            XCTAssertEqual(out.finished.map(\.wasTooQuiet), [true])
            XCTAssertEqual(out.finished.map(\.voiceWasRefused), [false])
        }
        let looksAway = try await dictate(Film(hidden: 60), isOn: false, samples: room)
        XCTAssertEqual(looksAway.unheard, [.tooQuiet])
        let withoutCamera = try await dictate(Film(), isOn: false, withCamera: false, samples: room)
        XCTAssertEqual(withoutCamera.unheard, [.tooQuiet])
        let onlyTheRoom = try await dictate(Film(), isOn: false, withCamera: false, samples: loudRoom)
        XCTAssertEqual(onlyTheRoom.unheard, [.other], "a microphone turned up hears more of the room, too")
        XCTAssertEqual(onlyTheRoom.finished.map(\.wasTooQuiet), [true])
        let colleague = try await dictate(Film(), isOn: false, samples: BlankWhisperTests.sound(breath: 0.01, voice: 0.05))
        XCTAssertEqual(colleague.notices.map(\.topic), [.notYou])
        XCTAssertEqual(colleague.finished.map(\.voiceWasRefused), [true])
    }

    /// Voice Lock refused a voice. Where the lips don't say anything it may have been the person's, and "Write it
    /// anyway" helps. Where they do, it was somebody else's.
    func testAVoiceThatWasRefusedKeepsItsOwnNoticeWhereTheLipsAreStill() async throws {
        let voice = BlankWhisperTests.sound(breath: 0.01, voice: 0.05)
        let still = try await dictate(Film(sureness: -0.7), samples: voice)
        XCTAssertEqual(still.finished.map(\.voiceWasRefused), [true])
        XCTAssertEqual(still.typed, [])
        XCTAssertEqual(still.notices.map(\.topic), [.notYou])
        // A colleague's words, and somebody else at this Mac, whose own words "Only me" keeps out. Where nobody can
        // tell the two apart, the refusal stands.
        let spoken: [(words: String, isWritten: Bool)] = [("We went to the beach with all of them", true), (Self.guess, false), ("", false)]
        for (words, isWritten) in spoken {
            let ear = words.split(separator: " ").map { TwoReaders.Word(text: String($0), certainty: 0.9, start: 0, end: 1) }
            let out = try await dictate(Film(), samples: voice, signs: [0, 0, 1, 0, 0, 0], english: ear)
            XCTAssertEqual(out.wasWritten(), isWritten, words)
            XCTAssertEqual(out.typed.isEmpty, !isWritten, words)
        }
    }

    /// Voice Lock had nothing to compare with. The words of whoever sits there are kept out with a warning, and lips
    /// that say the same don't tell whose they are.
    func testAVoiceThatNobodyCouldCheckIsNotLetInByItsOwnLips() async throws {
        let ear = Self.guess.split(separator: " ").map { TwoReaders.Word(text: String($0), certainty: 0.9, start: 0, end: 1) }
        let out = try await dictate(
            Film(), heard: Self.guess, isLocked: false, samples: BlankWhisperTests.sound(breath: 0.01, voice: 0.05),
            signs: [0, 0, 1, 0, 0, 0], english: ear, lock: .unavailable
        )
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.notices.map(\.kind), [.warning])
    }

    /// The person whispers while a film talks louder. The model without Voice Lock hears the film, and is certain. A
    /// mouth that moves says only that somebody whispered, not that these words are theirs.
    func testAWhisperLetsNoLouderVoiceIn() async throws {
        func dictated(
            _ film: Film, heard words: String, unlocked: String? = nil, in sound: [Float] = BlankWhisperTests.sound(breath: 0.01, voice: 0.05)
        ) async throws -> [String] {
            let ear = words.split(separator: " ").map { TwoReaders.Word(text: String($0), certainty: 0.9, start: 0, end: 1) }
            return try await dictate(
                film, samples: sound, signs: [0.8, 0, 0.1, 0, 0.1, -3], english: ear,
                unlocked: unlocked
            ).words
        }
        let film = "Meet me at the old pharmacy", nearly = "said the blue older the printer"
        for (unlocked, written) in [(nil, Self.guess), ("Send a blue one", "send a blue one")] {
            let louder = try await dictated(Film(sureness: -0.6), heard: film, unlocked: unlocked)
            XCTAssertEqual(louder, [written])
        }
        // Their own words, which the lips say nearly, and lips that are sure.
        let theirs = try await dictated(Film(says: nearly, sureness: -0.6), heard: Self.guess)
        XCTAssertEqual(theirs, [Self.guess])
        let sure = try await dictated(Film(), heard: film)
        XCTAssertEqual(sure, [Self.guess])
        // Many who talk at once look like a fan, and the network hears them.
        let crowd = try await dictated(Film(sureness: -0.6), heard: film, in: BlankWhisperTests.inTheHum(BlankWhisperTests.sound(breath: 0.01, voice: 0), hum: 0.01))
        XCTAssertEqual(crowd, [Self.guess])
    }

    func testAMicrophoneThatCutOutIsSaidHereToo() async throws {
        let out = try await dictate(Film(), lost: .milliseconds(700))
        XCTAssertEqual(out.words, [Self.guess])
        XCTAssertEqual(out.notices, [DictationNotice.microphoneGap(.milliseconds(700))])
        XCTAssertEqual(out.unsure, 0, "the warning needs the block")
    }

    /// Half whispered and half aloud, so soft that hardly anything of it reaches the usual loudness.
    private nonisolated static let softVoice = BlankWhisperTests.sound(breath: 0.002, voice: 0.01, room: 0.0001)
    /// A whisper that rises less over the room than its limit.
    private nonisolated static let lostInTheRoom = BlankWhisperTests.sound(breath: 0.0003, voice: 0, room: 0.001)
    /// The small network takes such a voice for nobody and isn't sure.
    private nonisolated static let doubted = [0, 0, 0.3, 0, 0.7, -1.0]

    /// The person's own soft whisper, on 30 December. No whisper for the network, nobody for Voice Lock, and the lips
    /// weren't sure either. Two doubts don't make a stranger: a take without a voice in it that is a little like the
    /// person goes in, and nobody is asked.
    func testTheirOwnSoftWhisperIsNotThrownAway() async throws {
        XCTAssertFalse(BlankWhisper.isOne(Self.lostInTheRoom))
        let unsure = Film(sureness: -0.7)
        for (film, camera, signs) in [
            (unsure, true, Self.doubted), (unsure, true, [0, 0, 0.1, 0, 0.9, -12]),
            (Film(says: Self.circles), true, Self.doubted), (Film(), false, Self.doubted),
        ] {
            let out = try await dictate(
                film, withCamera: camera, samples: Self.lostInTheRoom, signs: signs, unlocked: "Meet me at the old pharmacy", like: 0.16
            )
            XCTAssertTrue(out.wasWritten("meet me at the old pharmacy"), "\(out)")
            XCTAssertEqual(out.unsure, 1, "one click takes it back")
        }
    }

    /// Lips that say the same bring the ear's words in at once, and so does a mouth that spoke, whatever it said:
    /// whose voice it was is known a little, and the words of an ear are better.
    func testTheLipsBringTheirSoftVoiceIn() async throws {
        let nearly = "said the blue older the printer", other = "Meet me at the old pharmacy"
        for (film, unlocked) in [(Film(says: nearly, sureness: -0.7), Self.guess), (Film(sureness: -0.6), other)] {
            let out = try await dictate(film, samples: Self.softVoice, signs: Self.doubted, unlocked: unlocked, like: 0.3)
            XCTAssertTrue(out.wasWritten(unlocked.lowercased()), "\(out)")
            XCTAssertEqual(film.asked.count, 1)
        }
    }

    /// Somebody else who speaks softly while the person is silent, and a take with a voice in it that Voice Lock doesn't
    /// know. Nothing of it goes in. The words are in History, and the notice doesn't blame the microphone.
    func testASoftVoiceOfSomebodyElseStaysOut() async throws {
        let words = "Meet me at the old pharmacy", still = Film(sureness: -0.7)
        XCTAssertTrue(BlankWhisper.mayHoldAVoice(BlankWhisper.signs(of: Self.softVoice)))
        for (like, sound) in [
            (0.02, Self.lostInTheRoom), (0.14, Self.lostInTheRoom), (nil, Self.lostInTheRoom), (0.3, Self.softVoice),
        ] as [(Float?, [Float])] {
            let out = try await dictate(still, samples: sound, signs: Self.doubted, unlocked: words, like: like)
            XCTAssertEqual(out.typed, [])
            XCTAssertNil(out.recovery, "nobody is asked")
            XCTAssertEqual(out.finished.map(\.text), [words])
            XCTAssertEqual(out.finished.map(\.holdReason), [.veryQuietAmbiguous])
            XCTAssertEqual(out.finished.map(\.leftOutByLock), [true])
            XCTAssertEqual(out.notices.map(\.topic), [.notYou])
            XCTAssertEqual(out.unheard, [])
        }
        // Their words beside a mouth that spoke without a sound.
        let silent = try await dictate(Film(sureness: -0.6), samples: Self.softVoice, signs: Self.doubted, unlocked: words, like: 0.02)
        XCTAssertTrue(silent.wasWritten(), "\(silent)")
        // The network is sure that nobody sat there, or knew only one microphone.
        for (signs, one) in [([0, 0, 0, 0, 1, 0], nil), (nil, Self.doubted)] as [([Double]?, [Double]?)] {
            let out = try await dictate(still, samples: Self.softVoice, signs: signs, ofOne: one, unlocked: words, like: 0.3)
            XCTAssertEqual(out.typed, [])
            XCTAssertNil(out.recovery, "\(signs ?? [])")
        }
        // Where it wasn't soft, Voice Lock's word stands.
        let loud = try await dictate(still, samples: BlankWhisperTests.sound(breath: 0.01, voice: 0.05), signs: Self.doubted, unlocked: words, like: 0.3)
        XCTAssertNil(loud.recovery)
        XCTAssertEqual(loud.notices.map(\.topic), [.notYou])
    }

    /// Where no ear found a word it stays "too quiet".
    func testASoftVoiceWithoutWordsIsStillTooQuiet() async throws {
        let out = try await dictate(Film(), isOn: false, withCamera: false, samples: Self.softVoice, signs: Self.doubted, like: 0.3)
        XCTAssertEqual(out.unheard, [.tooQuiet])
        XCTAssertEqual(out.finished.map(\.wasTooQuiet), [true])
    }

    /// The three microphones hear a little of a whisper in a colleague's voice, too. While the person listens or
    /// chews, or where the colleague sits at this Mac, nothing of it is written.
    func testThreeMicrophonesTakeNoVoiceForAWhisper() async throws {
        func certain(_ words: String) -> [TwoReaders.Word] {
            words.split(separator: " ").map { .init(text: String($0), certainty: 0.9, start: 0, end: 1) }
        }
        let voice = BlankWhisperTests.sound(breath: 0.01, voice: 0.05), colleague = certain("We went to the beach with all of them")
        for whisper in [0.1, 0.4] {
            let signs = [whisper / 2, whisper / 2, 0.9 - whisper, 0, 0.1, 0]
            for sound in [voice, Self.room] {
                let film = Film(says: OnlyLipsTests.circles, sureness: -0.4)
                let listens = try await dictate(film, samples: sound, signs: signs, english: colleague)
                XCTAssertEqual(listens.typed, [], "\(whisper)")
            }
            let somebodyElse = try await dictate(Film(), samples: voice, signs: signs, english: certain(Self.guess))
            XCTAssertEqual(somebodyElse.typed, [], "\(whisper)")
            XCTAssertEqual(somebodyElse.notices.map(\.topic), [.notYou], "\(whisper)")
        }
    }

    /// The screen was locked while the lips were still read.
    func testACameraThatWasCalledOffBringsNoGuess() async throws {
        for signs in [nil, [1.0, 0, 0, 0, 0, 0]] {
            let film = Film(reading: { try? await Task.sleep(for: .milliseconds(200)) })
            let out = try await dictate(film, signs: signs) { controller in
                for _ in 0..<20_000 where film.asked.count == 0 { try await Task.sleep(for: .milliseconds(3)) }
                controller.cancelLipReadingCamera()
            }
            XCTAssertEqual(out.typed, [])
            XCTAssertEqual(out.unsure, 0)
            XCTAssertEqual(out.finished.map(\.holdReason), [nil], "\(signs ?? [])")
        }
    }

    func testTheNextDictationEndsTheirReading() async throws {
        let film = Film(reading: { try? await Task.sleep(for: .seconds(60)) })
        let began = ContinuousClock.now
        let out = try await dictate(film) { controller in
            for _ in 0..<20_000 where film.asked.count == 0 { try await Task.sleep(for: .milliseconds(3)) }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
            controller.cancel()
        }
        XCTAssertLessThan(began.duration(to: .now), .seconds(4))
        XCTAssertEqual(out.typed, [])
        XCTAssertFalse(out.finished.contains { $0.holdReason == .onlyLips })
    }

    /// The lips have answered, and only the English model still listens.
    func testTheNextDictationDoesNotWaitForTheEnglishModel() async throws {
        var keyIsUp = ContinuousClock.now
        let film = Film(), out = try await dictate(film, signs: [0, 0, 0, 0, 1, 0], englishTakes: .seconds(5)) { controller in
            for _ in 0..<20_000 where film.asked.count == 0 { try await Task.sleep(for: .milliseconds(3)) }
            try await Task.sleep(for: .milliseconds(300))
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
            controller.cancel()
            keyIsUp = .now
        }
        XCTAssertLessThan(keyIsUp.duration(to: .now), .seconds(2))
        XCTAssertEqual(out.typed, [])
    }

    /// The block says that the next dictation listens. "Undo" would hide it.
    func testNothingIsOfferedBackUnderTheNextDictation() async throws {
        let film = Film(), out = try await dictate(film) { controller in
            // The key goes down in the moment in which the words land.
            controller.onTextInserted = { [weak controller] _ in
                controller?.begin(handsFree: false, isEnabled: true, isModelReady: true)
            }
            for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
            controller.cancel()
        }
        XCTAssertEqual(out.words, [Self.guess])
        XCTAssertEqual(out.unsure, 0)
    }

    func testEscapeEndsTheirReading() async throws {
        let film = Film(reading: { try? await Task.sleep(for: .seconds(60)) })
        let out = try await dictate(film) { controller in
            for _ in 0..<20_000 where film.asked.count == 0 { try await Task.sleep(for: .milliseconds(3)) }
            controller.cancel()
        }
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.map(\.text), [])
    }

    func testACertainWhisperRejectsLoopingOutput() async throws {
        let loopingWords = String(repeating: "meet me at nine ", count: 6)
            .split(separator: " ")
            .map { TwoReaders.Word(text: String($0), certainty: 0.9, start: 0, end: 1) }
        let signs = AimSigns([0.25, 0.25, 0.4, 0, 0.1, 0])?.ofOneMicrophone
        let repeated = ["go", "go", "now"].map { TwoReaders.Word(text: $0, certainty: 0.9, start: 0, end: 1) }
        XCTAssertTrue(OnlyLips.Ear(words: repeated, signs: signs).isCertain)
        let written = OnlyLips.sentence(
            LipReading(sentence: Self.guess, sureness: -0.5) { _ in nil },
            besides: .init(words: loopingWords, signs: signs)
        )
        XCTAssertEqual(written, Self.guess)

        let film = Film(sureness: -0.5)
        let out = try await dictate(film, signs: [0.3, 0.3, 0.3, 0, 0.1, 0], english: loopingWords)
        XCTAssertFalse(EnglishEyesRule.loops(out.typed.first ?? ""), "looping whisper must not be pasted: \(out.typed)")
        XCTAssertEqual(out.words, [Self.guess])
    }
}
