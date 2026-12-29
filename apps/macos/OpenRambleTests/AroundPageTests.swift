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
        window.around = AroundWalk(at: .onlyYou)
        window.carryOut(.page(.welcome))
        XCTAssertEqual(window.around.scene, .onlyYou)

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

    func testTheLeadSaysHowTheWhisperWent() {
        func lead(_ dare: WelcomeDare, _ hasSentence: Bool, isAwake: Bool = false, _ lips: LipsTold? = nil) -> String {
            WelcomeTrialRules.leadOnTheWalk(
                dare, mode: .dictation, hasSentence: hasSentence, isFollowed: false, isGooseAwake: isAwake, lips: lips,
                dictationState: .idle, isHandsFree: false, hotkeyInSentence: "the right Command key",
                hotkeyShort: "right ⌘"
            )
        }
        let before = lead(.whisper, false), asleep = lead(.whisper, true), awake = lead(.whisper, true, isAwake: true)
        XCTAssertEqual(Set([before, asleep, awake]).count, 3)
        XCTAssertTrue(before.contains("no button of its own"))
        let told: [LipsTold?] = [nil, .brought, .tookAway, .nothing, .notRead, .notWhispered]
        XCTAssertEqual(Set(told.map { lead(.lips, true, $0) }).count, told.count)
        XCTAssertTrue(lead(.lips, false).contains("right ⌘"))
        XCTAssertEqual(lead(.lips, false, .brought), lead(.lips, false), "the next try begins")

        XCTAssertTrue(WelcomeTrialRules.isDone(.whisper, isGooseAwake: false, lips: nil))
        XCTAssertFalse(WelcomeTrialRules.isDone(.whisper, isGooseAwake: true, lips: nil))
        XCTAssertTrue(WelcomeTrialRules.isDone(.lips, isGooseAwake: false, lips: .nothing))
        for lips in [nil, LipsTold.notRead, .notWhispered] {
            XCTAssertFalse(WelcomeTrialRules.isDone(.lips, isGooseAwake: false, lips: lips))
        }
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
        state.isPadAsking = false
        XCTAssertNil(state.padSigns)
    }

    func testTheLeadSaysWhatTheWindDid() {
        func lead(_ dare: WelcomeDare, _ hasSentence: Bool, _ isFollowed: Bool, _ state: DictationState = .idle) -> String {
            WelcomeTrialRules.leadOnTheWalk(
                dare, mode: .dictation, hasSentence: hasSentence, isFollowed: isFollowed, dictationState: state,
                isHandsFree: false, hotkeyInSentence: "the right Command key", hotkeyShort: "right ⌘"
            )
        }
        let before = lead(.changeYourMind, false, false)
        let kept = lead(.changeYourMind, true, true), almost = lead(.changeYourMind, true, false)
        XCTAssertEqual(Set([before, kept, almost]).count, 3)
        XCTAssertEqual(lead(.speak, true, false), lead(.speak, true, true))
        XCTAssertEqual(
            lead(.speak, false, false, .listening), lead(.changeYourMind, false, false, .listening),
            "while the microphone is open, every page says the same"
        )
    }

    func testTheSentenceToSayIsInTheLanguageOfTheApp() {
        for language in AppLanguage.allCases {
            let line = ChangedMind.line(in: language.rawValue)
            XCTAssertEqual(line != nil, language == .english || language == .russian, "\(language)")
            guard let line else { continue }
            XCTAssertEqual(WelcomeTrialRules.samplePrompt(for: .changeYourMind, language: language), line.before)
        }
    }

    /// The sentence is spoken to the pipeline that every dictation goes through.
    func testRambleFollowsTheSentenceItAsksFor() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        for language in ["en", "ru"] {
            let line = try XCTUnwrap(ChangedMind.line(in: language))
            let result = state.makePipeline(for: nil).run(line.before)
            XCTAssertEqual(result.output.text, line.after)
        }
    }

    /// What the next table says stands in brackets, in every language: twice,
    /// and never at the end, where nobody would see it go.
    func testTheNextTableTalksInEveryLanguage() {
        for language in AppLanguage.allCases {
            let line = WindLine(marked: L10n.mac(
                "Let’s launch on Tuesday [did you feed the cat] and show everybody [two flat whites, please] the new page.",
                language: language
            ))
            var turns = 0
            var last = WindLine.Fate.stays
            for word in line.words {
                if word.fate == .goes, last == .stays { turns += 1 }
                last = word.fate
            }
            XCTAssertEqual(turns, 2, "\(language)")
            XCTAssertEqual(line.words.first?.fate, .stays, "\(language)")
            XCTAssertEqual(line.words.last?.fate, .stays, "\(language)")
            XCTAssertFalse(line.before.contains("[") || line.before.contains("]"), "\(language)")
        }
    }

    // MARK: The field

    func testTheGooseSleepsUntilSomebodyIsLoud() async throws {
        XCTAssertEqual(AroundStage(.whisper).guests, [.goose])
        XCTAssertEqual(AroundStage(.whisper).playing, [])
        XCTAssertNil(AroundStage(.whisper).peeks[.goose], "it is asleep")
        XCTAssertEqual(AroundStage(.whisper, isLoud: true).playing, [.goose])

        let goose = AroundGoose()
        goose.listen { 0.3 }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(goose.isAwake, "that was a whisper")
        goose.listen { 0.8 }
        for _ in 0..<600 where !goose.isAwake { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(goose.isAwake)
        goose.stopListening()
        XCTAssertTrue(goose.isAwake, "until the next try")
        goose.listen { 0 }
        XCTAssertFalse(goose.isAwake)
        goose.fallAsleep()
    }

    func testTheNextTableTalksOnlyWhileTheKeyIsHeld() throws {
        XCTAssertEqual(AroundStage(.lips).playing, [])
        XCTAssertNotNil(AroundStage(.lips).peeks[.neighbours])
        XCTAssertEqual(AroundStage(.lips, isLoud: true).playing, [.neighbours])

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

    func testTheNextTableIsQuietOnceItsWordsAreGone() {
        XCTAssertEqual(AroundStage(.onlyYou).playing, [.neighbours])
        XCTAssertEqual(AroundStage(.onlyYou, isOnlyMe: true).playing, [])
        XCTAssertEqual(AroundStage(.onlyYou, isOnlyMe: true).guests, [.neighbours], "they are still there")
    }

    func testTheGooseComesUpWithTheDownload() throws {
        let start = try XCTUnwrap(AroundStage(.wait, share: 0).peeks[.goose])
        let end = try XCTUnwrap(AroundStage(.wait, share: 1).peeks[.goose])
        XCTAssertGreaterThan(end, start)
        XCTAssertEqual(AroundStage(.wait, share: 7).peeks[.goose], end)
    }

    func testTheFieldLeavesRoomForTheWords() {
        for isNarrow in [true, false] {
            var last: CGFloat = 0
            for height in stride(from: CGFloat(560), through: 1_400, by: 4) {
                let field = AroundStage.height(in: height, isNarrow: isNarrow)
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
