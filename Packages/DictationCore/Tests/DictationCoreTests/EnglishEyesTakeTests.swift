import Foundation
import XCTest
@testable import DictationCore

/// English takes with a camera, a stranger and the second recognizer. Every sentence is invented.
@MainActor
final class EnglishEyesTakeTests: XCTestCase {
    private struct Judge: EnglishMouthGuard {
        let border: Float = 0.95
        let answer: Float
        let steps: Int
        func score(sound: EncoderTapFrames, mouth: [Float], face: [UInt8]) -> Float? {
            guard mouth.first == 3, face.count == steps, let marker = sound.frames.first else { return nil }
            switch marker {
            case 5: return answer
            case 6: return 1.8
            case 7: return -0.5
            case 8: return 1.2
            case 9: return 0.6
            case 10: return 0.4
            case 11: return Float(0.4).nextDown
            case 12: return .nan
            default: return nil
            }
        }
    }

    private struct NoCamera: LipCameraCapturing {
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            XCTFail("The helper must share the hints provider")
            return nil
        }
        func cancelAll() {}
    }

    private final class Provider: TakeEncoderHintsProviding {
        let sessionID: DictationSessionID
        let faces: Int
        let hasLips: Bool
        let steps: Int
        init(sessionID: DictationSessionID, faces: Int, hasLips: Bool, steps: Int) {
            self.sessionID = sessionID
            self.faces = faces
            self.hasLips = hasLips
            self.steps = steps
        }
        func hints(for stretch: TakeHintsStretch) async -> EncoderHints? {
            hasLips ? .init(dimension: 1, values: Array(repeating: 1, count: steps), stepCount: steps) : nil
        }
        func learningCapture() async -> EyesLearningCapture? {
            .init(
                cameraUID: nil, halfInputs: [], halfInputDimension: 512, totalSteps: 0, baseStep: 0, audioStepShift: 0,
                stepSeenMask: [], audioStartTime: 0, syncFrames: []
            )
        }
        func englishMouth(final: Bool) async -> EnglishMouth? {
            EnglishMouth(
                session: sessionID, eyesSHA256: Data(repeating: 7, count: 32),
                pictures: Array(repeating: 2, count: 2 * steps * 256),
                seen: (0..<(2 * steps)).map { $0 < 2 * faces ? 1 : 0 },
                halfInput: Array(repeating: 3, count: steps * 512), firstStep: 0
            )
        }
    }

    /// Halves every take. What the first one reads of that with the mouth is `lips`.
    private final class Cleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let take: Take
        let stopCamera: @MainActor @Sendable () -> Void
        init(_ take: Take, stopCamera: @escaping @MainActor @Sendable () -> Void) {
            self.take = take
            self.stopCamera = stopCamera
        }
        var isOwnerValid: Bool { take.changed?.get() != true }
        var touchedRecognizer: Bool { true }
        var readsWordlessTakes: Bool { take.readsWordless }
        func hear(_: [Float]) {}
        func mix(_ samples: [Float]) async -> [Float]? {
            if take.mixAfter > .zero { try? await Task.sleep(for: take.mixAfter) }
            return Task.isCancelled ? nil : samples.map { $0 / 2 }
        }
        func spokenMix(_ samples: [Float], used: [Float]) async -> LeadingEarSource.Voice? {
            guard take.secondPass != .noMix, used == samples.map({ $0 / 2 }) else { return nil }
            let mark: Float = take.secondPass == .otherProfile ? 0.25 : take.secondPass == .invalidVoice ? 0 : 0.75
            return .init(mark: Array(repeating: mark, count: 256),
                         lock: take.lockRows ?? take.likeness.flatMap { [$0, $0, 1, 1] })
        }
        func exactWhisperMix(_ samples: [Float]) async -> [Float]? {
            guard take.separation != nil, take.separation != .noMix else { return nil }
            return samples.map { $0 * 0.75 }
        }
        func likeness(of _: [Float]) async -> Float? { take.speakerScore }
        func hearsOthers(_: [Float]) async -> Bool { true }
        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
            guard let lips = take.lips, RecognitionHints.current != nil else { return nil }
            if take.stopAt == "decode" {
                take.decoded?.set(false)
                await stopCamera()
                // The stop goes from task to task and can come a moment later.
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, RecognitionHints.current != nil else { return nil }
            }
            take.decoded?.set(true)
            if take.stopAt == "decoded" { await stopCamera() }
            return .init(result: EnglishEyesTakeTests.heard(lips, steps: take.steps), cleanedSamples: plainSamples, lips: .init(door: 0.1))
        }
        func stopLiveChecks() {}
        func cancel() {}
    }

    private struct Take: Sendable {
        /// What the first one hears.
        var first = "The other voice is in the room."
        /// The guard's number. The mouth is his from 0.95 on.
        var score: Float = 2
        var faces = 25
        /// What the second one hears with the mouth, with the Lock alone, and with neither.
        var eyes: String? = "I can hear you."
        var his: String? = "Somebody is speaking to me."
        var everybody: String? = "The whole room is speaking."
        /// What the first one reads from the lips, where it is asked.
        var lips: String?
        /// How like him the voices are, step by step.
        var likeness: [Float] = Array(repeating: 0.1, count: 25)
        var isCleaned = true
        var hasCamera = true
        var whispers = false
        var whisperTrial = false
        var trialRevoked: MeasurementBox<Bool>?
        var reviewsSpeaker = false
        var reviewsSilence = false
        var declineWhileReading: MeasurementBox<Bool>?
        var roomWait: Duration = .zero
        var hasGuard = true
        var isEnglishNext = true
        /// Whether the system takes what the first one heard for English.
        var soundsEnglish = true
        /// How well the mouth goes with the sound.
        var match: Double?
        var eyesAfter: Duration = .zero
        /// How long the cleaner needs for the half cleaned sound.
        var mixAfter: Duration = .zero
        /// The take's own clock. The mouth moves it by `eyesAfter`, and nothing else does.
        var clock: HandClock?
        var cameraStopped: ReadyLatch<Bool>?
        var stopAt = "eyes"
        var changed: MeasurementBox<Bool>?
        var preliminary: String?
        var hasHelper = true
        var readsWordless = true
        var decoded: MeasurementBox<Bool>?
        var changeAtMatch: MeasurementBox<Bool>?
        var nextPrediction: Bool?
        var lockRows: [Float]?
        enum Separation: Sendable { case paired, strict, expired, noMix, noResult, competing, unrelated }
        var recoveryTrial = false
        var separation: Separation?
        var speakerScore: Float?
        var russian: String?
        var taughtRussian = false
        enum SecondPass: Sendable {
            case matches, below, boundary, invalid, unavailable, wrongCount, noMix, otherProfile, invalidVoice, revoked
        }
        var secondPass: SecondPass?
        var checked: MeasurementBox<Int>?
        var steps: Int { lockRows.map { $0.count / 4 } ?? 25 }
    }

    private struct Written: Equatable {
        let inserted: [String]
        let history: [String]
        let words: [String]
        /// Who read what: "eyes", "his" or "all", with the loudness of the sound.
        let readings: [String]
        var held: String? = nil
    }

    private nonisolated static func heard(_ text: String, steps: Int) -> ASRResult {
        let words = text.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index) * 0.2, end: Double(index) * 0.2 + 0.1)
        }
        return .init(text: text, words: words, audioDuration: Double(steps) * 0.08, processingDuration: 0, usedSpeakerConditioning: true)
    }

    private func dictate(
        _ take: Take, configureCamera: Bool = true, onSigns: (@MainActor (TakeSigns) -> Void)? = nil
    ) async throws -> Written {
        let capture = FakeCapture(), inserter = FakeInserter(), notes = MeasurementBox<[String]>()
        let steps = take.steps
        let audio = Array(repeating: Float(0.5), count: steps * 1_280)
        await capture.setBufferedSamples(audio)
        let note: @Sendable (String, [Float]) -> Void = { who, sound in
            notes.set((notes.get() ?? []) + ["\(who) \(sound.first ?? 0)"])
        }
        var history: [String] = []
        var held: String?
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw ASREngineError.modelsNotLoaded },
            transcribeSamples: { _ in
                FirstListen.current?.lockedFrames?(.init(
                    frames: Array(repeating: 5, count: steps * 1024), frameCount: steps, dim: 1024
                ))
                if let preliminary = take.preliminary { FirstListen.current?.heard(Self.heard(preliminary, steps: steps)) }
                return Self.heard(take.first, steps: steps)
            },
            readSamples: { _ in audio }, inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            pipeline: { _ in TextPipeline(allowPressReturnCommand: true) },
            recoveryForegroundGrace: .seconds(20)
        )
        if let clock = take.clock { controller.takeClock = clock }
        if let changed = take.changed ?? take.changeAtMatch {
            controller.takeMicrophone = { changed.get() == true ? "B" : "A" }
            controller.voiceSampleDate = { _ in Date(timeIntervalSince1970: 1000) }
        }
        if take.stopAt == "edit" {
            controller.transformBeforeInsert = { [weak controller] instruction, _ in
                XCTAssertEqual(instruction, take.eyes)
                controller?.cancelLipReadingCamera()
                return "Replace the selection."
            }
        }
        if take.stopAt == "delete" {
            controller.onStateChange = { [weak controller] in
                if $0 == .inserting {
                    controller?.deleteTakesLeftForRecovery()
                    XCTAssertEqual(controller?.isRunningTakeDeleted, true)
                }
            }
        }
        if take.stopAt == "review" {
            controller.onStateChange = { [weak controller] in
                if $0 == .inserting { controller?.otherVoiceWaits = { true } }
            }
        }
        if take.stopAt == "insert" {
            controller.onStateChange = { [weak controller] in
                if $0 == .inserting { controller?.cancelLipReadingCamera() }
            }
        }
        if take.stopAt == "language" {
            controller.onConfirmedLanguage = { [weak controller] _ in
                if take.recoveryTrial { XCTFail("A recovery must not become a confirmed language.") }
                controller?.cancelLipReadingCamera()
            }
        }
        controller.expectsEnglish = take.isEnglishNext
        if let revoked = take.trialRevoked {
            controller.onStateChange = { if $0 == .inserting { revoked.set(true) } }
        }
        if take.reviewsSpeaker { controller.otherVoiceWaits = { take.declineWhileReading?.get() != true } }
        controller.encoderHints = {
            var helper = EnglishEyesSource(open: { digest in
                take.hasGuard && digest == Data(repeating: 7, count: 32) ? Judge(answer: take.score, steps: steps) : nil
            }, read: { samples, _, voice, film, offset in
                XCTAssertEqual(offset, 0)
                XCTAssertEqual(film.pictures.first, 2)
                let expected = take.secondPass == nil ? samples[0] : 0.75
                XCTAssertEqual(voice.mark, Array(repeating: expected, count: take.whispers || take.secondPass != nil ? 256 : 1))
                note("eyes", samples)
                if take.stopAt == "eyes", let stopped = take.cameraStopped {
                    _ = await stopped.wait(upTo: .seconds(2))
                    XCTAssertTrue(Task.isCancelled)
                }
                if let clock = take.clock { clock.advance(by: take.eyesAfter) } else { try? await Task.sleep(for: take.eyesAfter) }
                return take.eyes
            })
            if let pass = take.secondPass {
                helper.recheck = MixedMouthCheck(isCurrent: { pass != .revoked }, allowed: {
                    take.trialRevoked?.get() != true
                }) { input, voice in
                    XCTAssertEqual(input, audio.map { $0 / 2 })
                    XCTAssertEqual(voice.mark.count, 256)
                    take.checked?.set((take.checked?.get() ?? 0) + 1)
                    guard pass != .unavailable else { return nil }
                    let n = steps + (pass == .wrongCount ? 1 : 0)
                    let value: Float = pass == .boundary ? 10 : pass == .below ? 11 : pass == .invalid ? 12 : 9
                    return EncoderTapFrames(frames: Array(repeating: value, count: n * 1024), frameCount: n, dim: 1024)
                }
            }
            helper.reviewsSilence = take.reviewsSilence
            helper.patience = take.eyesAfter == .zero ? .seconds(20) : .milliseconds(50)
            helper.refinesRecoveredWhispers = take.recoveryTrial
            if let mode = take.separation {
                helper.whisperSeparation = WhisperSeparation(
                    strict: mode != .paired, isCurrent: { mode != .expired }
                ) { kept, rejected in
                    XCTAssertEqual(kept.first, 0.25)
                    XCTAssertEqual(rejected.first, 0.25)
                    guard mode != .noResult else { return nil }
                    func tap(_ value: Float) -> EncoderTapFrames {
                        .init(frames: Array(repeating: value, count: steps * 1024), frameCount: steps, dim: 1024)
                    }
                    return (tap(mode == .unrelated ? 9 : 6), tap(mode == .competing ? 8 : 7))
                }
            }
            if take.whisperTrial {
                helper.whisperPermission = { take.trialRevoked?.get() != true }
            }
            return .init(
                config: .init(isSwitchOn: take.hasCamera, isPlatformSupported: true, modelHasEncoderHints: true,
                              modelHintDimension: 256, eyesModelPath: "/test/mouth.eyes", isEyesModelFilePresent: true,
                              keyUpWaitLimit: .seconds(2)),
                camera: NoCamera(), makeLiveEngine: { nil },
                customTake: { Provider(sessionID: $0, faces: take.faces, hasLips: take.lips != nil, steps: steps) },
                englishHelper: take.hasHelper ? helper : nil, mouthMatch: { _, _ in
                    take.changeAtMatch?.set(true)
                    return take.match
                }
            )
        }
        controller.secondEar = {
            var readers: [SecondEar.Language: SecondEarSource.Reader] = [.english: { _, _ in nil }]
            if let russian = take.russian { readers[.russian] = { _, _ in russian } }
            var source = SecondEarSource(taught: [], readers: readers, isEnglish: { _ in take.soundsEnglish })
            source.limit = { _ in .seconds(20) }
            if take.whispers {
                source.whisperVoice = { samples in
                    .init(
                        mark: Array(repeating: samples[0], count: 256),
                        lock: take.likeness.flatMap { [$0, 0.55, 1, 1] },
                        whisperSteps: take.likeness.map { _ in
                            .init(spokenLong: 0.1, whisperedLong: 0.7, loudness: 1, isVoiced: true)
                        }
                    )
                }
            }
            if take.taughtRussian, let russian = take.russian, let voice = source.whisperVoice {
                source.leading = LeadingEarSource(voice: voice) { _, pieces, owner in
                    guard pieces.count == 1, !owner.whisperSteps.isEmpty else { return nil }
                    return [[.init(text: russian, start: 0.1, end: 0.8, confidence: 1)]]
                }
            }
            var leading = LeadingEnglishSource(voice: { samples in
                let mixed = samples.first == 0.375
                var mark: Float = 0.75
                if mixed, take.secondPass == .otherProfile { mark = 0.25 }
                if mixed, take.secondPass == .invalidVoice { mark = 0 }
                let embedding: [Float] = take.secondPass == nil ? [samples[0]] : Array(repeating: mark, count: 256)
                return .init(mark: embedding, lock: take.lockRows ?? take.likeness.flatMap { [$0, $0, 1, 1] })
            }, hearAhead: { _, _ in }) { samples, _, person in
                let reader = person == nil ? "all" : "his"
                note(reader, samples)
                if take.stopAt == reader, let stopped = take.cameraStopped {
                    _ = await stopped.wait(upTo: .seconds(2))
                }
                if person != nil { take.changed?.set(true) }
                if person == nil, samples.first == 0.5 {
                    take.declineWhileReading?.set(true)
                    if take.roomWait > .zero {
                        try? await Task.sleep(for: take.roomWait)
                        XCTAssertTrue(Task.isCancelled)
                    }
                }
                return person == nil ? take.everybody : take.his
            }
            leading.patience = .seconds(20)
            source.leadingEnglish = leading
            return source
        }
        if !configureCamera { controller.encoderHints = nil }
        if !take.hasHelper { controller.secondEar = nil }
        if take.isCleaned {
            let cleaner = Cleaner(take) { [weak controller] in controller?.cancelLipReadingCamera() }
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        }
        controller.onTakeSigns = onSigns
        controller.onNotice = { if $0.isOtherVoice { held = $0.recoverableText } }
        controller.onTakeFinished = { [weak controller] text, _, _, _, _ in
            // AppState discards this callback for an already deleted take.
            if controller?.isRunningTakeDeleted == true {
                XCTAssertEqual(text, take.his)
                return true
            }
            history.append(text)
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<30_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(controller.state, .listening)
        if let next = take.nextPrediction { controller.expectsEnglish = next }
        controller.stop()
        if let stopped = take.cameraStopped {
            let pending = take.stopAt + " 0.25"
            for _ in 0..<60_000 where notes.get()?.last != pending { try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertEqual(notes.get()?.last, pending)
            controller.cancelLipReadingCamera()
            stopped.resolve(true)
        }
        for _ in 0..<30_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertEqual(controller.state, .idle)
        return await Written(inserted: inserter.insertedTexts, history: history,
                             words: controller.lastTakeWords.map(\.text), readings: notes.get() ?? [], held: held)
    }

    func testExplicitCameraSilenceHoldsADisputedSentenceForOneClick() async throws {
        let words = "We will meet you down at the busy station tomorrow."
        var take = Take(first: words, eyes: "", his: words, everybody: words, lips: words, reviewsSpeaker: true)
        let ordinary = try await dictate(take)
        XCTAssertEqual(ordinary.inserted, [words])
        XCTAssertNil(ordinary.held)
        take.reviewsSilence = true
        let uncertain = try await dictate(take)
        XCTAssertEqual(uncertain.inserted, [])
        XCTAssertEqual(uncertain.held, words)
        XCTAssertEqual(uncertain.history, [words])
        XCTAssertEqual(uncertain.readings.filter { $0 == "all 0.5" }.count, 1)
    }

    private static let recoveredAudio = "Please read the blue note."
    private static let recoveredMouth = "Please read the green note."

    private func recoveredTake() -> Take {
        Take(first: "", eyes: Self.recoveredMouth, his: Self.recoveredAudio,
             whispers: true, whisperTrial: true, recoveryTrial: true, separation: .strict)
    }

    func testCameraMayOnlyRefineAnIndependentLockedEnglishRecovery() async throws {
        let trial = recoveredTake()
        let answer = try await dictate(trial)
        XCTAssertEqual(answer.inserted, [Self.recoveredMouth])
        XCTAssertEqual(answer.history, answer.inserted)
        XCTAssertEqual(answer.readings, ["his 0.5", "eyes 0.5"])
        XCTAssertTrue(answer.words.isEmpty)
    }

    func testRecoveryRequiresItsOwnOptionAndStrictCurrentComparison() async throws {
        let changes: [(inout Take) -> Void] = [
            { $0.whisperTrial = false },
            { $0.recoveryTrial = false },
            { $0.separation = nil },
            { $0.separation = .paired },
            { $0.separation = .expired },
            { $0.separation = .noMix },
            { $0.separation = .competing },
            { $0.separation = .unrelated },
            { $0.separation = .noResult },
            { $0.score = 0.949 },
            { $0.hasGuard = false },
            { $0.faces = 12 },
            { $0.hasCamera = false },
            { $0.isCleaned = false },
            { $0.isEnglishNext = false }
        ]
        for (index, change) in changes.enumerated() {
            var take = recoveredTake()
            change(&take)
            let answer = try await dictate(take)
            XCTAssertEqual(answer.inserted, [Self.recoveredAudio], "condition \(index)")
            XCTAssertEqual(answer.history, answer.inserted)
            XCTAssertFalse(answer.readings.contains("eyes 0.5"), "condition \(index)")
        }
    }

    func testMissingOrEmptyRecoveryNeverGivesTheCameraAFirstWord() async throws {
        for audio in [nil, "", " ", "...", "давайте повторим это завтра"] as [String?] {
            var take = recoveredTake()
            take.his = audio
            var plain = take
            plain.recoveryTrial = false
            let ordinary = try await dictate(plain)
            let answer = try await dictate(take)
            XCTAssertEqual(answer.inserted, ordinary.inserted)
            XCTAssertEqual(answer.history, ordinary.history)
            XCTAssertFalse(answer.readings.contains("eyes 0.5"))
            XCTAssertFalse(answer.inserted.contains(Self.recoveredMouth))
        }
        var missing = recoveredTake()
        missing.hasHelper = false
        let answer = try await dictate(missing)
        XCTAssertFalse(answer.readings.contains("eyes 0.5"))
        XCTAssertFalse(answer.inserted.contains(Self.recoveredMouth))
    }

    func testRecoveredCameraReadingCannotOutlivePermissionOrChangeCommands() async throws {
        let changes: [(inout Take) -> Void] = [
            { $0.eyes = nil },
            { $0.eyes = "" },
            { $0.eyes = "Cancel." },
            { $0.eyes = "Here are the notes. Send it." },
            { ($0.eyesAfter, $0.clock) = (.milliseconds(100), HandClock()) },
            { $0.trialRevoked = MeasurementBox<Bool>() },
            { $0.stopAt = "insert" },
            { $0.stopAt = "review" }
        ]
        for (index, change) in changes.enumerated() {
            var take = recoveredTake()
            change(&take)
            let answer = try await dictate(take)
            XCTAssertEqual(answer.inserted, [Self.recoveredAudio], "condition \(index)")
            XCTAssertEqual(answer.history, answer.inserted)
            XCTAssertTrue(answer.readings.contains("eyes 0.5"), "condition \(index)")
        }
    }

    func testRecoveredEnglishDoesNotReplaceThePreviousLanguage() async throws {
        // The ordinary recovery intentionally has no finalHelper, and therefore
        // cannot publish a language. The camera option must preserve that.
        var take = recoveredTake()
        take.stopAt = "language"
        let answer = try await dictate(take)
        XCTAssertEqual(answer.inserted, [Self.recoveredMouth])
        XCTAssertEqual(answer.history, answer.inserted)
    }

    func testRoomRussianCannotBlockIndependentEnglishRecoveryWithOrWithoutEyes() async throws {
        var take = recoveredTake()
        take.russian = "Давайте вернемся к этому вопросу завтра."
        var plain = take
        plain.recoveryTrial = false
        let audio = try await dictate(plain)
        let picture = try await dictate(take)
        XCTAssertEqual(audio.inserted, [Self.recoveredAudio])
        XCTAssertEqual(audio.history, audio.inserted)
        XCTAssertEqual(picture.inserted, [Self.recoveredMouth])
        XCTAssertEqual(picture.history, picture.inserted)
        XCTAssertEqual(picture.readings, ["his 0.5", "eyes 0.5"])
    }

    func testRussianRecoveryWinsBeforeAnEnglishWhisper() async throws {
        // Both readers follow the owner. Keep Russian first and never ask the eyes.
        var take = recoveredTake()
        take.russian = "Давайте вернемся к этому вопросу завтра."
        take.taughtRussian = true
        var plain = take
        plain.recoveryTrial = false
        let ordinary = try await dictate(plain)
        let answer = try await dictate(take)
        XCTAssertEqual(ordinary.inserted, ["Давайте вернёмся к этому вопросу завтра."])
        XCTAssertEqual(answer.inserted, ordinary.inserted)
        XCTAssertEqual(answer.history, ordinary.history)
        XCTAssertFalse(answer.readings.contains("eyes 0.5"))
        XCTAssertFalse(answer.readings.contains("his 0.5"))
    }

    func testRecoveryNeverSkipsSpeakerReviewOrRewritesADeletedTake() async throws {
        var take = recoveredTake()
        take.reviewsSpeaker = true
        let unknown = try await dictate(take)
        XCTAssertEqual(unknown.inserted, [Self.recoveredAudio])
        take.speakerScore = 0.05
        let held = try await dictate(take)
        XCTAssertTrue(held.inserted.isEmpty)
        XCTAssertFalse(held.history.contains(Self.recoveredMouth))
        take.speakerScore = 0.6
        let accepted = try await dictate(take)
        XCTAssertEqual(accepted.inserted, [Self.recoveredMouth])
        take.stopAt = "delete"
        let deleted = try await dictate(take)
        XCTAssertFalse(deleted.inserted.contains(Self.recoveredMouth))
        XCTAssertTrue(deleted.history.isEmpty)
    }

    func testIneligibleAudioAndNonblankFirstNeverUseTheRecoveryPath() async throws {
        let changes: [(inout Take) -> Void] = [
            { $0.his = "I spoke softly." },
            { $0.his = "These are the words. Send it." },
            { $0.soundsEnglish = false },
            { $0.first = "..." },
            { $0.first = " " },
            { $0.changed = MeasurementBox<Bool>() },
            { $0.whispers = false }
        ]
        for (index, change) in changes.enumerated() {
            var take = recoveredTake()
            change(&take)
            var plain = take
            plain.recoveryTrial = false
            if take.changed != nil { plain.changed = MeasurementBox<Bool>() }
            let ordinary = try await dictate(plain)
            let answer = try await dictate(take)
            XCTAssertEqual(answer.inserted, ordinary.inserted, "condition \(index)")
            XCTAssertEqual(answer.history, ordinary.history)
            XCTAssertFalse(answer.readings.contains("eyes 0.5"), "condition \(index)")
        }
    }

    private func disputed(_ pass: Take.SecondPass? = .matches) -> Take {
        Take(first: Self.recoveredAudio, score: 0, eyes: Self.recoveredMouth,
             his: Self.recoveredAudio, everybody: Self.recoveredAudio,
             secondPass: pass, checked: MeasurementBox<Int>())
    }

    func testSpokenCheckCanRecoverOnlyAlignedWordsOnAnUncertainMouth() async throws {
        for mode in [Take.SecondPass.matches, .boundary] {
            let hit = disputed(mode)
            let got = try await dictate(hit)
            XCTAssertEqual(got.inserted, [Self.recoveredMouth])
            XCTAssertEqual(got.history, got.inserted)
            XCTAssertEqual(hit.checked?.get(), 1)
            XCTAssertEqual(got.readings.filter { $0.hasPrefix("eyes") }.count, 1)
        }
    }

    func testSpokenCheckNeverUsesAMissingOrUnqualifiedReading() async throws {
        for mode in [nil, Take.SecondPass.below, .invalid, .unavailable, .wrongCount, .noMix,
                     .otherProfile, .invalidVoice, .revoked] {
            let no = disputed(mode)
            let got = try await dictate(no)
            XCTAssertEqual(got.inserted, [Self.recoveredAudio])
            XCTAssertEqual(got.history, got.inserted)
            if mode == nil || Set<Take.SecondPass?>([.noMix, .otherProfile, .invalidVoice, .revoked]).contains(mode) {
                XCTAssertNil(no.checked?.get())
            }
        }
    }

    func testSpokenCheckLeavesClearAndRefusedFacesAlone() async throws {
        for raw in [Float(-0.51), 0.95, 1.1] {
            var take = disputed()
            take.score = raw
            let got = try await dictate(take)
            XCTAssertEqual(got.inserted, [raw < -0.5 ? Self.recoveredAudio : Self.recoveredMouth])
            XCTAssertNil(take.checked?.get())
        }
        var missing = disputed()
        missing.faces = 12
        let got = try await dictate(missing)
        XCTAssertEqual(got.inserted, [Self.recoveredAudio])
        XCTAssertNil(missing.checked?.get())
    }

    func testSpokenCheckPreservesNamesTimesConditionsAndUnitsAcrossBothReadings() async throws {
        for words in ["Please read the blue note tomorrow.", "Please read the blue note instead.",
                      "Please read the blue note Monday.", "Please read the Blue Note.",
                      "Please read the blue note again today.", "Please read the blue note or leave.",
                      "Please read the blue notes per day.", "Please read the blue note to Jamie.",
                      "Please read the blue note afterwards tonight."] {
            var disputed = disputed()
            disputed.eyes = words
            let got = try await dictate(disputed)
            XCTAssertEqual(got.inserted, [Self.recoveredAudio])
            XCTAssertEqual(got.history, got.inserted)
        }
    }

    func testSpokenCheckPreservesCommandsAmountsNegationAndVoiceConsent() async throws {
        for words in ["Please read the green note. New line.", "Please read 40 green notes.",
                      "Please don’t read the green note.", "Please read three green notes.",
                      "Пожалуйста, прочти записку.", ""] {
            var take = disputed()
            take.eyes = words
            let got = try await dictate(take)
            XCTAssertFalse(got.inserted.contains(words))
            XCTAssertEqual(got.history, got.inserted)
        }
        var stop = disputed()
        stop.stopAt = "insert"
        let got = try await dictate(stop)
        XCTAssertEqual(got.inserted, [Self.recoveredAudio])
        XCTAssertEqual(got.history, got.inserted)
    }

    func testSpokenCheckLeavesAnEmptyAudioDecisionAlone() async throws {
        var take = disputed()
        take.his = ""
        take.everybody = ""
        let got = try await dictate(take)
        XCTAssertEqual(got.inserted, [])
        XCTAssertEqual(got.history, [""])
        XCTAssertNil(take.checked?.get())
    }

    func testHisMouthWritesTheTakeFromTheHalfCleanedSoundInOneReading() async throws {
        var signs: [TakeSigns] = []
        let take = try await dictate(Take(), onSigns: { signs.append($0) })
        XCTAssertEqual(signs.first?.sawLips, true)
        XCTAssertNotNil(signs.first?.withoutLips)
        XCTAssertEqual(take.inserted, ["I can hear you."])
        XCTAssertEqual(take.history, take.inserted)
        XCTAssertEqual(take.readings, ["eyes 0.25"])
    }

    func testWhisperTrialReadsLockedAudioFirstThenOnlyAnAlignedFace() async throws {
        let baseline = try await dictate(Take(whispers: true))
        XCTAssertEqual(baseline.inserted, ["Somebody is speaking to me."])
        XCTAssertEqual(baseline.readings, ["his 0.5"])
        let result = try await dictate(Take(whispers: true, whisperTrial: true))
        XCTAssertEqual(result.inserted, ["I can hear you."])
        XCTAssertEqual(result.history, result.inserted)
        XCTAssertEqual(result.readings, ["his 0.5", "eyes 0.5"])
        XCTAssertTrue(result.words.isEmpty)
    }

    func testUncertainWrongMissingAndQuietMouthCannotOverruleTheWhisper() async throws {
        for trial in [
            Take(score: -1, whispers: true, whisperTrial: true),
            Take(score: 0.94, whispers: true, whisperTrial: true),
            Take(faces: 12, whispers: true, whisperTrial: true),
            Take(hasCamera: false, whispers: true, whisperTrial: true),
            Take(whispers: true, whisperTrial: true, hasGuard: false),
            Take(likeness: Array(repeating: 0.8, count: 25), whispers: true, whisperTrial: true)
        ] {
            let result = try await dictate(trial)
            XCTAssertEqual(result.inserted, ["Somebody is speaking to me."])
            XCTAssertEqual(result.history, result.inserted)
            XCTAssertEqual(result.readings, ["his 0.5"])
        }
    }

    func testRevocationLateAnswersAndUnsafeEditsKeepTheLockedWhisper() async throws {
        for trial in [
            Take(eyes: nil, whispers: true, whisperTrial: true),
            Take(eyes: "", whispers: true, whisperTrial: true),
            Take(eyes: "Yes.", whispers: true, whisperTrial: true),
            Take(eyes: "Ship it. Send it.", whispers: true, whisperTrial: true),
            Take(whispers: true, whisperTrial: true, eyesAfter: .milliseconds(130), clock: HandClock()),
            Take(whispers: true, whisperTrial: true, stopAt: "insert"),
            Take(whispers: true, whisperTrial: true, stopAt: "language"),
        ] {
            let result = try await dictate(trial)
            XCTAssertEqual(result.inserted, ["Somebody is speaking to me."])
            XCTAssertEqual(result.history, result.inserted)
            XCTAssertEqual(result.readings, ["his 0.5", "eyes 0.5"])
        }
    }

    func testNoWhisperEnrollmentLeavesOrdinaryCameraBehaviorAlone() async throws {
        let original = try await dictate(Take())
        let withTrial = try await dictate(Take(whisperTrial: true))
        XCTAssertEqual(original, withTrial)
    }

    func testWhisperPermissionCanExpireAfterReadingBeforeInsertion() async throws {
        let trial = Take(whispers: true, whisperTrial: true, trialRevoked: MeasurementBox<Bool>())
        let result = try await dictate(trial)
        XCTAssertEqual(result.readings, ["his 0.5", "eyes 0.5"])
        XCTAssertEqual(result.inserted, ["Somebody is speaking to me."])
        XCTAssertEqual(result.history, result.inserted)
    }

    func testShortWhisperCannotGrowPastAnEnabledSpeakerReview() async throws {
        var take = Take(eyes: "Somebody else is speaking to me.", his: "Somebody spoke to me.",
                        whispers: true, whisperTrial: true, reviewsSpeaker: true)
        let checked = try await dictate(take)
        XCTAssertEqual(checked.inserted, ["Somebody spoke to me."])
        XCTAssertEqual(checked.readings, ["his 0.5"])
        take.reviewsSpeaker = false
        let ordinary = try await dictate(take)
        XCTAssertEqual(ordinary.inserted, ["Somebody else is speaking to me."])
        XCTAssertEqual(ordinary.readings, ["his 0.5", "eyes 0.5"])
    }

    func testARealEmptyEyesAnswerSuppressesStrangersEvenWhenPlainHasWords() async throws {
        let take = try await dictate(Take(first: "I am in the room.", eyes: "", his: "The other voice.", lips: ""))
        XCTAssertTrue(take.inserted.isEmpty)
        XCTAssertEqual(take.history, [""])
    }

    func testDisagreementCanReplaceTheFirstTextBeforePaste() async throws {
        let take = try await dictate(Take(first: "The other voice.", his: "Somebody is speaking."))
        XCTAssertEqual(take.inserted, ["I can hear you."])
        XCTAssertEqual(take.history, take.inserted)
    }

    func testVoice51HeardNothingButBelievedMouthMayRecoverOwner() async throws {
        let take = try await dictate(Take(first: "", isCleaned: true))
        XCTAssertEqual(take.readings, ["eyes 0.25"])
        XCTAssertEqual(take.inserted, ["I can hear you."])
        XCTAssertEqual(take.history, take.inserted)
    }

    func testBelievedSilenceStaysInHistoryForRetry() async throws {
        let take = try await dictate(Take(first: "", eyes: "", lips: ""))
        XCTAssertEqual(take.readings, ["eyes 0.25"])
        XCTAssertEqual(take.inserted, [])
        XCTAssertEqual(take.history, [""])
    }

    func testNoProvenMouthCannotInventAnAnswer() async throws {
        for scene in [Take(first: "", hasCamera: false), Take(first: "", hasGuard: false),
                      Take(first: "", score: -0.6, his: nil), Take(first: "", faces: 12, his: nil)] {
            let take = try await dictate(scene)
            XCTAssertTrue(take.inserted.isEmpty)
            XCTAssertFalse(take.readings.contains("all 0.25"))
        }
    }

    func testRunawayLockedAnswerIsRefusedEvenWhenGuardSaysNo() async throws {
        let long = (1...20).map(String.init).joined(separator: " ")
        let take = try await dictate(Take(first: "I can hear you.", score: -0.6, eyes: nil, his: long))
        XCTAssertEqual(take.inserted, ["I can hear you."])
        XCTAssertEqual(take.readings, ["his 0.25"])
    }

    func testWithoutACleanerTheRecordedSoundIsRead() async throws {
        let take = try await dictate(Take(isCleaned: false))
        XCTAssertEqual(take.inserted, ["I can hear you."])
        XCTAssertEqual(take.readings, ["eyes 0.5"])
    }

    func testWhereNobodyHeardAWordHisMouthMayStillWrite() async throws {
        let take = try await dictate(Take(first: ""))
        XCTAssertEqual(take.inserted, ["I can hear you."])
        // But only for somebody who dictates in English.
        let other = try await dictate(Take(first: "", isEnglishNext: false))
        XCTAssertEqual(other.inserted, [])
        XCTAssertEqual(other.readings, [])
    }

    /// What the first one writes of two voices is often so broken that the system can't
    /// tell the language. After an English take the common words may.
    func testBrokenWordsAfterAnEnglishTakeAreEnglishToo() async throws {
        let broken = try await dictate(Take(soundsEnglish: false))
        XCTAssertEqual(broken.inserted, ["I can hear you."])
        for take in [
            Take(isEnglishNext: false, soundsEnglish: false),
            Take(first: "Wir sehen uns morgen wieder am Bahnhof.", soundsEnglish: false)
        ] {
            let other = try await dictate(take)
            XCTAssertFalse(other.readings.contains { $0.hasPrefix("eyes") })
        }
    }

    /// Everything as without a camera, down to who reads which sound.
    func testWhereTheCameraHasNoSayTheTakeIsAsWithoutIt() async throws {
        let first = "I think we should all meet again on Monday."
        let his = "I think we should all meet again on Tuesday."
        func take(_ change: (inout Take) -> Void) -> Take {
            var take = Take(first: first, eyes: "I can hear you.", his: his, everybody: his)
            change(&take)
            return take
        }
        // Somebody else is heard, but he is the louder one.
        let near: [Float] = Array(repeating: 0.8, count: 13) + Array(repeating: 0.1, count: 12)
        for (name, one) in [
            ("nobody else", take { $0.likeness = Array(repeating: 0.8, count: 25) }),
            ("no face", take { ($0.faces, $0.likeness) = (12, near) }),
            ("another mouth", take { ($0.score, $0.likeness) = (-0.6, near) }),
            ("no guard", take { $0.hasGuard = false })
        ] {
            var without = one
            without.hasCamera = false
            let (seen, plain) = try await (dictate(one), dictate(without))
            XCTAssertEqual(seen.inserted, plain.inserted, name)
            XCTAssertEqual(seen.readings, plain.readings, name)
            XCTAssertEqual(plain.inserted.count, 1, name)
        }
    }

    func testAMouthNobodyIsSureOfMaySayThatHeIsSilentAndNothingElse() async throws {
        let silent = try await dictate(Take(score: 0, eyes: "", lips: ""))
        XCTAssertEqual(silent.inserted, [])
        XCTAssertEqual(silent.history, [""])
        XCTAssertEqual(silent.readings, ["eyes 0.25"])

        let first = "I think we should all meet again on Monday."
        let his = "I think we should all meet again on Tuesday."
        let speaks = try await dictate(Take(first: first, score: 0, his: his, everybody: his))
        XCTAssertEqual(speaks.inserted, [his])
    }

    /// Where somebody else is louder than he is, a mouth nobody believes leaves the take
    /// to the second one with the Lock alone. Its text stands, however far it is from
    /// what the first one heard.
    func testARejectedFaceDoesNotCreditVoiceLockWordsToTheLips() async throws {
        for faces in [12, 25] {
            var take = Take(first: "I think we should all meet again on Monday.")
            take.faces = faces
            if faces == 25 { take.score = -0.6 }
            var signs: [TakeSigns] = []
            let written = try await dictate(take, onSigns: { signs.append($0) })
            XCTAssertEqual(written.readings, ["his 0.25"])
            XCTAssertEqual(written.inserted, ["Somebody is speaking to me."])
            XCTAssertEqual(signs.count, 1)
            XCTAssertNil(signs.first?.counted(at: .now).lipWords)
            XCTAssertNil(signs.first?.withoutLips)
        }
    }

    func testWhereTheMouthHasNoSayAndHeIsDrownedOutTheLockWrites() async throws {
        let first = "I think we should all meet again on Monday."
        for (name, change) in [
            ("nobody can tell", { $0.score = 0 }), ("another mouth", { $0.score = -0.6 }), ("no face", { $0.faces = 12 })
        ] as [(String, (inout Take) -> Void)] {
            var one = Take(first: first)
            change(&one)
            let take = try await dictate(one)
            XCTAssertEqual(take.inserted, ["Somebody is speaking to me."], name)
            XCTAssertTrue(take.readings.contains("his 0.25"), name)
            // The Lock hears nobody: these were somebody else's words.
            one.his = ""
            let empty = try await dictate(one)
            XCTAssertEqual(empty.inserted, [], name)
            // It could not read. Nothing is lost.
            one.his = nil
            let failed = try await dictate(one)
            XCTAssertEqual(failed.inserted, [first], name)
        }
    }

    /// The mouth is refused long before the cleaner is through. What the Lock then reads is still the
    /// cleaned sound.
    func testARefusedMouthLeavesTheCleanedSoundToTheLock() async throws {
        let take = try await dictate(Take(score: -0.6, eyes: nil, mixAfter: .milliseconds(150)))
        XCTAssertEqual(take.inserted, ["Somebody is speaking to me."])
        XCTAssertEqual(take.readings.filter { $0.hasPrefix("his") }, ["his 0.25"])
    }

    func testBothHaveToSayThatHeIsSilent() async throws {
        let lips = try await dictate(Take(eyes: "", lips: "I was speaking quietly."))
        XCTAssertEqual(lips.inserted, ["I was speaking quietly."])
        let refused = try await dictate(Take(score: -0.6, eyes: "", lips: ""))
        XCTAssertEqual(refused.inserted.count, 1)
    }

    func testAMouthThatMadeTheSoundIsNeverSilent() async throws {
        let take = try await dictate(Take(eyes: "", lips: "", match: 5))
        XCTAssertEqual(take.inserted, ["The whole room is speaking."])
        let other = try await dictate(Take(eyes: "", lips: "", match: 4))
        XCTAssertEqual(other.inserted, [])
    }

    func testLongBystanderSpeechDoesNotUndoTwoSilentReadingsEvenInSync() async throws {
        let rows = (0..<60).flatMap { i -> [Float] in [0.1, 0.1, i.isMultiple(of: 2) ? -1 : -2, 1] }
        var take = Take(faces: 60, eyes: "", his: "", lips: "", match: 7, lockRows: rows)
        let silent = try await dictate(take)
        XCTAssertEqual(silent.inserted, [])
        XCTAssertEqual(silent.history, [""])
        XCTAssertEqual(silent.readings, ["eyes 0.25"])

        // A stranger can also be the visible person. A weaker camera
        // match cannot give that person more permission to write.
        for confidence: Float in [0, -0.6] {
            take.score = confidence
            let result = try await dictate(take)
            XCTAssertEqual(result.inserted, [])
            XCTAssertEqual(result.history, [""])
            XCTAssertFalse(result.readings.contains("all 0.25"))
        }
        take.faces = 12
        let missing = try await dictate(take)
        XCTAssertEqual(missing.inserted, [])
        XCTAssertEqual(missing.history, [""])
        XCTAssertFalse(missing.readings.contains("all 0.25"))
    }

    func testLongMouthRescueKeepsAnOwnerWhoIsAudibleOnlyInQuietSteps() async throws {
        let rows = (0..<60).flatMap { i -> [Float] in i < 15 ? [0.1, 0.54, -2, 1] : [0.1, 0.1, -1, 1] }
        let result = try await dictate(Take(faces: 60, eyes: "", his: "", lips: "", match: 7, lockRows: rows))
        XCTAssertEqual(result.inserted, ["The whole room is speaking."])
        XCTAssertEqual(result.history, result.inserted)
        XCTAssertEqual(result.readings, ["eyes 0.25", "all 0.25"])
    }

    func testRoomRescueChecksTheRecordedSpokenAndWhisperedMarks() {
        let rows = (0..<60).flatMap { i -> [Float] in [0.1, 0.1, i.isMultiple(of: 2) ? -1 : -2, 1] }
        let steps = (0..<60).map { i in
            WhisperMode.Step(spokenLong: 0.1, whisperedLong: 0.4, loudness: rows[4 * i + 2], isVoiced: true)
        }
        XCTAssertTrue(BlankTake.hearsOnlyABystander(.init(mark: [1], lock: rows)))
        XCTAssertFalse(BlankTake.hearsOnlyABystander(.init(mark: [1], lock: rows, whisperSteps: steps)))
        XCTAssertFalse(BlankTake.hearsOnlyABystander(.init(mark: [1], lock: rows, spokenWholeSimilarity: 0.2)))
        XCTAssertFalse(BlankTake.hearsOnlyABystander(.init(mark: [1], lock: rows, spokenWholeSimilarity: .nan)))
        XCTAssertFalse(BlankTake.hearsOnlyABystander(.init(mark: [1], lock: rows, whisperSteps: [steps[0]])))
    }

    func testNothingIsLeftEmptyWhereHeIsHeardWithTheMouthAndWithoutIt() async throws {
        for score: Float in [0, -0.6] {
            let take = try await dictate(Take(first: "", score: score))
            XCTAssertEqual(take.inserted, ["Somebody is speaking to me."])
            // The mouth hears nobody. Somebody else's has no say in that either.
            let alone = try await dictate(Take(first: "", score: score, eyes: "", lips: ""))
            XCTAssertEqual(alone.inserted, score == 0 ? [] : ["Somebody is speaking to me."])
        }
    }

    func testALoopIsNoAnswer() async throws {
        let loop = String(repeating: "all ", count: 14)
        let lips = try await dictate(Take(eyes: loop, lips: "I was speaking quietly."))
        XCTAssertEqual(lips.inserted, ["I was speaking quietly."])
        let his = try await dictate(Take(eyes: loop, lips: loop))
        XCTAssertEqual(his.inserted, ["Somebody is speaking to me."])
    }

    func testAKeyTheFirstOneDidNotHearIsNotPressed() async throws {
        let first = "I think we should all meet again on Monday."
        let take = try await dictate(Take(first: first, eyes: "I think we should meet. Send it."))
        XCTAssertEqual(take.inserted, [first])
    }

    func testNobodyBeginsTheSameWorkAgainWhereTheMouthIsLate() async throws {
        let first = "I think we should all meet again on Monday."
        let take = try await dictate(Take(first: first, eyesAfter: .seconds(1)))
        XCTAssertEqual(take.inserted, [first])
        XCTAssertEqual(take.readings, ["eyes 0.25"])
    }
}

