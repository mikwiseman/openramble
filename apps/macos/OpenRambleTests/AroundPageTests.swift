import DictationCore
import LocalASR
import RambleCore
import XCTest

/// What the walk around Ramble shows and says, without a window. How it is
/// walked: `AroundRulesTests`. Its buttons: `ScreenReaderTests`.
@MainActor
final class AroundPageTests: XCTestCase {
    private var language = AppLanguage.english

    override func setUp() async throws {
        language = L10n.shared.language
        L10n.shared.language = .english
    }

    override func tearDown() async throws { L10n.shared.language = language }

    // MARK: The way in and out

    func testTheFirstLocalTrialSpeaksForItselfWithoutTheDictationPanel() {
        let local = WelcomeTrialRules.mode(accessibilityGranted: false)
        XCTAssertTrue(local.announcesFailure(isAgain: false))
        XCTAssertTrue(local.announcesFailure(isAgain: true))
        let full = WelcomeTrialRules.mode(accessibilityGranted: true)
        XCTAssertFalse(full.announcesFailure(isAgain: false))
        XCTAssertTrue(full.announcesFailure(isAgain: true))
    }

    /// Granting Accessibility after reaching the practice box switches it into
    /// dictation mode; the editor must take focus so the next key hold lands in
    /// the box instead of disappearing silently.
    func testGrantingTypingLaterFocusesThePracticeBox() {
        XCTAssertFalse(WelcomeTrialRules.shouldFocusPad(mode: .voiceNote, isCovered: false))
        XCTAssertTrue(WelcomeTrialRules.shouldFocusPad(mode: .dictation, isCovered: false))
        XCTAssertFalse(WelcomeTrialRules.shouldFocusPad(mode: .dictation, isCovered: true))
        XCTAssertFalse(WelcomeTrialRules.shouldFocusPad(mode: .dictation, isCovered: false, hasSentence: true))
        XCTAssertFalse(WelcomeTrialRules.shouldFocusPad(mode: .dictation, isCovered: false, isEditorFocused: true))
    }

    /// The first engine warm-up refuses key presses until it finishes, so the
    /// walk stays on the wait scene while that warm-up runs and advances once
    /// ready — without stranding setup if an idle engine unloads later.
    func testTheWalkWaitsForFirstEngineWarmupWithoutStrandingColdRest() {
        XCTAssertFalse(AroundWait.canAdvance(
            modelReady: false, isEngineReady: false, hasEngineBeenReady: false, isPreparingEngine: false
        ))
        XCTAssertFalse(AroundWait.canAdvance(
            modelReady: true, isEngineReady: false, hasEngineBeenReady: false, isPreparingEngine: true
        ))
        XCTAssertTrue(AroundWait.canAdvance(
            modelReady: true, isEngineReady: true, hasEngineBeenReady: true, isPreparingEngine: false
        ))
        XCTAssertTrue(AroundWait.canAdvance(
            modelReady: true, isEngineReady: false, hasEngineBeenReady: true, isPreparingEngine: true
        ))
        XCTAssertTrue(AroundWait.canAdvance(
            modelReady: true, isEngineReady: false, hasEngineBeenReady: false, isPreparingEngine: false
        ))
    }

    /// Skipping Accessibility lets the person try a voice note, but finishing
    /// the walk must not silently mark onboarding complete without typing
    /// permission — it opens the setup checklist instead.
    func testSkippingAccessibilityDoesNotFinishOnboardingDirectly() {
        let withoutTyping = AroundFacts(hearsYou: true, typesForYou: false, knowsTheWords: true)
        XCTAssertTrue(withoutTyping.isReady)
        XCTAssertFalse(withoutTyping.canFinishOnboarding)

        let withTyping = AroundFacts(hearsYou: true, typesForYou: true, knowsTheWords: true)
        XCTAssertTrue(withTyping.canFinishOnboarding)
    }

    /// On slow or stalled internet the download step lets the person cancel
    /// and reassures them they can keep working meanwhile.
    func testTheWaitStepOffersCancelAndBackgroundNoteWhileDownloading() {
        let downloading = ModelState.downloading(receivedBytes: 100, totalBytes: 908)
        XCTAssertEqual(
            AroundWait.downloadingNote(for: downloading),
            "You can keep working. The download won’t be interrupted."
        )
        XCTAssertNil(AroundWait.downloadingNote(for: .notInstalled))
        XCTAssertNil(AroundWait.downloadingNote(for: .ready(directory: URL(fileURLWithPath: "/tmp"))))

        let status = ModelStatus.make(
            state: downloading,
            place: .onboarding,
            downloadMegabytes: 908,
            isEngineReady: false,
            isPreparingEngine: false
        )
        XCTAssertTrue(AroundWait.offersCancel(acts: WelcomeModel(downloading, status: status).acts))
        XCTAssertFalse(AroundWait.offersCancel(acts: [.install]))
    }

