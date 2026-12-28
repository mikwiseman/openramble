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

    // MARK: What it says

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
