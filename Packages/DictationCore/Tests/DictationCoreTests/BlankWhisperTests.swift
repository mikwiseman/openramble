import Foundation
import XCTest
@testable import DictationCore

/// A whisper of a person whose Lock knows only their voice was thrown away with "Your voice
/// wasn't heard", in a quiet room with nobody else in it.
final class BlankWhisperTests: XCTestCase {
    /// Four seconds: hiss in bursts as breath, a hum with overtones as a voice, and the room.
    static func sound(breath: Double, voice: Double, room: Double = 0.0004) -> [Float] {
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var last = 0.0
        return (0..<64_000).map { i in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2 - 1
            let hiss = white - 0.65 * last
            last = white
            let turn = 2 * Double.pi * Double(i) / 16_000
            let burst = pow(max(0, sin(turn * 1.3)), 2)
            let folds = sin(turn * 150) + 0.5 * sin(turn * 300) + 0.02 * sin(turn * 2_100)
            return Float((room + breath * burst) * hiss + voice * burst * folds)
        }
    }

    static func inTheHum(_ said: [Float], hum: Double) -> [Float] {
        said.indices.map { i in
            let turn = 2 * Double.pi * Double(i) / 16_000
            return said[i] + Float(hum * (sin(turn * 117) + 0.6 * sin(turn * 234 + 1) + 0.4 * sin(turn * 351 + 2)))
        }
    }

    /// The first whisper of an evening, 2 dB over a room that hums: Ramble called it somebody
    /// else's voice, because the hum has a pitch. Whoever talks there has more of it than the hum.
    func testTheHumOfTheRoomIsNobodysVoice() {
        let whisper = BlankWhisper.signs(of: Self.inTheHum(Self.sound(breath: 0.004, voice: 0), hum: 0.003))
        XCTAssertGreaterThan(whisper.pitch ?? 0, VoiceLockGate.defaultMostPitchOfAWhisper)
        XCTAssertGreaterThan(whisper.breathRiseDB, VoiceLockGate.defaultMinWhisperBreathRiseDB)
        XCTAssertTrue(BlankWhisper.isTheHumOfTheRoom(whisper), "\(whisper)")
        XCTAssertFalse(BlankWhisper.isAVoice(whisper))
        XCTAssertFalse(BlankWhisper.isOne(whisper), "its words aren't offered without the Lock for that")

        let talk = BlankWhisper.signs(of: Self.inTheHum(Self.sound(breath: 0.004, voice: 0.02), hum: 0.003))
        XCTAssertFalse(BlankWhisper.isTheHumOfTheRoom(talk), "\(talk)")
        XCTAssertTrue(BlankWhisper.isAVoice(talk))

        // Somebody who talks without a pause has no quiet part, and stands far over the room.
        func signs(over: Double, more: Double?) -> VoiceLockWhisperSigns {
            .init(voiceBandDBFS: -40, voicingRatio: 1, breathRiseDB: 9, pitch: 0.7, overRoomDB: over, pitchOverRoom: more)
        }
        XCTAssertTrue(BlankWhisper.isAVoice(signs(over: 7.3, more: -0.02)))
        XCTAssertFalse(BlankWhisper.isAVoice(signs(over: 2.1, more: -0.02)))
        XCTAssertTrue(BlankWhisper.isAVoice(signs(over: 2.1, more: nil)), "nobody measured it")
    }

    func testOnlyBreathWithoutAPitchIsAWhisper() {
        XCTAssertTrue(BlankWhisper.isOne(Self.sound(breath: 0.01, voice: 0)))
        // Soft, barely over the room.
        XCTAssertTrue(BlankWhisper.isOne(Self.sound(breath: 0.002, voice: 0)))
        XCTAssertFalse(BlankWhisper.isOne(Self.sound(breath: 0.01, voice: 0.05)))
        // The room alone, silence and nothing at all.
        XCTAssertFalse(BlankWhisper.isOne(Self.sound(breath: 0, voice: 0)))
        XCTAssertFalse(BlankWhisper.isOne([Float](repeating: 0, count: 64_000)))
        XCTAssertFalse(BlankWhisper.isOne([]))
    }