extension EnglishEyesTakeTests {
    func testCounselAnUnaskedReaderIsNotASecondVoteForSilence() async throws {
        let split = Array(repeating: Float(0.1), count: 5) + Array(repeating: Float(0.8), count: 20)
        let voice = LeadingEarSource.Voice(mark: [1], lock: split.flatMap { [$0, $0, 1, 1] })
        XCTAssertTrue(TaughtEnglish.hearsOthers(voice))
        XCTAssertFalse(EyesDoor.isOpen(EyesDoor.score(rows: voice.lock)))
        for score: Float in [0, 2] {
            let first = "I can hear you."
            let take = try await dictate(Take(first: first, score: score, eyes: "", his: first,
                                              everybody: first, likeness: split))
            XCTAssertEqual(take.inserted, [first], "score \(score) reads \(take.readings)")
            XCTAssertEqual(take.history, [first])
        }
    }
}

extension EnglishEyesTakeTests {
    func testCameraSwitchedOffDuringASelectionEditKeepsTheAudioInstruction() async throws {
        let first = "Keep the last sentence."
        let take = try await dictate(Take(first: first, eyes: "Keep the first sentence.", stopAt: "edit"))
        XCTAssertTrue(take.inserted.isEmpty)
        XCTAssertEqual(take.history, [first])
    }

