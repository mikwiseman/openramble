import CoreGraphics
import DictationCore
import LocalASR
import XCTest

/// The four pages that open the microphone, the camera or the screen: what they
/// say in every case, when there is red, and when Start is there.
@MainActor
final class WindowMomentsTests: XCTestCase {
    private var language = AppLanguage.english

    override func setUp() async throws {
        language = L10n.shared.language
        L10n.shared.language = .english
    }

    override func tearDown() async throws { L10n.shared.language = language }

    // MARK: - The words as they come

    private func said(
        _ text: String, at start: TimeInterval, by channel: MeetingChannel = .microphone, isFailed: Bool = false
    ) -> MeetingUtterance {
        MeetingUtterance(channel: channel, start: start, end: start + 2, text: text, isFailed: isFailed)
    }

    func testTheLastNineWordsAreInInk() {
        let words = RunningWords([said("one two three four five six seven eight nine ten eleven", at: 0)])
        XCTAssertEqual(words.parts.map(\.quiet), ["one two "])
        XCTAssertEqual(words.parts.map(\.fresh), ["three four five six seven eight nine ten eleven"])
    }

    func testTheNewestWordsReachBackOverTheLastStretch() {
        let words = RunningWords([
            said("a long time ago", at: 0), said("the first of these is still new", at: 3), said("and these too", at: 6),
        ])
        XCTAssertEqual(words.parts.map(\.fresh), ["", "first of these is still new", "and these too"])
        XCTAssertEqual(words.parts.map(\.quiet), ["a long time ago", "the ", ""])
    }

    func testFewWordsAreAllNewAndNothingIsLost() {
        XCTAssertEqual(RunningWords([said("Hello there.", at: 0)]).parts.map(\.fresh), ["Hello there."])
        XCTAssertEqual(RunningWords([]).parts, [])
        for text in ["", " ", "  two  spaces  here ", "שלום לכולם", "end "] {
            for count in 0...4 {
                let cut = RunningWords.cut(text, last: count)
                XCTAssertEqual(cut.quiet + cut.fresh, text)
                XCTAssertLessThanOrEqual(cut.words, count)
            }
        }
    }

    func testTheSpeakerIsNamedOnlyWhereTheVoiceChanges() {
        let two = RunningWords([
            said("Good morning.", at: 4, by: .system), said("Hello.", at: 0), said("How are you?", at: 2),
            said("Shall we start?", at: 6, by: .system),
        ])
        XCTAssertEqual(two.parts.map(\.speaker), [.microphone, nil, .system, nil])
        XCTAssertEqual(two.parts.map(\.start), [0, 2, 4, 6])

        let one = RunningWords([said("Hello.", at: 0), said("It is me again.", at: 2)])
        XCTAssertEqual(one.parts.map(\.speaker), [nil, nil], "with one voice there is nobody to tell apart")
    }

    func testAStretchWithoutItsWordsIsShownAndTakesNoneOfTheInk() {
        let words = RunningWords([said("Before it.", at: 0), said("", at: 2, isFailed: true)])
        XCTAssertEqual(words.parts.map(\.isFailed), [false, true])
        XCTAssertEqual(words.parts.first?.fresh, "Before it.")
    }

    // MARK: - What is heard

    func testTheLineNamesTheSoundsThatAreHeard() {
        func line(_ microphone: MicrophoneHealth, _ mac: CaptureHealth, _ meeting: AppState.MeetingState = .recording) -> String {
            LiveSound(meeting: meeting, microphone: microphone, mac: mac).title(microphone: "AirPods Pro")
        }
        let hears = MicrophoneHealth.capturing(secondsSinceSound: 0)
        XCTAssertEqual(line(hears, .capturing(secondsSinceSound: 0)), "AirPods Pro and this Mac’s sound")
        XCTAssertEqual(line(.verifying, .verifying), "AirPods Pro and this Mac’s sound")
        XCTAssertEqual(line(hears, .notRequested), "AirPods Pro")
        XCTAssertEqual(line(hears, .unheard(elapsed: 9)), "AirPods Pro", "the Mac's sound never came")
        XCTAssertEqual(line(.unavailable(reason: "gone"), .capturing(secondsSinceSound: 0)), "This Mac’s sound")
        XCTAssertEqual(line(.idle, .capturing(secondsSinceSound: 0)), "This Mac’s sound")
        XCTAssertEqual(line(.idle, .notRequested), "The screen, without sound")
        XCTAssertEqual(line(.unheard(elapsed: 9), .notRequested), "AirPods Pro", "the warning says the rest")
        XCTAssertEqual(line(hears, .notRequested, .paused), "Paused")
        XCTAssertEqual(line(hears, .notRequested, .stopping), "Saving")
    }