    func testTheJournalGetsNumbersOnly() throws {
        let mark = [Float](repeating: 1, count: VoiceLockGate.embeddingDimension)
        let spoken = VoiceLockProfile(embedding: mark, enrolledSeconds: 20, sampleCount: 4, enrolledDeviceUID: nil, prototypes: [
            VoiceLockPrototype(
                slot: .anchorClean, embedding: mark, voicedSeconds: 20, rmsDBFS: -31.4, immutable: true, updatedAt: Date()
            )
        ])
        let signs = VoiceLockWhisperSigns(voiceBandDBFS: -52.6, voicingRatio: 1, breathRiseDB: .infinity, pitch: 0.17)
        let piece = WhisperNumbers(lesson: .notAWhisper, signs: signs, spoken: spoken, embedding: mark)
        let line = String(decoding: try JSONEncoder().encode(piece), as: UTF8.self)
        XCTAssertEqual(try JSONDecoder().decode(WhisperNumbers.self, from: Data(line.utf8)), piece)
        XCTAssertEqual(piece.outcome, .notAWhisper)
        XCTAssertEqual(piece.pitchPercent, 17)
        XCTAssertNil(piece.breathRiseDB, "what can't be measured is left out")
        XCTAssertEqual(piece.lowSoundDBFS, -53)
        XCTAssertEqual(piece.lessonLowSoundDBFS, -31)
        XCTAssertEqual(piece.likenessPercent, 100)
        XCTAssertEqual(WhisperNumbers(lesson: nil, signs: nil, spoken: spoken).outcome, .counted)
    }