    func testCounselCameraSwitchedOffDuringRead() async throws {
        let plain = "I think we should meet on Monday."
        let other = "I think we should meet on Friday."
        for step in ["eyes", "his", "all", "insert"] {
            var scene = Take(first: plain, eyes: other, his: plain, everybody: plain, stopAt: step)
            if step != "insert" { scene.cameraStopped = ReadyLatch<Bool>() }
            if step == "his" { scene.score = 0; scene.his = other }
            if step == "all" { scene.eyes = ""; scene.lips = ""; scene.match = 5; scene.everybody = other }
            let take = try await dictate(scene)
            XCTAssertEqual(take.inserted, [plain], "\(step) read \(take.readings)")
            XCTAssertEqual(take.history, [plain], step)
        }
    }
}

extension EnglishEyesTakeTests {
    func testCounselWordlessWithoutCleanerAlsoRequiresEnglishPrediction() async throws {
        let take = try await dictate(Take(first: "", isCleaned: false, isEnglishNext: false))
        XCTAssertEqual(take.inserted, [], "readings \(take.readings)")
        XCTAssertEqual(take.readings, [])
    }
}

extension EnglishEyesTakeTests {
    func testCounselLockOnlyCameraReadChangesMicrophone() async throws {
        for cleaned in [true, false] {
            let mic = MeasurementBox<Bool>()
            let text = "We left the blue folders beside the printer."
            let result = try await dictate(Take(first: text, score: 0, eyes: text, his: "", isCleaned: cleaned, changed: mic))
            XCTAssertEqual(mic.get(), true)
            XCTAssertEqual(result.inserted, [text], "cleaned \(cleaned), readings \(result.readings)")
            XCTAssertEqual(result.history, [text])
        }
    }
}

