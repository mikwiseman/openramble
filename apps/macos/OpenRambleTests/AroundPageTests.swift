import DictationCore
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
        XCTAssertTrue(lead(.whisper, false).contains("the same key as always"))
        let why = [LipsTold.without(nil)] + LipsReport.Obstacle.allCases.map { .without($0) }
        let told: [LipsTold?] = [nil, .brought, .tookAway, .nothing] + why
        XCTAssertEqual(Set(told.map { lead(.lips, true, $0) }).count, told.count)
        XCTAssertTrue(lead(.lips, false).contains("two people"), "nobody wonders who talks there")
        XCTAssertEqual(lead(.lips, false, .brought), lead(.lips, false), "the next try begins")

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
            let row = try XCTUnwrap(picture.rows(in: size, ReedPicture.Moment(on: 1)).first)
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
        for told in [
            L10n.tr("Too quiet to hear. The recording is in Ramble."),
            L10n.tr("Too quiet to hear. The recording stays only until you quit Ramble."),
        ] {
            XCTAssertEqual(
                WelcomeTrialRules.missed(DictationNotice(kind: .info, message: told, wordsDidNotLand: true)),
                L10n.mac("That was too quiet. Try again, closer to the Mac.")
            )
        }
        let quiet = DictationNotice(
            kind: .info, message: "At 25%.", wordsDidNotLand: true, offersLouderMicrophone: true
        )
        XCTAssertEqual(WelcomeTrialRules.missed(quiet), "At 25%.")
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
            XCTAssertEqual(why(dare, .refused), "That didn’t sound like you. Try again, a little louder.")
        }
        // Only the lips moved, and the two who talk out of the Mac were heard instead.
        for obstacle in [nil, LipsReport.Obstacle.noSound, .aloud, .notEnglish] {
            for reason in [AppState.EmptyTake.Why.nothing, .tooQuiet, .refused] {
                XCTAssertEqual(why(.lips, reason, obstacle), "Lips alone aren’t enough yet. Whisper a little louder.")
            }
        }
        XCTAssertEqual(why(.lips, .refused, .noFace), WelcomeTrialRules.withoutLips(.noFace))
        XCTAssertEqual(why(.lips, .tooQuiet, .unclear), ReadsMyLipsCopy.louder(isSoundless: true))
        XCTAssertEqual(
            WelcomeTrialRules.whyNothingCame(.lips, hasTried: true, why: .tooQuiet, isSoundless: true),
            ReadsMyLipsCopy.louder(isSoundless: true)
        )

        // What can be pressed or repaired comes before all of it.
        let quiet = DictationNotice(kind: .info, message: "At 25%.", wordsDidNotLand: true, offersLouderMicrophone: true)
        XCTAssertEqual(why(.lips, .refused, .noSound, notice: quiet), "At 25%.")
        let lock = DictationNotice(kind: .warning, message: "Look at My voice.", wordsDidNotLand: true)
        XCTAssertEqual(why(.lips, .nothing, .noSound, notice: lock), "Look at My voice.")
        let plain = DictationNotice(kind: .info, message: "It is in Ramble.", wordsDidNotLand: true)
        XCTAssertEqual(why(.lips, .nothing, .noSound, notice: plain), ReadsMyLipsCopy.louder())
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
        XCTAssertFalse(state.offerWhisperLesson(for: session), "the offer speaks of a recording, too")
        XCTAssertTrue(state.history.isEmpty)
    }

    // MARK: The field

    func testTheNextTableTalksOnlyWhileTheKeyIsHeld() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState(), table = NextTable(), neighbour = AroundNeighbour()
        state.makeGameOutput = { table }
        neighbour.talk()
        XCTAssertFalse(neighbour.isTalking, "nobody sits there")
        neighbour.sitDown(beside: state)
        XCTAssertTrue(state.hasNextTable)
        XCTAssertTrue(table.isWatched)
        XCTAssertFalse(table.isTalking)
        neighbour.talk()
        XCTAssertTrue(table.isTalking)
        XCTAssertEqual(table.guests, [.neighbours])
        XCTAssertLessThan(table.volume, 0.14, "softer than where the game begins")
        neighbour.hush()
        XCTAssertFalse(table.isTalking)
        XCTAssertEqual(table.volume, 0)
        neighbour.talk()
        table.changeRoute()
        XCTAssertFalse(neighbour.isTalking, "other speakers may be much louder")
        neighbour.leave(state)
        XCTAssertFalse(state.hasNextTable)
        XCTAssertFalse(table.isWatched)
    }

    func testTheFieldLeavesRoomForTheWords() {
        for (isNarrow, isUnderAPicture) in [(true, false), (false, false), (false, true)] {
            var last: CGFloat = 0
            for height in stride(from: CGFloat(560), through: 1_400, by: 4) {
                let field = AroundStage.height(in: height, isNarrow: isNarrow, isUnderAPicture: isUnderAPicture)
                XCTAssertGreaterThanOrEqual(field, 80)
                XCTAssertLessThanOrEqual(field, 300)
                XCTAssertGreaterThanOrEqual(field, last, "a taller window has no lower field")
                XCTAssertLessThanOrEqual(field - last, last == 0 ? 300 : 8, "and none of them jumps")
                last = field
            }
        }
        // The smallest window, less its margins: two lines of a title, two
        // under it and the pad take 480 with the header and the buttons.
        XCTAssertLessThanOrEqual(AroundStage.height(in: 596, isNarrow: true), 86)
        // A window of 1,280 by 800: the mouth stands over the words there, and the pad under
        // them ended in the reeds.
        XCTAssertLessThanOrEqual(AroundStage.height(in: 784, isNarrow: false, isUnderAPicture: true), 170)
    }

    func testAGustRisesAtOnceAndLiesDown() {
        XCTAssertEqual(AroundGust.level(after: -1), 0)
        XCTAssertEqual(AroundGust.level(after: 0.15), 1, accuracy: 0.001)
        XCTAssertLessThan(AroundGust.level(after: 1.2), AroundGust.level(after: 0.4))
        XCTAssertEqual(AroundGust.level(after: 1.4), 0)
        let gust = AroundGust()
        XCTAssertEqual(gust.level, 0)
        gust.blow()
        XCTAssertGreaterThanOrEqual(gust.level, 0)
    }
}