    /// A recording for which the three microphones were aimed.
    private actor AimedCapture: AudioCapturing {
        let samples: [Float], signs: AimSigns?
        private let file = URL(fileURLWithPath: "/tmp/fake-take.wav")
        init(_ samples: [Float], _ signs: AimSigns?) { (self.samples, self.signs) = (samples, signs) }
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 4) }
        func freezeRecording() async throws -> CapturedRecording {
            var recording = CapturedRecording(url: file, duration: 4, samples: samples)
            recording.aimSigns = signs
            return recording
        }
        func abortRecording() async {}
    }

    @MainActor
    private func take(
        _ samples: [Float], isLocked: Bool = true, words: String? = "meet me at nine", aim: AimSigns? = nil,
        app: String? = nil, busy: HandClock? = nil, prepare: (DictationController) -> Void = { _ in }
    ) async throws -> (controller: DictationController, asked: Int, finished: [FinishedTake], notices: [DictationNotice], pasted: [String]) {
        let capture = AimedCapture(samples, aim), inserter = FakeInserter(), overlay = FakeOverlay()
        inserter.frontmost = app.map { TargetApplication(bundleIdentifier: $0, processIdentifier: 7, localizedName: "") }
        let nothing = ASRResult(text: "", audioDuration: 4, processingDuration: 0.01, usedSpeakerConditioning: isLocked)
        let controller = DictationController(
            capture: capture, transcribe: { _ in nothing },
            transcribeSamples: { _ in busy?.advance(by: .seconds(10)); return nothing },
            inserter: inserter, overlay: overlay, sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        let asked = MeasurementBox<Int>(), isBeside = !BlankWhisper.isOne(samples)
        controller.readWithoutVoiceLock = { heard, besidePeople in
            XCTAssertEqual(heard, samples)
            XCTAssertEqual(besidePeople, isBeside)
            asked.set((asked.get() ?? 0) + 1)
            return words
        }
        var finished: [FinishedTake] = []
        controller.onFinishedTake = {
            finished.append($0)
            return true
        }
        var notices: [DictationNotice] = []
        controller.onNotice = { notices.append($0) }
        prepare(controller)
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(controller.state, .idle)
        try await Task.sleep(for: .milliseconds(50))
        return (controller, asked.get() ?? 0, finished, notices, await inserter.insertedTexts)
    }

    @MainActor
    func testWhereRambleDoubtsItsWordsStayInHistory() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0)
        let take = try await take(whisper) {
            $0.isUntaughtWhisper = { _, _, _ in true }
            $0.offerWhisperLesson = { _ in XCTFail("the words are there") }
        }
        XCTAssertEqual(take.pasted, [], "never by itself")
        XCTAssertEqual(take.notices.count, 1)
        let notice = try XCTUnwrap(take.notices.first)
        XCTAssertEqual(notice.topic, .notYou)
        XCTAssertNil(notice.recoverableText, "nothing waits, and nobody is asked")
        XCTAssertEqual(notice.holdReason, .unverifiedWhisper)
        XCTAssertTrue(notice.isOtherVoice)
        XCTAssertNil(take.controller.pendingRecovery)
        let kept = try XCTUnwrap(take.finished.first)
        XCTAssertEqual(take.finished.count, 1)
        XCTAssertTrue(kept.text.lowercased().hasPrefix("meet me at"), kept.text)
        XCTAssertEqual(kept.holdReason, .unverifiedWhisper)
    }

    /// A model that lost its way writes the same words to the end. Nobody said them.
    @MainActor
    func testWordsThatGoInCirclesDoNotGoIn() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0), sign = AimSigns([0.1, 0, 0, 0, 0.9, 0])?.ofOneMicrophone
        let circles = String(repeating: "meet me at nine ", count: 6)
        let written = try await take(whisper, words: circles, aim: sign)
        XCTAssertEqual(written.asked, 1)
        XCTAssertEqual(written.pasted, [])
        XCTAssertEqual(written.finished.map(\.text), [""], "its sound stays in History")
        XCTAssertEqual(written.notices.count, 1)
    }

    @MainActor
    func testAListWithRepeatedDigitsSurvivesABlankFirstReading() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0), sign = AimSigns([0.1, 0, 0, 0, 0.9, 0])?.ofOneMicrophone
        let list = "zero zero one, zero zero two, zero zero three, zero zero four"
        let written = try await take(whisper, words: list, aim: sign)
        XCTAssertEqual(written.asked, 1)
        XCTAssertEqual(written.pasted, [TextPipeline().run(list).output.text])
        XCTAssertEqual(written.finished.map(\.text), written.pasted)
    }

    @MainActor
    func testALoopingHelperCannotEraseAnUnlockedWhisper() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0), sign = AimSigns([0.1, 0, 0, 0, 0.9, 0])?.ofOneMicrophone
        let first = "Meet me at noon."
        let written = try await take(whisper, aim: sign) {
            $0.readWithoutVoiceLock = { _, besidePeople in
                await LoudEmptyTake.whisper(first, besidePeople: besidePeople, isEnglish: { _ in true }) { _ in
                    String(repeating: "meet me at nine ", count: 6)
                }
            }
        }
        XCTAssertEqual(written.pasted, [first])
        XCTAssertEqual(written.finished.map(\.text), [first])
    }

    @MainActor
    func testAWholePageCannotBeFourSecondsOfWhisper() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0), sign = AimSigns([0.1, 0, 0, 0, 0.9, 0])?.ofOneMicrophone
        let page = (1...48).map { "word\($0)" }.joined(separator: " ")
        let written = try await take(whisper, words: page, aim: sign)
        XCTAssertEqual(written.asked, 1)
        XCTAssertEqual(written.pasted, [])
        XCTAssertEqual(written.finished.map(\.text), [""])
    }

    /// The small network heard the whisper, and nobody talks beside it. So it goes in like every other dictation,
    /// and one click takes it back. Nobody has said that it is the person's, so nothing learns from it.
    @MainActor
    func testTheOnlyWhisperInTheTakeGoesInAtOnce() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0), sign = AimSigns([0.1, 0, 0, 0, 0.9, 0])?.ofOneMicrophone
        var unsure = 0
        let written = try await take(whisper, aim: sign) { controller in
            controller.onTextInserted = { [weak controller] _ in XCTAssertEqual(controller?.unconfirmedWords, .guess) }
            controller.onUnsureWordsWritten = { _, _ in unsure += 1 }
        }
        XCTAssertEqual(written.pasted.map { $0.lowercased().hasPrefix("meet me at") }, [true])
        XCTAssertEqual(unsure, 1)
        XCTAssertTrue(written.notices.isEmpty)
        XCTAssertEqual(written.finished.map(\.holdReason), [nil])
        XCTAssertEqual(written.finished.map(\.isOtherVoice), [false])
        XCTAssertEqual(written.finished.map(\.text), written.pasted)
        // A colleague who talks softly has little pitch, too, but the network hears no whisper.
        let soft = try await take(whisper, aim: AimSigns([0.09, 0, 0.9, 0, 0, 0]))
        XCTAssertEqual(soft.pasted, [])
        XCTAssertEqual(soft.finished.map(\.holdReason), [.unverifiedWhisper])
        // With Rewrite a guess changes no text.
        let rewrite = try await take(whisper, aim: sign) { $0.transformBeforeInsert = { _, _ in "Blue." } }
        XCTAssertEqual(rewrite.pasted, [])
        XCTAssertNil(rewrite.controller.pendingEditInstruction)
        XCTAssertEqual(rewrite.finished.map(\.holdReason), [.unverifiedWhisper])
    }

    /// In a terminal a line break can run what stands before it. Words that Ramble isn't sure of bring none there, and
    /// none into an app that it doesn't know.
    @MainActor
    func testAGuessRunsNothingInATerminal() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0)
        for (app, end) in [("com.apple.Terminal", ""), ("org.alacritty", ""), ("com.apple.Notes", "\n")] {
            let take = try await take(
                whisper, words: "meet me at nine new line", aim: AimSigns([0.1, 0, 0, 0, 0.9, 0])?.ofOneMicrophone, app: app
            )
            XCTAssertEqual(take.pasted.map { $0.lowercased() }, ["meet me at nine" + end], app)
            XCTAssertEqual(take.finished.map(\.text), take.pasted, app)
        }
    }

    /// Four or eight people who talk at once leave no more quiet than a fan does, and a whisper that is softer than
    /// they are brings no pitch. Only the network tells the two rooms apart, and in one of them the words may be theirs.
    @MainActor
    func testAWhisperInACrowdWaitsAndOneBesideAFanDoesNot() async throws {
        let whisper = Self.inTheHum(Self.sound(breath: 0.004, voice: 0), hum: 0.003)
        for (signs, isWritten) in [([1.0, 0, 0, 0, 0, 0], false), ([0.4, 0.3, 0, 0, 0.3, 0], false), ([0, 1, 0, 0, 0, 0], true)] {
            let take = try await take(whisper, aim: AimSigns(signs))
            XCTAssertEqual(take.pasted.count, isWritten ? 1 : 0, "\(signs)")
            XCTAssertEqual(take.finished.map(\.holdReason), [isWritten ? nil : .unverifiedWhisper], "\(signs)")
        }
    }

    /// The same where nobody switched the three microphones on, or there is only one: the network is asked about the
    /// one sound there is, and only once something would wait for a click.
    @MainActor
    func testOneMicrophoneIsEnoughToAskNobody() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0), asked = MeasurementBox<[[Float]]>()
        func says(_ signs: [Double]?) -> (DictationController) -> Void {
            {
                $0.signsOfOneMicrophone = { samples in
                    asked.set((asked.get() ?? []) + [samples])
                    return signs.flatMap { AimSigns($0) }
                }
            }
        }
        // That nobody spoke to this Mac one microphone can't know, so it isn't believed.
        let written = try await take(whisper, prepare: says([0, 0.1, 0, 0, 0.9, 0]))
        XCTAssertEqual(written.pasted.map { $0.lowercased().hasPrefix("meet me at") }, [true])
        XCTAssertTrue(written.notices.isEmpty)
        XCTAssertEqual(asked.get(), [whisper])
        // A colleague who talks softly, a network that isn't there.
        for signs in [[0.05, 0.04, 0.91, 0, 0, 0], nil] as [[Double]?] {
            let waits = try await take(whisper, prepare: says(signs))
            XCTAssertEqual(waits.pasted, [])
            XCTAssertEqual(waits.finished.map(\.holdReason), [.unverifiedWhisper])
        }
        // Where three microphones were aimed, their signs count.
        asked.set([])
        let aimed = try await take(whisper, aim: AimSigns([0, 0, 0.9, 0, 0.1, 0]), prepare: says([0, 1, 0, 0, 0, 0]))
        XCTAssertEqual(aimed.pasted, [])
        // Nobody asks about somebody who talks: their words are never offered.
        let voice = try await take(Self.sound(breath: 0.01, voice: 0.05), prepare: says([0, 1, 0, 0, 0, 0]))
        XCTAssertEqual([voice.pasted, voice.finished.map(\.text)], [[], [""]])
        XCTAssertEqual(asked.get(), [])
    }

    /// The softest whispers the network misses in one microphone. The English model still hears a sentence there, and
    /// for a room without anybody it writes words that it doesn't believe itself.
    @MainActor
    func testASentenceThatIsSurelyOneGoesInAsWell() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0), asked = MeasurementBox<Int>()
        func hears(_ words: [String], sure: Double, network: [Double]? = [0, 0, 0, 0, 1, -40]) -> (DictationController) -> Void {
            {
                $0.signsOfOneMicrophone = { _ in network.flatMap { AimSigns($0) } }
                $0.certainEnglish = { samples in
                    XCTAssertEqual(samples, whisper)
                    asked.set((asked.get() ?? 0) + 1)
                    return words.enumerated().map {
                        TwoReaders.Word(text: $1, certainty: $0 == 0 ? 0.1 : sure, start: Double($0), end: Double($0) + 1)
                    }
                }
            }
        }
        let sentence = ["Meet", "me", "at", "nine"]
        for network in [[0, 0, 0, 0, 1, -40], nil] as [[Double]?] {
            let written = try await take(whisper, prepare: hears(sentence, sure: 0.8, network: network))
            XCTAssertEqual(written.pasted.count, 1)
            XCTAssertTrue(written.notices.isEmpty)
        }
        let room = try await take(whisper, prepare: hears(["It's", "a", "little", "bit"], sure: 0.5))
        XCTAssertEqual(room.pasted, [])
        XCTAssertEqual(room.finished.map(\.holdReason), [.unverifiedWhisper])
        let short = try await take(whisper, prepare: hears(["Thank", "you."], sure: 1))
        XCTAssertEqual(short.pasted, [], "two words are heard in any noise")
        // In another language it is sure of nothing, and the network heard the whisper.
        let heard = try await take(whisper, prepare: hears(sentence, sure: 0, network: [0, 1, 0, 0, 0, 0]))
        XCTAssertEqual(heard.pasted.count, 1)
        XCTAssertEqual(asked.get(), 5)
        // Three microphones that heard no whisper know better, and nobody else is asked.
        let aimed = try await take(whisper, aim: AimSigns([0, 0, 0, 0, 1, -40]), prepare: hears(sentence, sure: 1))
        XCTAssertEqual(aimed.pasted, [])
        XCTAssertEqual(asked.get(), 5)
    }

    /// The English model is as sure of what a colleague says aloud. Where the loud part of a take has a voice in it, only
    /// the network is asked: it never took a voice for a whisper.
    @MainActor
    func testTheEnglishModelIsNotAskedWhereThereMayBeAVoice() async throws {
        let half = Self.sound(breath: 0.01, voice: 0.02).prefix(12_000) + Self.sound(breath: 0.01, voice: 0).dropFirst(12_000)
        XCTAssertTrue(BlankWhisper.isOne(Array(half)), "by its pitch alone it is a whisper")
        for (network, pasted) in [([0, 0, 0, 0.98, 0.02, 0], 0), ([0, 1, 0, 0, 0, 0], 1)] as [([Double], Int)] {
            let take = try await take(Array(half)) {
                $0.signsOfOneMicrophone = { _ in AimSigns(network) }
                $0.certainEnglish = { _ in
                    ["Meet", "me", "at", "nine"].map { TwoReaders.Word(text: $0, certainty: 1, start: 0, end: 1) }
                }
            }
            XCTAssertEqual(take.pasted.count, pasted)
        }
    }

    /// A whisper is little like the voice in the lesson, but a colleague's is even less. Theirs still waits.
    @MainActor
    func testOneMicrophoneLeavesSomebodyElsesWhisperWaiting() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0)
        for (likeness, pasted) in [(0.02, 0), (0.09, 0), (0.1, 1), (0.4, 1), (nil, 1)] as [(Float?, Int)] {
            let take = try await take(whisper) {
                $0.signsOfOneMicrophone = { _ in AimSigns([0, 1, 0, 0, 0, 0]) }
                $0.voiceMarksForLostWords = { _ in LeadingEarSource.Voice(mark: [1], lock: [], spokenWholeSimilarity: likeness) }
            }
            XCTAssertEqual(take.pasted.count, pasted, "\(likeness ?? -1)")
            XCTAssertEqual(take.finished.map(\.holdReason), [pasted == 1 ? nil : .unverifiedWhisper])
        }
    }

    /// Three microphones and "Only me": nobody is asked whose words these are. A whisper, also beside people who talk,
    /// goes in where the voice is a little like the person's, and so does a soft one in a noisy room that the network
    /// took for nobody. A colleague's stays in History.
    @MainActor
    func testTheVoiceDecidesWhereTheLockIsBlank() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0), beside = Self.sound(breath: 0.01, voice: 0.05)
        let noisy = [0, 0, 0.1, 0, 0.9, -12], sign = [0.8, 0, 0.1, 0, 0.1, -3]
        for (sound, signs, likeness, isWritten) in [
            (beside, sign, 0.15, true), (beside, sign, 0.14, false), (whisper, noisy, 0.15, true), (whisper, noisy, 0.14, false),
            (whisper, [0, 0, 0, 0, 1, -40], 0.5, false),
        ] as [([Float], [Double], Float, Bool)] {
            var unsure = 0
            let take = try await take(sound, aim: AimSigns(signs)) {
                $0.onUnsureWordsWritten = { _, _ in unsure += 1 }
                $0.voiceMarksForLostWords = { _ in LeadingEarSource.Voice(mark: [1], lock: [], spokenWholeSimilarity: likeness) }
            }
            XCTAssertEqual(take.pasted.count, isWritten ? 1 : 0, "\(signs) \(likeness)")
            XCTAssertEqual(unsure, isWritten ? 1 : 0, "one click takes it back")
            XCTAssertEqual(take.finished.map(\.holdReason), [isWritten ? nil : .unverifiedWhisper], "\(signs) \(likeness)")
        }
        // Somebody who talks aloud, and whom the network took for no whisper, isn't let in by a likeness.
        let voice = BlankWhisper.signs(of: beside), aloud = try XCTUnwrap(AimSigns([0, 0, 0.3, 0, 0.7, -1]))
        let alike = LeadingEarSource.Voice(mark: [1], lock: [], spokenWholeSimilarity: 0.5)
        XCTAssertFalse(BlankWhisper.isProbablyThePerson(voice, aim: aloud, voice: alike))
    }

    /// A line that is read from the screen brings its sound (`OneReading`), and Voice Lock doesn't
    /// make anybody click for it: it is there to teach the Lock.
    @MainActor
    func testALineThatIsReadBringsItsSoundAndWaitsForNobody() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0), asked = MeasurementBox<DictationSessionID>()
        let line = try await take(whisper) {
            $0.isReadFromTheScreen = {
                asked.set($0)
                return true
            }
        }
        XCTAssertEqual(line.finished.map(\.sound), [whisper])
        XCTAssertEqual(line.finished.map(\.session), [asked.get()])
        XCTAssertEqual(line.finished.map(\.isOtherVoice), [false])
        XCTAssertEqual(line.asked, 0)
        let other = try await take(whisper)
        XCTAssertEqual(other.finished.map(\.sound), [nil])
        XCTAssertEqual(other.finished.map(\.isOtherVoice), [true])
    }

    /// With Rewrite it is an instruction. A guess changes no text, and it is never pasted over the selection.
    @MainActor
    func testAWhisperedInstructionIsNoTextToPaste() async throws {
        let rewritten = MeasurementBox<String>()
        let take = try await take(Self.sound(breath: 0.01, voice: 0)) {
            $0.transformBeforeInsert = { text, _ in
                rewritten.set(text)
                return "Blue."
            }
        }
        XCTAssertNil(rewritten.get())
        XCTAssertEqual(take.pasted, [])
        XCTAssertNil(take.controller.pendingEditInstruction)
        XCTAssertEqual(take.finished.first?.text.lowercased().hasPrefix("meet me at"), true, "it is in History")
        XCTAssertNil(take.controller.pendingRecovery)
        XCTAssertEqual(take.notices.map(\.holdReason), [.unverifiedWhisper])
        XCTAssertEqual(take.notices.map(\.recoverableText), [nil])
        XCTAssertEqual(take.finished.map(\.holdReason), [.unverifiedWhisper])
    }

    /// The same beside people, whose voices are in the sound as well.
    @MainActor
    func testAWhisperBesidePeopleWaitsWhereTheMicrophonesHeardIt() async throws {
        let beside = Self.sound(breath: 0.01, voice: 0.05)
        let whisper = try await take(beside, aim: AimSigns([0.8, 0, 0.1, 0, 0.1, -3]))
        XCTAssertEqual(whisper.pasted, [], "never by itself")
        XCTAssertEqual(whisper.notices.first?.holdReason, .unverifiedWhisper)
        XCTAssertEqual(whisper.asked, 1)
        let nobody = try await take(beside, aim: AimSigns([0.1, 0, 0.1, 0, 0.8, -40]))
        XCTAssertEqual(nobody.asked, 0)
        XCTAssertEqual(nobody.finished.map(\.text), [""])
    }

    /// The first reading took the whole allowance. Even without a second model the
    /// Mac installs both listeners. Only a taught whisper needs the comparison.
    @MainActor
    func testABlankWhisperWhenTheFirstReadingTookAllTheTime() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0)
        let other = WhisperMode.Step(spokenLong: 0.18, whisperedLong: 0.1, loudness: 1, isVoiced: true)
        for taught in [false, true] {
            let clock = HandClock()
            let voice = LeadingEarSource.Voice(
                mark: [1], lock: [], whisperSteps: taught ? Array(repeating: other, count: 50) : [],
                spokenWholeSimilarity: taught ? 0.18 : 0.45
            )
            let result = try await take(whisper, aim: AimSigns([0, 1, 0, 0, 0, 0]), busy: clock) { controller in
                controller.takeClock = clock
                controller.hasWhisperedVoiceMark = { taught }
                controller.whisperVoice = { _ in taught ? voice : nil }
                controller.voiceMarksForLostWords = { _ in voice }
            }
            XCTAssertEqual(result.pasted, taught ? [] : ["Meet me at nine"])
            XCTAssertEqual(result.finished.map(\.holdReason), [taught ? .unverifiedWhisper : nil])
            XCTAssertEqual(result.finished.map(\.text), ["Meet me at nine"])
        }
    }

    /// The same whisper on one microphone. A late answer is no answer even
    /// when the comparison eventually comes back in the person's favour.
    @MainActor
    func testAWhisperStaysOutWhenItsVoiceCheckTimesOut() async throws {
        let whisper = Self.sound(breath: 0.01, voice: 0)
        let owner = WhisperMode.Step(spokenLong: 0.05, whisperedLong: 0.55, loudness: 1, isVoiced: true)
        let voice = LeadingEarSource.Voice(mark: [1], lock: [], whisperSteps: Array(repeating: owner, count: 50))
        for late in [false, true] {
            let clock = HandClock()
            let result = try await take(whisper) { controller in
                controller.takeClock = clock
                controller.signsOfOneMicrophone = { _ in AimSigns([0.1, 0, 0, 0, 0.9, 0]) }
                controller.whisperVoice = { _ in
                    if late { clock.advance(by: DictationController.whisperPatience + .milliseconds(100)) }
                    return voice
                }
            }
            XCTAssertEqual(result.pasted, late ? [] : ["Meet me at nine"])
            XCTAssertEqual(result.finished.map(\.holdReason), [late ? .unverifiedWhisper : nil])
            XCTAssertEqual(result.notices.map(\.topic), late ? [.notYou] : [])
        }
    }

    @MainActor
    func testWithoutWordsEverythingStaysAsItWas() async throws {
        for words in [nil, "", " … "] as [String?] {
            var offered = 0
            let take = try await take(Self.sound(breath: 0.01, voice: 0), words: words) {
                $0.isUntaughtWhisper = { _, _, _ in true }
                $0.offerWhisperLesson = { _ in offered += 1 }
            }
            XCTAssertEqual(take.asked, 1)
            XCTAssertEqual(take.finished.map(\.text), [""], "the recording stays in History")
            XCTAssertEqual(offered, 1)
            XCTAssertEqual(take.notices.map(\.topic), [.notYou])
        }
    }
}