    /// While the large speech model downloads and the small 14 MB speaker model
    /// is already on disk, the wait scene puts that time to work: offering the
    /// "Only me" voice lesson and letting the person locate or change their key.
    func testTheWaitStepOffersVoiceLessonAndKeyPracticeWhileDownloading() {
        let downloading = ModelState.downloading(receivedBytes: 120_000_000, totalBytes: 908_000_000)
        let verifying = ModelState.verifying(checked: 0, total: 1)
        let ready = ModelState.ready(directory: URL(fileURLWithPath: "/tmp"))

        XCTAssertTrue(AroundWait.offersVoiceLesson(
            modelState: downloading,
            isDiarizationAvailable: true,
            diarizationState: ready,
            microphoneGranted: true,
            knowsVoice: false
        ))
        XCTAssertTrue(AroundWait.offersVoiceLesson(
            modelState: verifying,
            isDiarizationAvailable: true,
            diarizationState: ready,
            microphoneGranted: true,
            knowsVoice: false
        ))
        XCTAssertFalse(AroundWait.offersVoiceLesson(
            modelState: downloading,
            isDiarizationAvailable: true,
            diarizationState: downloading,
            microphoneGranted: true,
            knowsVoice: false
        ), "speaker model still downloading")
        XCTAssertFalse(AroundWait.offersVoiceLesson(
            modelState: downloading,
            isDiarizationAvailable: true,
            diarizationState: ready,
            microphoneGranted: false,
            knowsVoice: false
        ), "microphone not granted")
        XCTAssertFalse(AroundWait.offersVoiceLesson(
            modelState: downloading,
            isDiarizationAvailable: true,
            diarizationState: ready,
            microphoneGranted: true,
            knowsVoice: true
        ), "voice already known")
        XCTAssertFalse(AroundWait.offersVoiceLesson(
            modelState: ready,
            isDiarizationAvailable: true,
            diarizationState: ready,
            microphoneGranted: true,
            knowsVoice: false
        ), "speech model already ready")
        XCTAssertFalse(AroundWait.offersVoiceLesson(
            modelState: .failed(.download("offline")),
            isDiarizationAvailable: true,
            diarizationState: ready,
            microphoneGranted: true,
            knowsVoice: false
        ), "download failed; Retry owns the primary button")

        XCTAssertTrue(AroundWait.showsKeyPractice(for: downloading))
        XCTAssertTrue(AroundWait.showsKeyPractice(for: verifying))
        XCTAssertFalse(AroundWait.showsKeyPractice(for: .notInstalled))
        XCTAssertFalse(AroundWait.showsKeyPractice(for: ready))
        XCTAssertFalse(AroundWait.showsKeyPractice(for: .failed(.download("offline"))))
    }

    func testWhoeverComesToRambleIsShownAround() {
        let window = WindowModel()
        window.carryOut(.page(.welcome))
        XCTAssertEqual(window.page, .welcome)
        XCTAssertEqual(window.welcomeStage, .around)
        XCTAssertEqual(window.around.scene, .hello)

        // Asked for once more, the person stays where they are.
        window.around = AroundWalk(at: .key)
        window.carryOut(.page(.welcome))
        XCTAssertEqual(window.around.scene, .key)

        window.go(to: .home)
        XCTAssertEqual(window.around, AroundWalk(), "the next walk begins at the start")
        XCTAssertEqual(window.welcomeStage, .setup)
    }

    /// Closing the window mid-setup and reopening Welcome resumes at the same
    /// scene instead of repeating Start and Say hello, while navigating away
    /// or closing a single-scene trial still starts fresh.
    func testClosingTheWindowMidSetupResumesWhereThePersonStopped() {
        let window = WindowModel()
        window.carryOut(.page(.welcome))
        window.around = AroundWalk(at: .wait)
        window.close()
        XCTAssertEqual(window.page, .home)

        window.carryOut(.page(.welcome))
        XCTAssertEqual(window.page, .welcome)
        XCTAssertEqual(window.welcomeStage, .around)
        XCTAssertEqual(window.around.scene, .wait)

        // Closing a single-scene trial never resumes it as a first-run walk.
        window.carryOut(.tryIt(.lips))
        window.close()
        window.carryOut(.page(.welcome))
        XCTAssertEqual(window.around.scene, .hello)
    }