extension EnglishEyesTakeTests {
    func testCounselCameraPreservesANonLatinName() async throws {
        let first = "Please send it to Анна."
        let take = try await dictate(Take(first: first))
        XCTAssertEqual(take.inserted, [first])
        XCTAssertEqual(take.history, [first])
        XCTAssertTrue(take.readings.isEmpty)
    }
}

extension EnglishEyesTakeTests {
    func testCameraSwitchOffMatchesNoCameraSource() async throws {
        for first in ["We should meet on Monday.", "Please send it to Анна.", ""] {
            let decoded = MeasurementBox<Bool>()
            let take = Take(first: first, his: nil, everybody: nil, lips: "We should meet on Friday.",
                            hasCamera: false, isEnglishNext: false, stopAt: "insert", decoded: decoded)
            let off = try await dictate(take)
            let absent = try await dictate(take, configureCamera: false)
            XCTAssertNil(decoded.get())
            XCTAssertEqual(off, absent)
            XCTAssertEqual(off.history, [first])
        }
    }

    func testCleanerCameraRevokedAtPasteKeepsTheAudioReading() async throws {
        let first = "We should meet on Monday."
        let other = "We should meet on Friday."
        for helper in [true, false] {
            let decoded = MeasurementBox<Bool>()
            var take = Take(first: first, eyes: other, his: nil, everybody: nil, lips: other, hasGuard: false,
                            hasHelper: helper, decoded: decoded)
            let on = try await dictate(take)
            XCTAssertEqual(on.inserted, [other])
            for step in ["insert", "language", "edit"] where helper || step != "language" {
                take.stopAt = step
                decoded.set(false)
                let off = try await dictate(take)
                XCTAssertEqual(decoded.get(), true)
                XCTAssertEqual(off.inserted, step == "edit" ? [] : [first], step)
                XCTAssertEqual(off.history, [first], step)
                XCTAssertEqual(off.words.joined(separator: " "), first, step)
            }
        }
    }