    func testALostSoundIsSaidWithItsRepair() {
        XCTAssertEqual(LiveTrouble.all(microphone: .verifying, mac: .notRequested), [])
        let both = LiveTrouble.all(microphone: .wentSilent(secondsSinceSound: 90), mac: .unheard(elapsed: 5))
        XCTAssertEqual(both.map(\.id), [.microphone, .mac])
        XCTAssertEqual(both.map(\.isPermission), [false, true])
        XCTAssertTrue(both.allSatisfy { !$0.title.isEmpty && $0.detail != nil })
        // Settings would not bring back a sound that was heard before.
        XCTAssertEqual(
            LiveTrouble.all(microphone: .idle, mac: .wentSilent(secondsSinceSound: 90)).map(\.isPermission), [false]
        )
    }

    func testWordsThatComeLaterSayWhy() {
        func why(paused: Bool = false, ready: Bool = true, dictating: Bool = false, _ backlog: TimeInterval = 0) -> LiveDelay? {
            LiveDelay(isPaused: paused, isEngineReady: ready, isDictating: dictating, backlog: backlog)
        }
        XCTAssertNil(why())
        XCTAssertNil(why(2.9), "a moment behind is not late")
        XCTAssertEqual(why(12.4), .behind(seconds: 12))
        XCTAssertEqual(why(dictating: true, 12), .dictation)
        XCTAssertEqual(why(ready: false, dictating: true, 12), .speechModel)
        XCTAssertEqual(why(paused: true, ready: false, dictating: true, 12), .stopped)
        XCTAssertEqual(why(12.4)?.title, "Transcribing, about 12 seconds behind.")
    }

    // MARK: - Where the words stand

    /// The three lines of a low window all fit, and no window shows a part of a
    /// line below the fade.
    func testTheWordsWhileRecordingAreWholeLines() {
        XCTAssertLessThan(LiveField.rest(under: 164), 1, "three lines in the lowest window")
        for height in stride(from: CGFloat(80), through: 900, by: 7) {
            let lines = (height - LiveField.rest(under: height) - LiveField.start - LiveField.end) / LiveField.line
            XCTAssertEqual(lines, lines.rounded(), accuracy: 0.001, "\(height)")
            XCTAssertGreaterThanOrEqual(lines, 1)
        }
        XCTAssertEqual(LiveField.rest(under: 40), 0, "no room for a line: nothing is taken from it")
    }

    func testAFilmWithoutAMicrophoneDoesNotSayThatItListens() {
        func film(_ options: ScreenRecordingOptions?) -> MeetingRecordingMetadata {
            MeetingRecordingMetadata(
                startedAt: Date(timeIntervalSince1970: 0), systemAudio: SystemAudioSummary(wasRequested: true),
                transcriptionState: .live, captureKind: .screen, screenOptions: options
            )
        }
        XCTAssertFalse(LiveField.hasMicrophone(film(ScreenRecordingOptions(microphoneEnabled: false))))
        XCTAssertTrue(LiveField.hasMicrophone(film(ScreenRecordingOptions(microphoneEnabled: true))))
        XCTAssertTrue(LiveField.hasMicrophone(nil))
    }

    // MARK: - Teaching a voice

    private func listening(
        _ feedback: AppState.VoiceLockTeachingFeedback? = nil, level: Float = 0.5, line: Int = 0
    ) -> AppState.VoiceLockTeachingState {
        .listening(enrolledSeconds: 3.5, requiredSeconds: 12, level: level, promptIndex: line, feedback: feedback)
    }

    func testTeachingAdviceWorksForWhispersAsWellAsNoise() {
        // Both sounds ask for another read. We don't know that the room is loud.
        let gate = VoiceLockGate()
        for (voicing, flatness) in [(0.60, 0.23), (2.0, 0.35)] {
            let stats = VoiceLockAudioStats(
                rmsDBFS: -40, voicingRatio: voicing, spectralFlatness: flatness, voicedSeconds: 3
            )
            XCTAssertEqual(gate.diagnoseEnrollmentCandidate(stats: stats), .tooNoisy)
        }
        let retry = VoiceStage(listening(.tooNoisy), isModelReady: true)
        XCTAssertEqual(retry.lead, "Read in your normal voice. If it’s noisy, try a quieter spot.")
        XCTAssertEqual(retry.advice?.asksAgain, true)
        XCTAssertNotEqual(retry.lead, VoiceStage(listening(.tooQuiet), isModelReady: true).lead)
        XCTAssertNotEqual(retry.lead, VoiceStage(listening(.anotherVoice), isModelReady: true).lead)
        XCTAssertNil(VoiceStage(listening(), isModelReady: true).advice)
    }