    func testWhatCanBeTriedOpensRightThereAndLeadsBack() {
        let window = WindowModel()
        window.openSettings(.dictation)
        window.isListHidden = false
        window.carryOut(.tryIt(.lips))
        XCTAssertEqual(window.page, .welcome)
        XCTAssertEqual(window.welcomeStage, .around)
        XCTAssertEqual(window.around, AroundWalk(trying: .lips))
        XCTAssertNil(window.isListHidden, "the list doesn't lie over it")
        window.leave()
        XCTAssertEqual(window.page, .settings)
        XCTAssertEqual(window.around, AroundWalk())
    }

    // MARK: What it says

    func testALineToReadStandsThereAlone() {
        let line = WelcomeDare.line("The soup needs salt.", lead: "Look at the camera.")
        XCTAssertEqual(WelcomeTrialRules.samplePrompt(for: line), "The soup needs salt.")
        XCTAssertNil(WelcomeDare.lips.line)
        let whispered = WelcomeDare.line("The soup needs salt.", lead: "", isWhispered: true)
        XCTAssertEqual(WelcomeTrialRules.askFor(line), L10n.mac("Read this aloud"))
        XCTAssertEqual(WelcomeTrialRules.askFor(whispered), L10n.mac("Whisper this"))
        func lead(_ hasSentence: Bool, _ state: DictationState = .idle) -> String {
            WelcomeTrialRules.leadOnTheWalk(
                line, mode: .dictation, hasSentence: hasSentence, dictationState: state, isHandsFree: false,
                hotkeyInSentence: "the right Command key", hotkeyShort: "right ⌘"
            )
        }
        XCTAssertEqual(lead(false), "Look at the camera.")
        XCTAssertNotEqual(lead(false, .listening), "Look at the camera.")
    }

    func testALessonOfTheLipsSaysHowItGoes() {
        let nobody = TeachLipsCopy.lead(after: .again, wasSeen: false), misheard = TeachLipsCopy.lead(after: .again, wasSeen: true)
        XCTAssertTrue(nobody.contains("camera"))
        XCTAssertNotEqual(nobody, misheard)
        XCTAssertEqual(TeachLipsCopy.lead(after: nil, wasSeen: true), TeachLipsCopy.lead(after: .passedOver, wasSeen: false))
        let ends: [LipLesson.End] = [.better, .notBetter, .tooLittle, .failed]
        XCTAssertEqual(Set(ends.map { TeachLipsCopy.title(.over($0)) }).count, ends.count)
        for end in ends where end != .better {
            XCTAssertTrue(TeachLipsCopy.lead(.over(end)).hasPrefix("Nothing has changed."), "\(end)")
        }
    }

    func testTheLeadSaysHowItWent() {
        func lead(
            _ dare: WelcomeDare, _ hasSentence: Bool, _ lips: LipsTold? = nil, missed: String? = nil,
            _ state: DictationState = .idle
        ) -> String {
            WelcomeTrialRules.leadOnTheWalk(
                dare, mode: .dictation, hasSentence: hasSentence, lips: lips, missed: missed,
                dictationState: state, isHandsFree: false, hotkeyInSentence: "the right Command key",
                hotkeyShort: "right ⌘"
            )
        }
        for dare in [WelcomeDare.speak, .whisper, .lips] {
            // About the lips there is something to say only once it is known what they did.
            XCTAssertNotEqual(lead(dare, false), lead(dare, true, dare == .lips ? .nothing : nil))
            // What went wrong is said until the next try, and never beside a sentence.
            XCTAssertEqual(lead(dare, false, missed: "Too quiet."), "Too quiet.")
            XCTAssertEqual(lead(dare, true, missed: "Too quiet."), lead(dare, true))
            XCTAssertEqual(
                lead(dare, false, missed: "Too quiet.", .listening), lead(.speak, false, nil, .listening),
                "while the microphone is open, every page says the same"
            )
        }
        XCTAssertEqual(lead(.whisper, false), L10n.mac("Ramble notices that you whisper."))
        let why = [LipsTold.without(nil)] + LipsReport.Obstacle.allCases.map { .without($0) }
        let told: [LipsTold?] = [nil, .brought, .tookAway, .nothing] + why
        // Without a sound or too unclear: the same helps, so these two say the same.
        XCTAssertEqual(lead(.lips, true, .without(.noSound)), lead(.lips, true, .without(.unclear)))
        XCTAssertEqual(Set(told.map { lead(.lips, true, $0) }).count, told.count - 1)
        XCTAssertEqual(lead(.lips, false), ReadsMyLipsCopy.whatToDo())
        XCTAssertEqual(lead(.lips, false, .brought), lead(.lips, false), "the next try begins")

        // Choosing 🌐 while macOS still uses it warns before the first press.
        XCTAssertEqual(
            WelcomeTrialRules.leadOnTheWalk(
                .speak, mode: .dictation, hasSentence: false, dictationState: .idle, isHandsFree: false,
                hotkeyInSentence: "the 🌐 key", hotkeyShort: "🌐", macUsesHotkeyToo: true
            ),
            "Your Mac uses this key too."
        )
        XCTAssertEqual(
            WelcomeTrialRules.lead(
                mode: .dictation, hasSentence: false, dictationState: .idle, isHandsFree: false,
                hotkeyInSentence: "the 🌐 key", hotkeyShort: "🌐", macUsesHotkeyToo: true
            ),
            "Your Mac uses this key too."
        )

        XCTAssertTrue(WelcomeTrialRules.isDone(.whisper, lips: nil))
        XCTAssertTrue(WelcomeTrialRules.isDone(.lips, lips: .nothing))
        for lips in [nil] + why.map(Optional.some) {
            XCTAssertFalse(WelcomeTrialRules.isDone(.lips, lips: lips))
        }
    }