    func testCleanerCameraRevokedDuringCleaningStopsDecodeAndMouthSync() async throws {
        for step in ["decode", "decoded"] {
            let decoded = MeasurementBox<Bool>(), synced = MeasurementBox<Bool>()
            let first = "We should meet on Monday."
            let result = try await dictate(Take(first: first, eyes: "", his: nil, everybody: nil, lips: "",
                                                stopAt: step, decoded: decoded, changeAtMatch: synced))
            XCTAssertEqual(decoded.get(), step == "decoded", step)
            XCTAssertNil(synced.get(), step)
            XCTAssertEqual(result.inserted, [first], step)
            XCTAssertEqual(result.history, [first], step)
        }
    }

    func testCleanerCameraUsesThePredictionAtKeyDownForWordlessTakes() async throws {
        for english in [false, true] {
            let decoded = MeasurementBox<Bool>()
            let text = "I can hear you."
            let result = try await dictate(Take(first: "", his: nil, everybody: nil, lips: text, hasGuard: false,
                                                isEnglishNext: english, readsWordless: false, decoded: decoded,
                                                nextPrediction: !english))
            XCTAssertEqual(decoded.get() == true, english)
            XCTAssertEqual(result.inserted, english ? [text] : [])
            XCTAssertEqual(result.history, [english ? text : ""])
        }
    }