    /// A microphone that is turned down has rows of its own, and the small print under them
    /// was cut in half by the reeds.
    func testTheReedsGiveWayToALowMicrophone() {
        for sheet in stride(from: CGFloat(596), through: 1_400, by: 4) {
            let usual = VoiceStage.field(in: sheet, showsLowMicrophone: false, showsLevel: false)
            let low = VoiceStage.field(in: sheet, showsLowMicrophone: true, showsLevel: true)
            XCTAssertEqual(usual, min(380, max(140, sheet - 364)))
            XCTAssertLessThanOrEqual(low, usual)
            XCTAssertGreaterThanOrEqual(low, 100)
            // The words, the two rows, two lines of small print and the space under them.
            XCTAssertGreaterThanOrEqual(sheet - low, 448)
        }
    }

    func testTheMicrophoneIsOpenOnlyWhileItListens() {
        XCTAssertTrue(VoiceStage(listening(), isModelReady: true).isListening)
        XCTAssertTrue(VoiceStage(listening(.tooQuiet), isModelReady: true).isListening)
        // These two arrive as "listening" with the microphone closed.
        XCTAssertEqual(VoiceStage(listening(.microphoneMissing), isModelReady: true), .stopped(.noMicrophone))
        XCTAssertEqual(VoiceStage(listening(.notSaved), isModelReady: true), .stopped(.notSaved))
        XCTAssertEqual(VoiceStage(.microphoneDenied, isModelReady: true), .stopped(.denied))
        XCTAssertEqual(VoiceStage(.idle, isModelReady: true), .ready)
        XCTAssertEqual(VoiceStage(.idle, isModelReady: false), .needsModel)
        XCTAssertEqual(VoiceStage(.completed, isModelReady: true), .taught)
        // Taught before, and only the small model was missing.
        XCTAssertEqual(VoiceStage(.idle, isModelReady: false, isKnown: true), .needsModel)
        XCTAssertEqual(VoiceStage(.idle, isModelReady: true, isKnown: true), .taught)
    }

    func testNothingIsSpokenIntoTheOpenMicrophone() {
        for feedback in [AppState.VoiceLockTeachingFeedback.tooQuiet, .tooNoisy, .anotherVoice, .silence] {
            let stage = VoiceStage(listening(feedback), isModelReady: true)
            XCTAssertNil(stage.announcement)
            XCTAssertEqual(stage.lead, stage.advice?.text, "it is on the page instead")
        }
        XCTAssertNotNil(VoiceStage(.completed, isModelReady: true).announcement)
        XCTAssertNotNil(VoiceStage(.microphoneDenied, isModelReady: true).announcement)
    }

    func testHowLoudItIsDoesNotMakeANewStage() {
        XCTAssertEqual(
            VoiceStage(listening(level: 0.1), isModelReady: true), VoiceStage(listening(level: 0.9), isModelReady: true)
        )
        XCTAssertEqual(VoiceStage.loudness(of: .idle), 0)
        XCTAssertEqual(VoiceStage.loudness(of: listening(level: 0)), 0)
        // -30 dBFS, a voice at an arm's length.
        XCTAssertEqual(VoiceStage.loudness(of: listening(level: 0.1644)), 20.0 / 35, accuracy: 0.01)
        // A whisper of -50 dBFS says nothing by that scale, and is seen all the same.
        XCTAssertEqual(VoiceStage.loudness(of: listening(level: 0.0164)), 0, accuracy: 0.01)
        XCTAssertGreaterThan(VoiceStage.loudness(of: listening(level: 0.0164), isWhisper: true), 0.4)
    }

    func testWordsTurnToInkAtThePaceOfTheVoice() {
        var pace = ReadingPace()
        var time = 100.0
        func speak(_ seconds: Double, level: Float = 0.4, line: Int = 0, advice: VoiceStage.Advice? = nil) {
            for _ in 0..<Int((seconds / 0.05).rounded()) {
                pace.hear(level: level, line: line, advice: advice, at: time)
                time += 0.05
            }
        }
        XCTAssertEqual(pace.words(of: 10), 0)
        speak(2)
        let half = pace.words(of: 10)
        XCTAssertEqual(half, 5)
        speak(3, level: 0.02)
        XCTAssertEqual(pace.words(of: 10), half, "a pause waits")
        speak(3)
        XCTAssertEqual(pace.words(of: 10), 10)
        speak(0.2, line: 1)
        XCTAssertEqual(pace.words(of: 10), 0, "the next line begins at its first word")
        speak(2, line: 1)
        speak(0.05, line: 1, advice: .tooQuiet)
        XCTAssertEqual(pace.words(of: 10), 0, "what did not count is read again")
        speak(1.8, line: 1, advice: .tooQuiet)
        XCTAssertEqual(pace.words(of: 10), 5)
    }

    func testALineIsPartedBetweenTwoWords() {
        let line = "I talk, Ramble types."
        XCTAssertEqual(ReadLine.count(line), 4)
        XCTAssertEqual(ReadLine(line, words: 0).read, "")
        XCTAssertEqual(ReadLine(line, words: 2).read, "I talk,")
        XCTAssertEqual(ReadLine(line, words: 2).rest, " Ramble types.")
        XCTAssertEqual(ReadLine(line, words: 4).read, line)
        XCTAssertEqual(ReadLine(line, words: .max).rest, "")
    }

