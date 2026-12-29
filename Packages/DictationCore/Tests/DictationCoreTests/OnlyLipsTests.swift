@testable import DictationCore
import XCTest

/// A dictation without a sound: the lips' guess waits for a click, or nothing comes of it.
@MainActor
final class OnlyLipsTests: XCTestCase {
    private nonisolated static let guess = "send the blue folder to the printer"

    func testOneOrTwoWordsAndAnUnsureReaderAreNoGuess() {
        func isSure(_ sentence: String, _ sureness: Double) -> Bool {
            OnlyLips.isSure(LipReading(sentence: sentence, sureness: sureness) { _ in nil })
        }
        XCTAssertTrue(isSure("call him tomorrow", -0.32))
        XCTAssertFalse(isSure("call him tomorrow", -0.33))
        XCTAssertFalse(isSure("call him", -0.01))
        XCTAssertFalse(OnlyLips.isSure(LipReading(sentence: Self.guess) { _ in nil }), "a reader that doesn't say how sure it is")
    }

    // MARK: - In a dictation

    /// A Mac's microphone in a still room: all zeros, or the evenness of the room.
    private actor Microphone: AudioCapturing {
        private let file = URL.temporaryDirectory.appending(path: "without-a-sound-\(UUID().uuidString).wav")
        private let samples: [Float], seconds: Double, signs: AimSigns?
        init(samples: [Float], seconds: Double, signs: AimSigns?) { (self.samples, self.seconds, self.signs) = (samples, seconds, signs) }
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, seconds) }
        func freezeRecording() async throws -> CapturedRecording {
            var recording = CapturedRecording(url: file, duration: seconds, samples: samples)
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
            let crop = [UInt8](repeating: 9, count: LipCutFrame.pixelsPerCrop), first = audioEndTimestamp - 4
            return LipCutTakeSnapshot(
                cameraUID: "one", audioStartTimestamp: first, audioEndTimestamp: audioEndTimestamp,
                cuts: (0..<100).map {
                    let time = first + Double($0) / 25
                    return $0 < hidden ? .unseen(at: time) : .init(timestampSeconds: time, lip: crop, face: crop, faceSeen: true)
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
    }

    private nonisolated static let room: [Float] = (0..<64_000).map { 0.0004 * sin(Float($0) * 1.7) }

    private func dictate(
        _ film: Film, heard: String = "", isLocked: Bool = true, isOn: Bool = true, withCamera: Bool = true, samples: [Float] = room, seconds: Double = 4,
        signs: [Double]? = nil, ofOne: [Double]? = nil, expectsEnglish: Bool = true, matcher: (any LipVoiceMatching)? = nil, clock: any LipDeadlineClock = ContinuousClock(),
        rewrites: Bool = false, knowsMouth: Bool = false, timed: Bool = false, whileWriting: (@MainActor (DictationController) async throws -> Void)? = nil
    ) async throws -> Take {
        let inserter = FakeInserter(), overlay = FakeOverlay()
        let controller = DictationController(
            capture: Microphone(samples: samples, seconds: seconds, signs: signs.flatMap { AimSigns($0) }),
            transcribe: { _ in ASRResult(text: heard, audioDuration: seconds, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: heard, words: timed ? heard.split(separator: " ").enumerated().map {
                    .init(text: String($0.element), start: 0.4 * Double($0.offset), end: 0.4 * Double($0.offset + 1))
                } : [], audioDuration: seconds, processingDuration: 0, usedSpeakerConditioning: isLocked)
            },
            inserter: inserter, overlay: overlay, sounds: FakeSounds(),
            disposer: RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 })
        )
        var out = Take()
        controller.onFinishedTake = { out.finished.append($0); return true }
        controller.onNotice = { out.notices.append($0) }
        controller.onLipsReport = { out.reports.append($0.outcome) }
        controller.onTakeFinishedAudio = { _, _, _ in out.lessons += 1 }
        controller.readsLipsWithoutASound = { isOn }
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
            ear.sureEnglish = { _ in [] }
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
        for _ in 0..<1_600 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        let released = ContinuousClock.now
        controller.stop(releasedAt: released, pressedAt: released - .seconds(seconds))
        try await whileWriting?(controller)
        for _ in 0..<1_600 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)
        out.typed = await inserter.insertedTexts
        (out.instruction, out.recovery) = (controller.pendingEditInstruction, controller.pendingRecovery?.text)
        return out
    }

    /// In a still room, in one that is dead silent for the microphone, and beside a colleague
    /// whose words Voice Lock took out.
    func testWhatTheLipsSaidWaitsForAClick() async throws {
        for (samples, locked) in [(Self.room, true), (Self.room, false), ([Float](repeating: 0, count: 64_000), true)] {
            let film = Film()
            let out = try await dictate(film, isLocked: locked, samples: samples)
            XCTAssertEqual(film.asked.count, 1)
            XCTAssertEqual(out.typed, [])
            XCTAssertEqual(out.finished.map { $0.text.lowercased() }, [Self.guess])
            XCTAssertEqual(out.finished.map(\.holdReason), [.onlyLips])
            XCTAssertEqual(out.finished.map(\.isOtherVoice), [true], "nothing learns from it")
            XCTAssertEqual(out.notices.map(\.message), ["Only a guess from your lips. Not pasted."])
            XCTAssertEqual(out.notices.first?.recoverableText?.lowercased(), Self.guess)
            XCTAssertEqual(out.reports.last, .onlyLips)
            XCTAssertEqual(out.lessons, 0)
        }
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
            XCTAssertEqual(late.finished.map(\.holdReason), [.onlyLips], "\(signs) \(expectsEnglish)")
            XCTAssertEqual(late.typed, [])
            XCTAssertEqual(late.reports.last, .onlyLips)
        }
        let film = Film()
        let others = try await dictate(film, signs: [1, 0, 0, 0, 0, 0], matcher: AnotherMouth())
        XCTAssertEqual(others.finished.map(\.holdReason), [.onlyLips])
        XCTAssertEqual(film.asked.count, 1)
        // Beside the ears half a face is enough. For a guess of the lips alone it isn't.
        for hidden in [60, 30] {
            let unseen = try await dictate(Film(hidden: hidden), signs: [1, 0, 0, 0, 0, 0])
            XCTAssertEqual(unseen.finished.map(\.holdReason), [nil], "\(hidden)")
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

    /// "Learn my lips" gets a whole dictation, as it comes out of here with "Only me" on. Every such take says that the
    /// Lock may have left words out, and for that reason none ever taught.
    func testAnOrdinaryDictationMayTeachTheLips() async throws {
        let heard = "Send the blue folder to the printer."
        // In a quiet room the small network takes a lone voice for one beside others, so that alone refuses
        // nothing. Whether a colleague's words stand in the text, the lips themselves are asked (`LipWitness`).
        for signs in [[0, 0, 0.05, 0.95, 0, 0], [0, 0, 0.95, 0.05, 0, 0], nil] {
            let taught = try await dictate(Film(), heard: heard, isOn: false, ofOne: signs, timed: true)
            XCTAssertEqual(taught.typed, [heard])
            XCTAssertEqual(taught.finished.map(\.leftOutByLock), [true])
            XCTAssertEqual(taught.finished.map(\.mayTeachLips), [true])
        }
        // Written by the lips, which would learn their own mistakes; nothing at all; and nobody knows when it was said.
        for (heard, timed) in [("We went to the beach with all of them.", true), ("", true), (heard, false)] {
            let not = try await dictate(Film(), heard: heard, isOn: false, ofOne: [0, 0, 0.95, 0.05, 0, 0], knowsMouth: true, timed: timed)
            XCTAssertEqual(not.finished.map(\.mayTeachLips).filter { $0 }, [], heard)
        }
    }

    /// The network hears a colleague's voice and no whisper, and Voice Lock leaves nothing or the colleague's
    /// words. The lips of a mouth that is known are asked all the same (`SeenSpeaking`).
    func testAWhisperThatNobodyNoticedIsReadFromTheLips() async throws {
        let voice = [0, 0, 0.95, 0.05, 0, 0.0], nobody = [0.02, 0, 0.1, 0, 0.88, 0], colleague = "We went to the beach with all of them."
        for ofOne in [voice, nobody] {
            for heard in ["", colleague] {
                let film = Film(), out = try await dictate(film, heard: heard, isOn: false, ofOne: ofOne, knowsMouth: true)
                XCTAssertEqual(film.asked.count, 1, "read once")
                // Voice Lock heard nobody there, so the sentence waits for a click, as ever.
                let waits = heard.isEmpty
                XCTAssertEqual(out.typed.map { $0.lowercased().filter { $0 != "." } }, waits ? [] : [Self.guess], heard)
                XCTAssertEqual(out.finished.map(\.holdReason), [waits ? .unverifiedWhisper : nil])
                XCTAssertEqual(out.finished.map { $0.text.lowercased().filter { $0 != "." } }, [Self.guess], heard)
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

    /// With Rewrite it would be an instruction. That never goes into the text itself.
    func testAGuessedInstructionIsNoTextToPaste() async throws {
        let out = try await dictate(Film(), rewrites: true)
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.rewritten, [])
        XCTAssertEqual(out.instruction?.lowercased(), Self.guess)
        XCTAssertNil(out.recovery)
        XCTAssertEqual(out.notices.map(\.holdReason), [.onlyLips])
        XCTAssertEqual(out.notices.map(\.recoverableText), [nil])
        XCTAssertEqual(out.finished.map(\.holdReason), [.onlyLips])
    }

    func testWithoutASureGuessTheTakeEndsAsBefore() async throws {
        let usual = try await dictate(Film(), isOn: false)
        XCTAssertEqual(usual.finished.map(\.text), [""])
        for (film, reason) in [
            (Film(sureness: -0.5), LipsReport.Outcome.notSure), (Film(says: "you know"), .notSure), (Film(hidden: 25), .noFace),
        ] {
            let out = try await dictate(film)
            XCTAssertEqual(out.typed, [])
            XCTAssertEqual(out.finished.map(\.text), [""])
            XCTAssertEqual(out.finished.map(\.holdReason), [nil])
            XCTAssertEqual(out.notices.map(\.message), usual.notices.map(\.message))
            XCTAssertEqual(out.reports.last, reason)
            XCTAssertEqual(out.unheard, [reason == .notSure ? .onlyLips : .other])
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
            XCTAssertEqual(out.notices.map(\.message), ["Too quiet to hear. The recording is in Ramble."])
            XCTAssertEqual(out.finished.map(\.wasTooQuiet), [true])
            XCTAssertEqual(out.finished.map(\.voiceWasRefused), [false])
        }
        let looksAway = try await dictate(Film(hidden: 60), isOn: false, samples: room)
        XCTAssertEqual(looksAway.unheard, [.other])
        let withoutCamera = try await dictate(Film(), isOn: false, withCamera: false, samples: room)
        XCTAssertEqual(withoutCamera.unheard, [.other])
        let colleague = try await dictate(Film(), isOn: false, samples: BlankWhisperTests.sound(breath: 0.01, voice: 0.05))
        XCTAssertEqual(colleague.unheard, [.other])
        XCTAssertEqual(colleague.finished.map(\.voiceWasRefused), [true])
    }

    /// Voice Lock refused a voice, and it may have been the person's. "Transcribe again" helps then, no guess does.
    func testAVoiceThatWasRefusedKeepsItsOwnNotice() async throws {
        let film = Film()
        let out = try await dictate(film, samples: BlankWhisperTests.sound(breath: 0.01, voice: 0.05))
        XCTAssertEqual(out.finished.map(\.voiceWasRefused), [true])
        XCTAssertEqual(out.finished.map(\.holdReason), [nil])
        XCTAssertEqual(out.unheard, [.other])
        XCTAssertEqual(film.asked.count, 0)
    }

    /// The screen was locked while the lips were still read.
    func testACameraThatWasCalledOffBringsNoGuess() async throws {
        for signs in [nil, [1.0, 0, 0, 0, 0, 0]] {
            let film = Film(reading: { try? await Task.sleep(for: .milliseconds(200)) })
            let out = try await dictate(film, signs: signs) { controller in
                for _ in 0..<1_000 where film.asked.count == 0 { try await Task.sleep(for: .milliseconds(3)) }
                controller.cancelLipReadingCamera()
            }
            XCTAssertEqual(out.typed, [])
            XCTAssertEqual(out.finished.map(\.holdReason), [nil], "\(signs ?? [])")
        }
    }

    func testTheNextDictationEndsTheirReading() async throws {
        let film = Film(reading: { try? await Task.sleep(for: .seconds(60)) })
        let began = ContinuousClock.now
        let out = try await dictate(film) { controller in
            for _ in 0..<1_000 where film.asked.count == 0 { try await Task.sleep(for: .milliseconds(3)) }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<1_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
            controller.cancel()
        }
        XCTAssertLessThan(began.duration(to: .now), .seconds(4))
        XCTAssertEqual(out.typed, [])
        XCTAssertFalse(out.finished.contains { $0.holdReason == .onlyLips })
    }

    func testEscapeEndsTheirReading() async throws {
        let film = Film(reading: { try? await Task.sleep(for: .seconds(60)) })
        let out = try await dictate(film) { controller in
            for _ in 0..<1_000 where film.asked.count == 0 { try await Task.sleep(for: .milliseconds(3)) }
            controller.cancel()
        }
        XCTAssertEqual(out.typed, [])
        XCTAssertEqual(out.finished.map(\.text), [])
    }
}