    func testCameraDiscardsAPreliminaryAnswerWhenTheFinalReadingHasANonLatinName() async throws {
        let final = "Please send it to Анна after lunch."
        let early = "Please send it to Anna after lunch."
        for take in [
            Take(first: final, eyes: "Please send it after lunch.", preliminary: "Please send it."),
            Take(first: final, score: 0, his: early, preliminary: early),
            Take(first: final, eyes: "", his: "", lips: "", preliminary: early),
            Take(first: final, eyes: early, isCleaned: false, preliminary: early)
        ] {
            let result = try await dictate(take)
            XCTAssertEqual(result.inserted, [final])
            XCTAssertEqual(result.history, [final])
        }
    }

    func testCleanerCameraLeavesANonLatinNameInAnEnglishSentenceAlone() async throws {
        let first = "I want you to send it to Лена after the meeting."
        let decoded = MeasurementBox<Bool>()
        let result = try await dictate(Take(first: first, his: nil, everybody: nil,
                                            lips: "I want you to send it to Linda after the meeting.", decoded: decoded))
        XCTAssertNil(decoded.get())
        XCTAssertEqual(result.inserted, [first])
        XCTAssertEqual(result.history, [first])
    }

    func testCameraRechecksLockAfterMouthSyncUnlessBothReadersHeardSilence() async throws {
        let first = "We left the blue folders beside the printer."
        for cleaned in [true, false] {
            let mic = MeasurementBox<Bool>()
            let result = try await dictate(Take(first: first, score: 0, eyes: first, his: "", isCleaned: cleaned,
                                                changeAtMatch: mic))
            XCTAssertEqual(mic.get(), true)
            XCTAssertEqual(result.inserted, [first])
            XCTAssertEqual(result.history, [first])
        }
        let mic = MeasurementBox<Bool>()
        let silent = try await dictate(Take(first: first, score: 0, eyes: "", lips: "", changeAtMatch: mic))
        XCTAssertEqual(mic.get(), true)
        XCTAssertEqual(silent.inserted, [])
        XCTAssertEqual(silent.history, [""])
    }