    func testQuietLessonDoesNotGetDiscardedByTheReadingPace() {
        // Synthetic scalar blocks only. This checks buffering, not speaker eligibility.
        for (minimum, db) in [(VoiceLockGate.defaultMinWhisperEnrollmentRMSDBFS, -57.0),
                              (VoiceLockGate.defaultMinEnrollmentRMSDBFS, -42.0)] {
            let start = Date(timeIntervalSince1970: 1_000)
            let ring = VoiceLockTeachingRing()
            var lastActivity = start
            let half = [Float](repeating: Float(pow(10.0, db / 20)), count: 480)
            let quiet = [Float](repeating: 0, count: 480)
            var sizes: [Int] = []
            for tick in 1...236 {
                // A second, quieter block between polls must not erase the first.
                ring.append(half)
                ring.append(quiet)
                let observation = ring.poll(at: start.addingTimeInterval(0.06 * Double(tick)),
                                            lastActivity: &lastActivity, minimumDBFS: minimum)
                XCTAssertEqual(observation.level, 0, "The display still reflects the last callback.")
                XCTAssertFalse(observation.silent)
                if let chunk = ring.takeIfAtLeast(56_000) { sizes.append(chunk.count) }
            }
            XCTAssertEqual(sizes, [56_640, 56_640, 56_640, 56_640])
        }
    }

    func testLessonPauseClearsStaleSoundAndLetsAQuietReaderRestart() {
        let start = Date(timeIntervalSince1970: 1_000)
        let floor = VoiceLockGate.defaultMinWhisperEnrollmentRMSDBFS
        let ring = VoiceLockTeachingRing()
        var lastActivity = start
        let signal = [Float](repeating: 0.0014, count: 960)
        ring.append(signal)
        XCTAssertTrue(ring.poll(at: start, lastActivity: &lastActivity, minimumDBFS: floor).active)
        // No callbacks. The last loud sample must not refresh the deadline.
        XCTAssertTrue(ring.poll(at: start.addingTimeInterval(6), lastActivity: &lastActivity,
                                minimumDBFS: floor).silent)
        XCTAssertNil(ring.takeIfAtLeast(1))
        ring.append([Float](repeating: 0.0004, count: 960))
        XCTAssertTrue(ring.poll(at: start.addingTimeInterval(7), lastActivity: &lastActivity,
                                minimumDBFS: floor).silent)
        XCTAssertNil(ring.takeIfAtLeast(1))
        ring.append(signal)
        let resumed = ring.poll(at: start.addingTimeInterval(8), lastActivity: &lastActivity,
                                minimumDBFS: floor)
        XCTAssertTrue(resumed.active)
        XCTAssertFalse(resumed.silent)
        XCTAssertEqual(ring.takeIfAtLeast(1)?.count, signal.count)
    }

    func testWhisperAndOtherLanguageStepsUseMeasuredDurationAndWhisperPace() {
        let whisperStep = VoiceTeachingStep.extra(.whispered)
        let otherStep = VoiceTeachingStep.extra(.otherLanguage)
        XCTAssertEqual(VoiceTeachingStep.spoken.requiredSeconds, 12)
        XCTAssertEqual(whisperStep.requiredSeconds, 12)
        XCTAssertEqual(otherStep.requiredSeconds, 10)
        XCTAssertEqual(whisperStep.voiceThreshold, ReadingPace.whisper)
        XCTAssertEqual(otherStep.voiceThreshold, ReadingPace.voice)

        let notWhisper = VoiceStage(listening(.notAWhisper), isModelReady: true)
        XCTAssertEqual(notWhisper.advice, .notAWhisper)
        let tooFar = VoiceStage(listening(.whisperTooFar), isModelReady: true)
        XCTAssertEqual(tooFar.advice, .whisperTooFar)
        XCTAssertEqual(tooFar.advice?.asksAgain, true)
        XCTAssertTrue(notWhisper.advice?.asksAgain == true)
        XCTAssertNil(notWhisper.announcement(for: whisperStep))
        let mixUp = VoiceStage(listening(.anotherVoice), isModelReady: true)
        XCTAssertTrue(mixUp.lead(for: whisperStep).contains("quiet place"))
        XCTAssertEqual(VoiceStage(.completed, isModelReady: true).lead(for: whisperStep), "Ramble knows your whisper too.")
        XCTAssertEqual(VoiceStage(.completed, isModelReady: true).lead(for: otherStep), "Ramble knows your other language too.")

        var spokenPace = ReadingPace()
        var whisperPace = ReadingPace(voiceThreshold: ReadingPace.whisper)
        var time = 100.0
        for _ in 0..<40 {
            spokenPace.hear(level: 0.025, line: 0, advice: nil, at: time)
            whisperPace.hear(level: 0.025, line: 0, advice: nil, at: time)
            time += 0.05
        }
        XCTAssertEqual(spokenPace.words(of: 10), 0, "a quiet whisper stays below spoken threshold")
        XCTAssertGreaterThan(whisperPace.words(of: 10), 4, "whisper pace advances on soft whispers")
    }