    /// The mouth that stands over the words of the lips has none of its own, so it may
    /// fill its place.
    func testAMouthAloneMakesNoRoomForWords() throws {
        let size = CGSize(width: 220, height: 100)
        func ends(_ picture: ReedPicture) throws -> (top: CGFloat, bottom: CGFloat) {
            let row = try XCTUnwrap(picture.rows(in: size, ReedPicture.Moment(on: 1, life: 1)).first)
            return (row.strokes.map(\.from.y).min() ?? 0, row.strokes.map(\.to.y).max() ?? 0)
        }
        let alone = try ends(.mouthAlone), withWords = try ends(.mouth)
        XCTAssertGreaterThan(alone.bottom - alone.top, withWords.bottom - withWords.top)
        XCTAssertGreaterThanOrEqual(alone.top, 0)
        XCTAssertLessThanOrEqual(alone.bottom, size.height)
    }

    func testWhatWentWrongIsSaidWithoutTheRecording() {
        let plain = DictationNotice(kind: .info, message: "Nothing. It is in Ramble.", wordsDidNotLand: true)
        XCTAssertEqual(WelcomeTrialRules.missed(plain), WelcomeTrialRules.noWords)
        let quiet = DictationNotice(kind: .info, topic: .tooQuiet, message: "At 25%.", wordsDidNotLand: true)
        XCTAssertEqual(WelcomeTrialRules.missed(quiet), "At 25%.")
        let short = DictationNotice(
            kind: .info, topic: .tooShort, message: "Too short. Hold the key a little longer.", wordsDidNotLand: true
        )
        XCTAssertEqual(WelcomeTrialRules.missed(short), "Too short. Hold the key a little longer.")
        XCTAssertEqual(
            WelcomeTrialRules.whyNothingCame(.speak, notice: short, hasTried: true, why: .nothing),
            "Too short. Hold the key a little longer."
        )
        let broken = DictationNotice(kind: .failure, message: "The microphone recorded nothing.")
        XCTAssertEqual(WelcomeTrialRules.missed(broken), "The microphone recorded nothing.")
    }

    func testATryWithoutTypingKnowsWhatWentWrong() {
        XCTAssertTrue(WelcomeMiss.isDeaf([]))
        XCTAssertTrue(WelcomeMiss.isDeaf(Array(repeating: 0, count: 16_000)), "a microphone that is switched off")
        XCTAssertFalse(WelcomeMiss.isDeaf([0, 0.001, -0.001]), "a quiet room")
        XCTAssertEqual(WelcomeMiss(words: nil), .broken)
        XCTAssertEqual(WelcomeMiss(words: ""), .silent)
        XCTAssertNil(WelcomeMiss(words: "Hello."))
    }