    func testCameraRechecksLockAfterRescuingAnOrdinaryEnglishSuppression() async throws {
        // The loudest frames have no voice. The mouth defers to the ordinary
        // reader, which hears a stranger in every voiced frame.
        let rows = (0..<25).flatMap { i -> [Float] in i < 19 ? [0.1, 0.1, 1, 1] : [0.8, 0.8, 2, 0] }
        let first = "We left the blue folders beside the printer."
        var take = Take(first: first, score: 0, eyes: "", his: "", lockRows: rows)
        let unchanged = try await dictate(take)
        XCTAssertEqual(unchanged.history, [""])
        let mic = MeasurementBox<Bool>()
        take.changeAtMatch = mic
        let result = try await dictate(take)
        XCTAssertEqual(mic.get(), true)
        XCTAssertEqual(result.inserted, [first])
        XCTAssertEqual(result.history, [first])
    }
}

extension EnglishEyesTakeTests {
    private static let sentence = "We will meet you down at the busy station tomorrow."

    func testSilenceReviewNeedsTwoCompleteAnswersOrAVeryCloseLongMatch() async throws {
        let words = Self.sentence
        var take = Take(first: words, eyes: "", his: "", everybody: nil, lips: words,
                        reviewsSpeaker: true, reviewsSilence: true)
        let noVoice = try await dictate(take)
        XCTAssertEqual(noVoice.held, words)
        XCTAssertFalse(noVoice.readings.contains("all 0.5"))
        for his in [nil, Optional("..."), Optional(" "), Optional("Yes we can.")] {
            take.his = his
            let missing = try await dictate(take)
            XCTAssertNil(missing.held)
            XCTAssertFalse(missing.readings.contains("all 0.5"))
        }
        take.his = words
        for free in [nil, Optional(""), Optional("We will meet you up by the busy station tonight.")] {
            take.everybody = free
            let answer = try await dictate(take)
            XCTAssertNil(answer.held)
            XCTAssertEqual(answer.inserted, [words])
        }
        take.everybody = "We will meet you down at the bus station tomorrow."
        let close = try await dictate(take)
        XCTAssertEqual(close.held, words)
        XCTAssertEqual(close.readings.filter { $0 == "his 0.25" }.count, 1)
    }