    func testReadingAloudOnceMoreIsOfferedOnlyBeforeAWhisperAndOnlyForAnOlderVoice() {
        let embedding = [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)
        func voice(ratio: Double?) -> VoiceLockProfile {
            VoiceLockProfile(
                embedding: embedding, enrolledSeconds: 15, sampleCount: 5, enrolledDeviceUID: nil,
                spokenVoicingRatio: ratio
            )
        }
        func mark(_ slot: VoiceLockPrototypeSlot) -> VoiceLockPrototype {
            VoiceLockPrototype(
                slot: slot, embedding: embedding, voicedSeconds: 12, rmsDBFS: -40, snrDB: nil,
                immutable: false, updatedAt: Date()
            )
        }
        let whisper = VoiceTeachingStep.extra(.whispered)
        let older = voice(ratio: nil)
        XCTAssertTrue(whisper.offersVoiceFirst(for: older))
        XCTAssertFalse(whisper.offersVoiceFirst(for: voice(ratio: 90)))
        XCTAssertFalse(whisper.offersVoiceFirst(for: older, isContinuation: true), "it was read aloud a moment ago")
        XCTAssertFalse(whisper.offersVoiceFirst(for: nil))
        XCTAssertFalse(VoiceTeachingStep.spoken.offersVoiceFirst(for: older))
        XCTAssertFalse(VoiceTeachingStep.extra(.otherLanguage).offersVoiceFirst(for: older))
        // Reading aloud starts the voice anew: a mark isn't given up for it.
        XCTAssertFalse(whisper.offersVoiceFirst(for: older.withMark(mark(.whispered))))
        XCTAssertFalse(whisper.offersVoiceFirst(for: older.withMark(mark(VoiceLockExtraMark.otherLanguage.slot))))
    }

    func testWhisperProgressShowsOnlyCreditedSpeech() {
        let whisper = VoiceTeachingStep.extra(.whispered)
        XCTAssertEqual(whisper.progress(for: 0), "0%")
        XCTAssertEqual(whisper.progress(for: 3.54), "29%")
        XCTAssertEqual(whisper.progress(for: 7.08), "59%")
        XCTAssertEqual(whisper.progress(for: 10.62), "88%")
        XCTAssertEqual(whisper.progress(for: 11.99), "99%")
        XCTAssertEqual(whisper.progress(for: 12), "100%")
        XCTAssertEqual(VoiceTeachingStep.spoken.progress(for: 3.54), L10n.tr("%@ of 12 s", "3"))
        XCTAssertEqual(VoiceTeachingStep.extra(.otherLanguage).progress(for: 3.54), L10n.mac("%@ of 10 s", "3"))
    }

    func testWhisperContinuationLeadAndVoiceOverAnnouncement() throws {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }

        let whisper = VoiceTeachingStep.extra(.whispered)
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            let ready = VoiceStage(.idle, isModelReady: true)
            let continuation = ready.lead(for: whisper, isContinuation: true)
            let direct = ready.lead(for: whisper, isContinuation: false)
            for line in [direct, continuation] {
                XCTAssertFalse(line.contains("12"), line)
            }
            if language == .english {
                XCTAssertTrue(direct.contains("until Ramble stops listening"))
                XCTAssertTrue(continuation.contains("until Ramble stops listening"))
                XCTAssertFalse(whisper.line(at: 2).contains("few more words"))
                XCTAssertFalse(whisper.line(at: 3).contains("last line"))
            }
            XCTAssertNotEqual(continuation, direct)

            let taught = VoiceStage(.completed, isModelReady: true)
            XCTAssertEqual(taught.lead(for: whisper, isContinuation: true), whisper.taughtLead)

            let advice = VoiceStage(listening(.notAWhisper), isModelReady: true)
            XCTAssertEqual(advice.lead(for: whisper, isContinuation: true), advice.advice?.text)