    /// Only where Ramble knows both sentences is anything said about the lips.
    func testThePadHearsWhatTheLipsDidAndForgetsIt() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let tell = try XCTUnwrap(state.controller?.onTakeSigns)
        let signs = TakeSigns(
            session: DictationSessionID(), text: "Meet me by the river.", withoutLips: "Meet me by the liver.",
            sawLips: true, isWhispered: true
        )
        state.practise(signs.session, isForThePad: true)
        tell(signs)
        XCTAssertNil(state.padSigns, "nobody asked")
        state.isPadAsking = true
        tell(signs)
        XCTAssertEqual(state.padSigns?.lips, .brought)
        XCTAssertEqual(state.padSigns?.line?.arrivals, "river.")
        XCTAssertEqual(state.whispersAndLips, WhispersAndLips(), "a try isn't counted")
        tell(TakeSigns(
            session: signs.session, text: "Meet me.", withLips: "Meet me.", sawLips: true, isWhispered: true
        ))
        XCTAssertNotNil(state.padSigns)
        XCTAssertNil(state.padSigns?.lips, "nobody knows what it would have been without them")
        let report = try XCTUnwrap(state.controller?.onLipsReport)
        report(LipsReport(isCameraOpen: true, face: 1, outcome: .tooLong))
        tell(TakeSigns(session: signs.session, text: "Meet me.", isWhispered: true))
        XCTAssertEqual(state.padSigns?.lips, .without(.tooLong), "why they had no say")
        state.isPadAsking = false
        XCTAssertNil(state.padSigns)
    }

    /// "Whisper this in English" was read as a guess at English after a Russian dictation.
    func testAPadWithAnEnglishSentenceExpectsEnglish() throws {
        for language in AppLanguage.allCases {
            XCTAssertTrue(WelcomeTrialRules.isInEnglish(.lips, language: language), "that sentence is English everywhere")
            XCTAssertEqual(WelcomeTrialRules.isInEnglish(.whisper, language: language), language == .english)
            for dare in [WelcomeDare.speak, .line("Read this.", lead: ""), nil] {
                XCTAssertFalse(WelcomeTrialRules.isInEnglish(dare, language: language))
            }
        }
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState(), session = DictationSessionID()
        let isAsked = try XCTUnwrap(state.controller?.isAskedForEnglish)
        XCTAssertFalse(isAsked(session))
        state.askedForEnglish = session
        XCTAssertTrue(isAsked(session))
        XCTAssertFalse(isAsked(DictationSessionID()), "a dictation into another app isn't asked for")
    }

    /// A try without words never leaves the page as if nobody had done anything, and it
    /// says what to do another way.
    func testATryWithoutWordsAlwaysSaysWhatToDo() {
        func why(
            _ dare: WelcomeDare?, _ why: AppState.EmptyTake.Why?, _ obstacle: LipsReport.Obstacle? = nil,
            notice: DictationNotice? = nil, hasTried: Bool = true
        ) -> String? {
            WelcomeTrialRules.whyNothingCame(dare, notice: notice, hasTried: hasTried, why: why, obstacle: obstacle)
        }
        for dare in [WelcomeDare.speak, .whisper, .lips, nil] {
            XCTAssertNil(why(dare, .nothing, .noSound, hasTried: false), "nothing was tried yet")
            XCTAssertEqual(why(dare, nil), "Nothing to write yet. Hold the key while you speak.", "a touched key")
        }
        for dare in [WelcomeDare.speak, .whisper, nil] {
            XCTAssertEqual(why(dare, .nothing, .noSound), WelcomeTrialRules.noWords)
            XCTAssertEqual(why(dare, .tooQuiet), "That was too quiet. Try again, closer to the Mac.")
            XCTAssertEqual(why(dare, .refused), "“Only me” didn’t recognize your voice. Come closer, or turn it off.")
        }
        for obstacle in [nil, LipsReport.Obstacle.noSound, .aloud, .notEnglish] {
            for reason in [AppState.EmptyTake.Why.nothing, .tooQuiet] {
                XCTAssertEqual(why(.lips, reason, obstacle), "Ramble couldn’t read that from your lips. Try again, a bit more clearly.")
            }
            // Without "Only me" the lips rest, so nobody is told to turn it off here.
            XCTAssertEqual(
                why(.lips, .refused, obstacle), "“Only me” didn’t recognize your voice. Come closer and try again."
            )
        }
        XCTAssertEqual(why(.lips, .refused, .noFace), WelcomeTrialRules.withoutLips(.noFace))
        XCTAssertEqual(why(.lips, .tooQuiet, .unclear), ReadsMyLipsCopy.clearer())

        // What can be pressed or repaired comes before all of it.
        let quiet = DictationNotice(kind: .info, topic: .tooQuiet, message: "At 25%.", wordsDidNotLand: true)
        XCTAssertEqual(why(.lips, .refused, .noSound, notice: quiet), "At 25%.")
        let lock = DictationNotice(kind: .warning, message: "Look at My voice.", wordsDidNotLand: true)
        XCTAssertEqual(why(.lips, .nothing, .noSound, notice: lock), "Look at My voice.")
        let plain = DictationNotice(kind: .info, message: "It is in Ramble.", wordsDidNotLand: true)
        XCTAssertEqual(why(.lips, .nothing, .noSound, notice: plain), ReadsMyLipsCopy.clearer())
        XCTAssertEqual(why(.speak, .nothing, notice: plain), WelcomeTrialRules.noWords)
    }

    func testThePadHearsWhyATakeBroughtNoWords() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState(), session = DictationSessionID()
        let controller = try XCTUnwrap(state.controller), finish = try XCTUnwrap(controller.onFinishedTake)
        func take(wasRefused: Bool = false, wasTooQuiet: Bool = false) -> FinishedTake {
            FinishedTake(
                session: session, text: "", audio: harness.root.appending(path: "none.wav"), target: nil,
                leftOutByLock: true, voiceWasRefused: wasRefused, wasTooQuiet: wasTooQuiet, microphone: nil,
                words: [], isLate: false
            )
        }
        XCTAssertEqual(controller.isOnlyTried?(session), false)
        state.practise(session, isForThePad: true)
        XCTAssertEqual(controller.isOnlyTried?(session), true, "no message speaks of a recording")
        XCTAssertTrue(finish(take()))
        XCTAssertEqual(state.emptyTake, AppState.EmptyTake(take()))
        XCTAssertEqual(state.emptyTake?.why, .nothing, "a breath is nobody's voice")
        XCTAssertTrue(finish(take(wasTooQuiet: true)))
        XCTAssertEqual(state.emptyTake?.why, .tooQuiet)
        XCTAssertTrue(finish(take(wasRefused: true, wasTooQuiet: true)))
        XCTAssertEqual(state.emptyTake?.why, .refused)
        state.offerWhisperLesson(for: session)
        XCTAssertNil(state.homeOffer, "the offer speaks of a recording, too")
        XCTAssertTrue(state.history.isEmpty)
    }

    // MARK: The page

    /// With the mouth over it, everything to try the lips stands in a window of 1,280 by 800.
    func testTheMouthIsLargeAndKeepsItsShape() throws {
        func half(_ size: CGSize) throws -> CGFloat {
            let row = try XCTUnwrap(ReedPicture.mouthAlone.rows(in: size, ReedPicture.Moment(on: 1)).first)
            return ((row.strokes.map(\.from.x).max() ?? 0) - (row.strokes.map(\.from.x).min() ?? 0)) / 2
        }
        let zoom = AroundStage.mouthZoom, stage = AroundStage.mouth
        let near = try half(CGSize(width: stage.width / zoom, height: stage.height / zoom)) * zoom
        XCTAssertGreaterThan(near, try half(CGSize(width: 220, height: 100)) * 1.3)
        XCTAssertLessThan(near * 2, stage.width)
    }
}