    func testSilenceReviewLeavesMissingFacesMissingReadersAndShortSpeechAlone() async throws {
        let words = Self.sentence
        let trial = Take(first: words, eyes: "", his: words, everybody: words, lips: words,
                         reviewsSpeaker: true, reviewsSilence: true)
        var cases = Array(repeating: trial, count: 12)
        cases[0].eyes = nil
        cases[1].eyes = " "
        cases[2].eyes = "..."
        cases[3].faces = 12
        cases[4].score = -1
        cases[5].hasGuard = false
        cases[6].hasCamera = false
        cases[7].reviewsSpeaker = false
        cases[8].soundsEnglish = false
        cases[8].isEnglishNext = false
        cases[9].eyesAfter = .seconds(5)
        cases[10].hasHelper = false
        cases[11].first = "We will meet you down there."
        cases[11].lips = cases[11].first
        for (i, example) in cases.enumerated() {
            let result = try await dictate(example)
            XCTAssertNil(result.held, "case \(i)")
            XCTAssertFalse(result.readings.contains("all 0.5"), "case \(i)")
        }
    }

    func testSilenceReviewRechecksTheMicrophoneAndCameraAtInsertion() async throws {
        let words = Self.sentence
        let trial = Take(first: words, eyes: "", his: words, everybody: words, lips: words,
                         reviewsSpeaker: true, reviewsSilence: true)
        var cases = Array(repeating: trial, count: 4)
        cases[0].changed = MeasurementBox<Bool>()
        cases[1].stopAt = "insert"
        cases[2].stopAt = "language"
        cases[3].stopAt = "his"
        cases[3].cameraStopped = ReadyLatch<Bool>()
        for (i, example) in cases.enumerated() {
            let result = try await dictate(example)
            XCTAssertNil(result.held, "case \(i)")
            XCTAssertEqual(result.inserted, [words], "case \(i)")
        }
    }

    func testSilenceReviewAbstainsWhenLateOrTurnedOffDuringARead() async throws {
        let words = Self.sentence
        for delayed in [false, true] {
            var take = Take(first: words, eyes: "", his: words, everybody: words, lips: words,
                            reviewsSpeaker: true, reviewsSilence: true)
            if delayed { take.roomWait = .seconds(2) }
            else { take.declineWhileReading = MeasurementBox<Bool>() }
            let answer = try await dictate(take)
            XCTAssertTrue(answer.readings.contains("all 0.5"))
            XCTAssertEqual(answer.inserted, [words])
            XCTAssertEqual(answer.history, [words])
            XCTAssertNil(answer.held)
        }
    }

    func testSameWordsInAShortResponseOrALoopDoNotCount() {
        let words = "We will meet there this very evening."
        let loop = Array(repeating: "wait for me", count: 12).joined(separator: " ")
        XCTAssertFalse(EnglishEyesAnswer.agrees(words, words, seconds: 5))
        XCTAssertFalse(EnglishEyesAnswer.agrees(loop, loop, seconds: 15))
        XCTAssertFalse(EnglishEyesAnswer.agrees(Self.sentence, Self.sentence, seconds: 0.3))
        XCTAssertFalse(EnglishEyesAnswer.agrees(Self.sentence, Self.sentence, seconds: 0))
        XCTAssertTrue(EnglishEyesAnswer.agrees(Self.sentence, Self.sentence.lowercased(), seconds: 4))
    }
}