/// The next table without a sound. No speaker of this Mac is opened.
final class NextTable: GameNoiseOutput, @unchecked Sendable {
    private struct Table {
        var isWatched = false
        var isTalking = false
        var guests: [FfiGuest] = []
        var volume = 0.0
        var route: (@MainActor @Sendable () -> Void)?
    }

    private let lock = NSLock()
    private var table = Table()
    var isWatched: Bool { lock.withLock { table.isWatched } }
    var isTalking: Bool { lock.withLock { table.isTalking } }
    var guests: [FfiGuest] { lock.withLock { table.guests } }
    var volume: Double { lock.withLock { table.volume } }

    @MainActor
    func changeRoute() {
        let route = lock.withLock { table.route }
        route?()
    }

    func observeOutput(_ visible: Bool) {
        lock.withLock {
            table.isWatched = visible
            if !visible { table.isTalking = false }
        }
    }

    func watchRoute(_ change: @escaping @MainActor @Sendable () -> Void) { lock.withLock { table.route = change } }
    func start(language _: AppLanguage) { lock.withLock { table.isTalking = true } }
    func setGuests(_ shares: [FfiGuestShare], seconds _: Double) { lock.withLock { table.guests = shares.map(\.guest) } }
    func setVolume(_ volume: Double, seconds _: Double) { lock.withLock { table.volume = volume } }
    func pause(after _: Double) { lock.withLock { table.isTalking = false } }
    func currentPlayed() -> Double { -120 }
    func loud(_: FfiGuest) -> Double { 0 }
    func stop() { lock.withLock { table.isTalking = false } }
}