/// What a game plays, without a sound. No speaker of this Mac is opened.
final class NextTable: GameNoiseOutput, @unchecked Sendable {
    private struct Table {
        var isWatched = false
        var isTalking = false
        var guests: [FfiGuest] = []
        var volume = 0.0
    }

    private let lock = NSLock()
    private var table = Table()
    var isWatched: Bool { lock.withLock { table.isWatched } }
    var isTalking: Bool { lock.withLock { table.isTalking } }
    var guests: [FfiGuest] { lock.withLock { table.guests } }
    var volume: Double { lock.withLock { table.volume } }

    func observeOutput(_ visible: Bool) {
        lock.withLock {
            table.isWatched = visible
            if !visible { table.isTalking = false }
        }
    }

    func watchRoute(_: @escaping @MainActor @Sendable () -> Void) {}
    func start(language _: AppLanguage) { lock.withLock { table.isTalking = true } }
    func setGuests(_ shares: [FfiGuestShare], seconds _: Double) { lock.withLock { table.guests = shares.map(\.guest) } }
    func setVolume(_ volume: Double, seconds _: Double) { lock.withLock { table.volume = volume } }
    func pause(after _: Double) { lock.withLock { table.isTalking = false } }
    func currentPlayed() -> Double { -120 }
    func loud(_: FfiGuest) -> Double { 0 }
    func stop() { lock.withLock { table.isTalking = false } }
}