            let spoken = VoiceStage.whisperContinuationAnnouncement
            XCTAssertTrue(spoken.contains(continuation))
            XCTAssertTrue(spoken.contains(L10n.tr("Your voice is saved. You can add your whisper later in Settings, too.", language: language)))
        }
    }

    // MARK: - The first run

    func testAPermissionIsAskedOnceAndThenItIsSettings() {
        XCTAssertEqual(WelcomeStep.microphone(isGranted: false, isRefused: false).acts, [.allowMicrophone])
        XCTAssertEqual(WelcomeStep.microphone(isGranted: false, isRefused: true).acts, [.microphoneSettings])
        XCTAssertEqual(WelcomeStep.microphone(isGranted: true, isRefused: false).acts, [])
        XCTAssertTrue(WelcomeStep.microphone(isGranted: true, isRefused: false).isDone)
    }

    func testTypingHasAWayOnInEveryState() {
        func acts(
            _ state: AccessibilityPermissionState, returned: Bool = false, model: ModelState = .notInstalled
        ) -> [WelcomeStep.Act] {
            WelcomeStep.typing(state, returnedWithoutGrant: returned, modelState: model).acts
        }
        XCTAssertEqual(acts(.denied), [.allowTyping])
        XCTAssertEqual(acts(.waitingForSettings), [.showFile, .typingSettings])
        XCTAssertEqual(acts(.waitingForSettings, returned: true), [.showFile, .askRepair, .typingSettings])
        // The repair relaunches Ramble, and the download would begin again.
        let loading = ModelState.downloading(receivedBytes: 1, totalBytes: 2)
        XCTAssertEqual(
            acts(.waitingForSettings, returned: true, model: loading), [.showFile, .repairLater, .typingSettings]
        )
        XCTAssertEqual(acts(.failed("no")), [.showFile, .repair])
        XCTAssertEqual(acts(.repairing), [])
        XCTAssertEqual(acts(.granted), [])
        XCTAssertTrue(WelcomeStep.typing(.granted, returnedWithoutGrant: false, modelState: loading).isDone)
    }

    private func model(_ state: ModelState, isEngineReady: Bool = true, isPreparing: Bool = false) -> WelcomeModel {
        WelcomeModel(
            state,
            status: ModelStatus.make(
                state: state, place: .onboarding, downloadMegabytes: 586, isEngineReady: isEngineReady,
                isPreparingEngine: isPreparing
            ),
            locale: Locale(identifier: "en")
        )
    }

    func testTheSpeechModelInEveryState() {
        XCTAssertEqual(model(.notInstalled).acts, [.install])
        XCTAssertEqual(ModelStatus.Action.install.title(downloadMegabytes: 586), "Download · 586 MB")
        let loading = model(.downloading(receivedBytes: 18, totalBytes: 100))
        XCTAssertEqual(loading.hint, "Downloading the speech model, 18%")
        XCTAssertEqual(loading.acts, [.cancel])
        XCTAssertEqual(loading.progress, 0.18)
        XCTAssertEqual(model(.failed(.download("offline"))).acts, [.retry])
        XCTAssertEqual(model(.repairRequired("broken")).acts, [.repair])
        XCTAssertFalse(model(.failed(.download("offline"))).hint.isEmpty)
        for state in [ModelState.notInstalled, .failed(.cancelled), .repairRequired("broken"), .deleting] {
            XCTAssertFalse(model(state).isDone)
        }
    }

    /// The engine warms up and goes to rest by itself. Neither is a reason to
    /// hold a person on this page.
    func testAModelThatIsHereIsDoneWhateverTheEngineDoes() {
        let here = ModelState.ready(directory: URL(fileURLWithPath: "/"))
        for (isReady, isPreparing) in [(true, false), (false, true), (false, false)] {
            XCTAssertEqual(
                model(here, isEngineReady: isReady, isPreparing: isPreparing), model(here)
            )
        }
        XCTAssertTrue(model(here).isDone)
    }

    /// The minute of the download is long enough to teach a voice, and nobody
    /// is asked for it before they asked for anything.
    func testTheVoiceIsOfferedWhileTheSpeechModelComes() throws {
        let here = ModelState.ready(directory: URL(fileURLWithPath: "/"))
        let coming = ModelState.downloading(receivedBytes: 1, totalBytes: 2)
        func voice(_ voiceModel: ModelState, _ speechModel: ModelState, isKnown: Bool = false) -> WelcomeVoice? {
            WelcomeVoice(isAvailable: true, isKnown: isKnown, isFiltering: true, voiceModel: voiceModel, speechModel: speechModel)
        }
        XCTAssertNil(voice(.notInstalled, .notInstalled))
        XCTAssertNil(WelcomeVoice(isAvailable: false, isKnown: false, isFiltering: true, voiceModel: here, speechModel: here))
        XCTAssertFalse(try XCTUnwrap(voice(coming, .notInstalled)).canTeach, "its small model comes first")
        XCTAssertTrue(try XCTUnwrap(voice(here, coming)).canTeach)
        XCTAssertFalse(try XCTUnwrap(voice(here, coming)).isDone)
        XCTAssertTrue(try XCTUnwrap(voice(here, coming, isKnown: true)).isDone)
        // It failed alone: the page of the lesson gets it again.
        XCTAssertTrue(try XCTUnwrap(voice(.failed(.cancelled), here, isKnown: true)).canTeach)
        XCTAssertFalse(try XCTUnwrap(voice(.failed(.cancelled), here, isKnown: true)).isDone)
    }

    func testVoiceLockCopyStaysHonestWithoutHearsOnlyYou() throws {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        L10n.shared.language = .english

        let here = ModelState.ready(directory: URL(fileURLWithPath: "/"))
        let taught = VoiceTeachingStep.spoken.taughtLead
        let welcomeDone = try XCTUnwrap(
            WelcomeVoice(isAvailable: true, isKnown: true, isFiltering: true, voiceModel: here, speechModel: here)
        ).hint
        let welcomeTodo = try XCTUnwrap(
            WelcomeVoice(isAvailable: true, isKnown: false, isFiltering: true, voiceModel: here, speechModel: here)
        ).hint
        let hiddenHint = L10n.tr("Words stay hidden while “%@” is on.", HearsChoice.onlyMe.title())

        for sentence in [taught, welcomeDone, welcomeTodo, hiddenHint] {
            XCTAssertFalse(sentence.localizedCaseInsensitiveContains("hears only you"), sentence)
        }
        XCTAssertEqual(taught, welcomeDone)
        XCTAssertTrue(taught.contains("leaves out most of what others say"), taught)
        XCTAssertEqual(hiddenHint, "Words stay hidden while “Only me” is on.")

        for language in AppLanguage.allCases where language != .english {
            for key in [taught, welcomeTodo] {
                let translated = L10n.mac(key, language: language)
                XCTAssertNotEqual(translated, key, "\(language): \(key)")
                XCTAssertFalse(translated.isEmpty, "\(language): \(key)")
            }
        }
    }

    func testWelcomeExitTransitionsIntoTryItAndNeverTrapsThePerson() {
        func exit(_ hears: Bool, _ types: Bool, _ knows: Bool, again: Bool = false) -> WelcomeExit {
            WelcomeExit(isAgain: again, hearsYou: hears, typesForYou: types, knowsTheWords: knows)
        }
        XCTAssertEqual(exit(true, true, true), .tryDictation)
        XCTAssertEqual(exit(true, false, true), .tryWithoutTyping)
        XCTAssertEqual(exit(false, true, true), .notYet)
        XCTAssertEqual(exit(true, true, false), .notYet)
        XCTAssertEqual(exit(false, false, false, again: true), .done)
    }

    func testWelcomeStageResetsWhenLeavingWelcome() {
        let window = WindowModel()
        window.go(to: .welcome)
        XCTAssertEqual(window.welcomeStage, .setup)
        window.welcomeStage = .tryIt
        window.welcomeTrialText = "Hello Ramble."
        window.go(to: .home)
        XCTAssertEqual(window.welcomeStage, .setup)
        XCTAssertEqual(window.welcomeTrialText, "")
    }

    func testSavingAVoiceIsDifferentFromChoosingOnlyMe() throws {
        let old = L10n.shared.language
        defer { L10n.shared.language = old }
        let here = ModelState.ready(directory: URL(fileURLWithPath: "/"))
        for language in [AppLanguage.english, .russian] {
            L10n.shared.language = language
            let saved = try XCTUnwrap(WelcomeVoice(
                isAvailable: true, isKnown: true, isFiltering: false, voiceModel: here, speechModel: here
            ))
            XCTAssertTrue(saved.isDone)
            XCTAssertFalse(saved.isFiltering)
            XCTAssertEqual(saved.hint, HearsChoice.everyone.title())
            XCTAssertNotEqual(saved.hint, VoiceTeachingStep.spoken.taughtLead)
            XCTAssertEqual(saved.action(canVisitCafe: true), .onlyMe)

            let active = try XCTUnwrap(WelcomeVoice(
                isAvailable: true, isKnown: true, isFiltering: true, voiceModel: here, speechModel: here
            ))
            XCTAssertEqual(active.action(canVisitCafe: true), .cafe)
            XCTAssertEqual(active.action(canVisitCafe: false), .finished)
        }
    }

    func testTheWelcomeFitsTheSmallestWindow() {
        // The three rows, the title and Start.
        let words: CGFloat = 401 + 24
        // And the fourth, which is offered while the speech model comes, and the model for
        // one language more in the window as it opens first.
        for (sheet, rows) in [(CGFloat(624), 1), (760, 2), (1_000, 2)] {
            for moreRows in 0...rows {
                let place = WelcomePlace(sheet: sheet, moreRows: moreRows)
                XCTAssertGreaterThanOrEqual(sheet - place.top, words + CGFloat(moreRows) * (60 + 14))
            }
        }
        XCTAssertEqual(WelcomePlace(sheet: 760).top, 104)
        // The language stands in the corner, in the strip under the window's
        // own buttons, and the title begins below it.
        XCTAssertGreaterThanOrEqual(WelcomePlace(sheet: 544).top, WindowSize.bar + 28)
    }

    // MARK: - The screen

    private func readiness(
        isLoading: Bool = false, hasDisplay: Bool = true, found: ScreenRecordingSetupIssue? = nil,
        camera: Permissions.CaptureState? = nil, microphone: Permissions.CaptureState? = nil
    ) -> ScreenReadiness {
        ScreenReadiness(
            isLoading: isLoading, hasDisplay: hasDisplay, found: found,
            options: ScreenRecordingOptions(cameraEnabled: camera != nil, microphoneEnabled: microphone != nil),
            camera: camera ?? .denied, microphone: microphone ?? .denied
        )
    }

    func testWhatIsInTheWayOfTheScreen() {
        XCTAssertEqual(readiness().issue, nil, "what is not asked for cannot be missing")
        XCTAssertTrue(readiness().canStart)
        XCTAssertFalse(readiness(isLoading: true).canStart)
        XCTAssertNil(readiness(isLoading: true, hasDisplay: false).issue, "it is still being looked for")
        XCTAssertEqual(readiness(hasDisplay: false).issue, .noDisplay)
        XCTAssertEqual(readiness(hasDisplay: false, found: .screenPermission).issue, .screenPermission)
        XCTAssertEqual(readiness(camera: .denied).issue, .cameraPermission)
        XCTAssertEqual(readiness(camera: .restricted).issue, .cameraRestricted)
        XCTAssertEqual(readiness(microphone: .restricted).issue, .microphonePermission)
        XCTAssertFalse(readiness(microphone: .denied).canStart)
        // macOS asks these by itself at the start.
        XCTAssertTrue(readiness(camera: .notDetermined, microphone: .notDetermined).canStart)
        XCTAssertNil(readiness(camera: .notDetermined, microphone: .notDetermined).issue)
        // A failed start is said and can be tried again. An answer that has
        // been given since is not asked for once more.
        XCTAssertEqual(readiness(found: .captureFailed).issue, .captureFailed)
        XCTAssertTrue(readiness(found: .captureFailed).canStart)
        XCTAssertNil(readiness(found: .microphonePermission, microphone: .granted).issue)
    }

    func testTheWordsOfTheSentence() {
        let displays = [ScreenDisplayOption(id: 1, name: "Built-in Display"), ScreenDisplayOption(id: 2, name: "Studio Display")]
        XCTAssertEqual(ScreenWords.display(1, of: displays, here: 1), "this display")
        XCTAssertEqual(ScreenWords.display(2, of: displays, here: 1), "Studio Display")
        XCTAssertEqual(ScreenWords.display(1, of: [displays[0]], here: 7), "this display", "there is only one")
        XCTAssertEqual(ScreenWords.display(nil, of: [], here: nil), "this display")
        XCTAssertEqual(ScreenWords.voice(true), "my voice")
        XCTAssertEqual(ScreenWords.sound(false), "no sound")
        XCTAssertEqual(ScreenWords.camera(false), "no camera")
        let sentence = Sentence(L10n.mac("Record %@ with %@, %@ and %@."))
        XCTAssertEqual(
            sentence.spoken(["this display", "my voice", "the Mac’s sound", "no camera"]),
            "Record this display with my voice, the Mac’s sound and no camera."
        )
    }

    func testThePictureHasTheShapeOfTheDisplay() {
        let wide = ScreenPicture(display: CGSize(width: 1_440, height: 900), sheet: 784, hasIssue: false)
        XCTAssertEqual(wide.shape, 1.6)
        XCTAssertEqual(wide.widest, 620)
        XCTAssertEqual(ScreenPicture(display: nil, sheet: 784, hasIssue: false), wide)
        let upright = ScreenPicture(display: CGSize(width: 900, height: 1_600), sheet: 784, hasIssue: false)
        XCTAssertEqual(upright.widest / upright.shape, 388, accuracy: 0.5)
        let low = ScreenPicture(display: nil, sheet: 544, hasIssue: true)
        XCTAssertEqual(low.widest / low.shape, 160, accuracy: 0.5)
    }

    func testTheCameraStaysOnTheDisplay() {
        let size = CGSize(width: 620, height: 388)
        let start = NormalizedPoint(x: 0.5, y: 0.5)
        let near = ScreenPicture.moved(start, by: CGSize(width: 62, height: 0), scale: 0.2, in: size)
        XCTAssertEqual(near.x, 0.6, accuracy: 0.0001)
        XCTAssertEqual(near.y, 0.5, accuracy: 0.0001)
        let far = ScreenPicture.moved(start, by: CGSize(width: 9_000, height: -9_000), scale: 0.2, in: size)
        XCTAssertEqual(far, ScreenBubbleGeometry.clampedPosition(far, scale: 0.2, in: size))
        XCTAssertLessThan(far.x, 1)
        XCTAssertGreaterThan(far.y, 0)
    }
}
