import DictationCore
import LocalASR
import XCTest

/// The rules of Home: how its sentence is taken apart, what asks for the person
/// first, what a press on the key is, and where the days stand.
@MainActor
final class WindowHomeTests: XCTestCase {
    private var language = AppLanguage.english

    override func setUp() async throws {
        language = L10n.shared.language
        L10n.shared.language = .english
    }

    override func tearDown() async throws { L10n.shared.language = language }

    // MARK: - The sentence

    func testASentenceIsWordsWithPlacesForItsControls() {
        XCTAssertEqual(
            Sentence("Hold %@ and speak.").words,
            [[.text("Hold")], [.slot(0)], [.text("and")], [.text("speak.")]]
        )
        XCTAssertEqual(
            Sentence("%@ hears %@.").words, [[.slot(0)], [.text("hears")], [.slot(1), .text(".")]],
            "the full stop stays with its word"
        )
    }

    func testALanguageMayTurnTheOrderRound() {
        XCTAssertEqual(
            Sentence("Only %2$@: %1$@").words, [[.text("Only")], [.slot(1), .text(":")], [.slot(0)]]
        )
        XCTAssertEqual(Sentence("«%1$@»").words, [[.text("«"), .slot(0), .text("»")]])
    }

    func testMarksOfDirectionAreNotWords() {
        XCTAssertEqual(Sentence("\u{200F}%@ שומע %@.").words, [[.slot(0)], [.text("שומע")], [.slot(1), .text(".")]])
        XCTAssertEqual(Sentence("  a  b ").words, [[.text("a")], [.text("b")]])
        XCTAssertEqual(
            Sentence("Maintenez %@\u{00A0}!").words, [[.text("Maintenez")], [.slot(0), .text("\u{00A0}!")]],
            "a space that holds two words together"
        )
        XCTAssertEqual(Sentence("").words, [])
        XCTAssertEqual(Sentence("100 % of %x").words.count, 4, "a percent sign that is no place stays a letter")
    }

    func testAScreenReaderHearsTheWholeSentence() {
        XCTAssertEqual(Sentence("Hold %@ and speak.").spoken(["Right Command"]), "Hold Right Command and speak.")
        XCTAssertEqual(Sentence("%2$@ is heard by %1$@.").spoken(["AirPods", "everyone"]), "everyone is heard by AirPods.")
        XCTAssertEqual(Sentence("%@ hears %@.").spoken(["AirPods"]), "AirPods hears .", "never a crash")
    }

    /// Every translation has to keep the places, or a control is gone.
    func testNoLanguageLosesAControl() {
        for language in AppLanguage.allCases {
            let hold = Sentence(L10n.mac("Hold %@ and speak.", language: language))
            let hears = Sentence(L10n.mac("%@ hears %@.", language: language))
            XCTAssertEqual(slots(hold), [0], language.rawValue)
            XCTAssertEqual(slots(hears), [0, 1], language.rawValue)
        }
    }

    private func slots(_ sentence: Sentence) -> [Int] {
        sentence.words.joined().compactMap { part in
            if case let .slot(slot) = part { slot } else { nil }
        }.sorted()
    }

    func testTheNameOfTheKeyInsideTheSentence() {
        XCTAssertEqual(HomeWords.key("Right ⌘", isFirst: false, language: .english), "right ⌘")
        XCTAssertEqual(HomeWords.key("Right ⌘", isFirst: true, language: .english), "Right ⌘")
        XCTAssertEqual(HomeWords.key("Fn", isFirst: false, language: .english), "Fn", "so it is printed on the key")
        XCTAssertTrue(Sentence("%@ gedrückt halten").isFirst(0))
        XCTAssertFalse(Sentence("Hold %@ and speak.").isFirst(0))
    }

    /// The key is up and the words are not there yet: nobody has to let go of
    /// anything any more.
    func testTheLineUnderTheSentenceKnowsThatTheKeyIsUp() {
        func line(_ state: DictationState, isHandsFree: Bool = false) -> String? {
            HomeWords.whileTaking(state, isHandsFree: isHandsFree, key: "Right Command")
        }
        XCTAssertNil(line(.idle))
        for state in [DictationState.preparing, .listening] {
            XCTAssertEqual(line(state), "Let go when you are done. Escape cancels it.")
            XCTAssertEqual(
                line(state, isHandsFree: true), "Press Right Command when you are done. Escape cancels it."
            )
        }
        for state in [DictationState.transcribing, .inserting] {
            XCTAssertEqual(line(state), "Writing it down")
            XCTAssertEqual(line(state, isHandsFree: true), "Writing it down")
        }
    }

    func testWordsFallIntoLines() {
        XCTAssertEqual(SentenceLines.rows(of: [40, 40, 40], gap: 10, in: 90), [[0, 1], [2]])
        XCTAssertEqual(SentenceLines.rows(of: [40, 40, 40], gap: 10, in: 140), [[0, 1, 2]])
        XCTAssertEqual(SentenceLines.rows(of: [10, 200, 10], gap: 10, in: 90), [[0], [1], [2]], "too long for any line")
        XCTAssertEqual(SentenceLines.rows(of: [], gap: 10, in: 90), [])
    }

    // MARK: - The key

    func testAShortClickOpensTheKeys() {
        var press = CapPress()
        XCTAssertNil(press.down(isTaking: false, isHandsFree: false))
        XCTAssertTrue(press.isDown)
        XCTAssertEqual(press.up(), .choose)
        XCTAssertFalse(press.isDown)
    }

    func testHoldingItIsHoldingTheRealKey() {
        var press = CapPress()
        XCTAssertNil(press.down(isTaking: false, isHandsFree: false))
        XCTAssertEqual(press.heldLongEnough(), .start)
        XCTAssertEqual(press.up(), .stop)
        XCTAssertNil(press.heldLongEnough(), "the clock of a press that is over")
    }

    func testAPressEndsADictationThatRunsByItself() {
        var press = CapPress()
        XCTAssertEqual(press.down(isTaking: true, isHandsFree: true), .stop)
        XCTAssertNil(press.heldLongEnough())
        XCTAssertNil(press.up())

        XCTAssertNil(press.down(isTaking: true, isHandsFree: false), "the real key is held: the mouse changes nothing")
        XCTAssertNil(press.up())
    }

    func testTheMicrophoneIsNotLeftOpenBehindAKeyThatIsGone() {
        var press = CapPress()
        _ = press.down(isTaking: false, isHandsFree: false)
        XCTAssertNil(press.gone(), "it was not open yet")
        _ = press.down(isTaking: false, isHandsFree: false)
        _ = press.heldLongEnough()
        XCTAssertEqual(press.gone(), .stop)
        XCTAssertNil(press.up())
    }

    // MARK: - The words as they come

    func testTheNewestWordsAreInInk() {
        let tail = LiveTail("one two three four five six seven eight nine ten eleven")
        XCTAssertEqual(tail.quiet, "one two ")
        XCTAssertEqual(tail.fresh, "three four five six seven eight nine ten eleven")
        XCTAssertTrue(LiveTail("").isEmpty)
        XCTAssertTrue(LiveTail().isEmpty)
    }

    func testALongTakeLosesItsStartAPageAtATime() {
        let words = (0..<400).map { "word\($0)" }
        var starts: Set<String> = []
        for count in 1...words.count {
            let text = words.prefix(count).joined(separator: " ")
            let recent = LiveTail.recent(text, page: 100)
            XCTAssertTrue(text.hasSuffix(recent))
            XCTAssertLessThanOrEqual(recent.count, 200)
            if text.count > 200 { XCTAssertGreaterThan(recent.count, 85) }
            starts.insert(String(recent.prefix { $0 != " " }))
        }
        XCTAssertLessThan(starts.count, 35, "the lines do not break anew with every word")
    }

    // MARK: - The days

    func testTheDaysGiveWayInALowWindow() {
        XCTAssertEqual(HomeLayout.days(in: 784, hasCard: false), WindowSize.days)
        XCTAssertEqual(HomeLayout.days(in: 784, hasCard: true), 236, "a card needs room")
        XCTAssertEqual(HomeLayout.days(in: 300, hasCard: true), 120, "but they never go")
        XCTAssertLessThan(HomeLayout.days(in: 540, hasCard: false), WindowSize.days)
        for sheet in stride(from: CGFloat(600), to: 1_400, by: 20) {
            XCTAssertLessThanOrEqual(HomeLayout.foot(days: HomeLayout.days(in: sheet, hasCard: false)) + 250, sheet + 0.5)
        }
    }

    /// A long name of a microphone breaks the sentence once more, and under it
    /// the card stood right on the numbers.
    func testTheDaysMakeRoomForTheWordsAsTallAsTheyAre() {
        for hasCard in [false, true] {
            for sheet in stride(from: CGFloat(640), to: 1_400, by: 7) {
                for words in stride(from: CGFloat(180), through: 424, by: 13.5) {
                    let days = HomeLayout.days(in: sheet, hasCard: hasCard, words: words)
                    XCTAssertGreaterThanOrEqual(days, 120)
                    if days > 120 { XCTAssertLessThan(HomeLayout.foot(days: days) + words, sheet - 1) }
                }
            }
        }
        // The window in which it was seen, on macOS 26 with fixed scroll bars.
        XCTAssertLessThan(HomeLayout.foot(days: HomeLayout.days(in: 661, hasCard: true, words: 424)) + 424, 661)
    }

    /// Without the list the Record button lies on the foot of the page.
    func testTheNumbersStandClearOfTheRecordButton() {
        let lift = WindowShape(width: 700, isListHidden: true).lift
        for sheet in stride(from: CGFloat(300), to: 1_400, by: 50) {
            XCTAssertGreaterThan(HomeLayout.lift(days: HomeLayout.days(in: sheet, hasCard: true)), lift)
        }
    }

    func testTheFieldOfTheVoiceLeavesTheSentence() {
        XCTAssertEqual(HomeLayout.live(in: 784), 440)
        XCTAssertEqual(HomeLayout.live(in: 624), 324)
        XCTAssertEqual(HomeLayout.live(in: 200), 160)
    }

    func testADayLeadsToTheFirstOfItInTheList() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12)))
        let hour = 3_600.0
        let early = HomeDay.Said(id: UUID(), date: noon.addingTimeInterval(-11 * hour))
        let late = HomeDay.Said(id: UUID(), date: noon.addingTimeInterval(11 * hour))
        let after = HomeDay.Said(id: UUID(), date: noon.addingTimeInterval(12 * hour))
        XCTAssertEqual(HomeDay.first(on: noon, of: [early, after, late], calendar: calendar), late.id)
        XCTAssertEqual(HomeDay.first(on: noon, of: [early], calendar: calendar), early.id)
        XCTAssertNil(HomeDay.first(on: noon, of: [after], calendar: calendar), "what was deleted is not made up")
    }

    func testTheFieldShowsEightWeeks() {
        var stats = RambleStatsSnapshot()
        XCTAssertEqual(HomeDays(stats).words.count, 28)
        let long = Date(timeIntervalSinceNow: -80 * 86_400)
        stats.add(RambleTakeMetrics(wordCount: 7, audioSeconds: 4, recordedAt: long))
        stats.add(RambleTakeMetrics(wordCount: 5, audioSeconds: 2))
        let days = HomeDays(stats)
        XCTAssertEqual(days.numbers.words, 12, "the number is about all of it")
        XCTAssertEqual(days.words.count, 56)
        XCTAssertEqual(days.words.last, 5)
        XCTAssertEqual(days.winds.count, 56, "every reed has its bend")
        XCTAssertGreaterThan(days.winds.last ?? 0, 0)
        XCTAssertEqual(days.winds[54], 0, "nothing was said yesterday")
        XCTAssertTrue(Calendar.current.isDateInToday(days.date(of: 55)))
    }

    func testWhatIsStillNothingIsNotSaid() {
        let locale = Locale(identifier: "en")
        XCTAssertEqual(
            HomeWords.facts(minutesSaved: 224.9, daysInARow: 12, locale: locale),
            "3 h 44 min saved over typing · 12 days in a row"
        )
        XCTAssertEqual(HomeWords.facts(minutesSaved: 60, daysInARow: 1, locale: locale), "1 h saved over typing")
        XCTAssertEqual(HomeWords.facts(minutesSaved: 0.5, daysInARow: 2, locale: locale), "2 days in a row")
        XCTAssertEqual(HomeWords.facts(minutesSaved: 0, daysInARow: 0, locale: locale), "")
    }

    // MARK: - What needs the person

    func testNothingIsNeededMostOfTheTime() {
        XCTAssertNil(HomeNeed.first(HomeNeed.Facts()))
    }

    /// Everything is wrong at once, and then one after another is mended.
    func testOnlyTheMostImportantThingIsAsked() {
        let draft = UUID()
        var facts = HomeNeed.Facts(
            hearsMicrophone: false, isMicrophoneRefused: true, mayType: false, hasSpeechModel: false,
            isPreparing: true, holdsDictationsBack: true, hasWaitingWords: true, interrupted: draft,
            keptAudio: 2, isKeepingOff: true, betterModel: .offered, secondEars: .offered([.russian])
        )
        XCTAssertEqual(HomeNeed.first(facts), .microphone(isRefused: true))
        facts.isMicrophoneRefused = false
        XCTAssertEqual(HomeNeed.first(facts), .microphone(isRefused: false))
        facts.hearsMicrophone = true
        XCTAssertEqual(HomeNeed.first(facts), .typing)
        facts.mayType = true
        XCTAssertEqual(HomeNeed.first(facts), .speechModel)
        facts.hasSpeechModel = true
        XCTAssertEqual(HomeNeed.first(facts), .voiceModel)
        facts.holdsDictationsBack = false
        XCTAssertEqual(HomeNeed.first(facts), .waitingWords)
        facts.hasWaitingWords = false
        XCTAssertEqual(HomeNeed.first(facts), .interrupted(draft))
        facts.interrupted = nil
        XCTAssertEqual(HomeNeed.first(facts), .keepingIsOff)
        facts.isKeepingOff = false
        XCTAssertEqual(HomeNeed.first(facts), .keptAudio(2))
        facts.keptAudio = 0
        XCTAssertEqual(HomeNeed.first(facts), .preparing)
        facts.isPreparing = false
        XCTAssertEqual(HomeNeed.first(facts), .betterModel(.offered))
        facts.betterModel = nil
        XCTAssertEqual(HomeNeed.first(facts), .secondEars(.offered([.russian])))
        facts.secondEars = nil
        XCTAssertNil(HomeNeed.first(facts))
    }

    /// Asked once for all of the person's languages, and never again after
    /// "Not now".
    func testASecondModelIsOfferedOnce() {
        typealias Need = HomeNeed.SecondEarNeed
        let nothing: [SecondEar.Language: ModelState] = [.russian: .notInstalled, .english: .notInstalled]
        XCTAssertNil(Need(nothing, offered: [], putAway: []))
        XCTAssertEqual(Need(nothing, offered: [.russian, .english], putAway: []), .offered([.russian, .english]))
        XCTAssertEqual(Need(nothing, offered: [.russian, .english], putAway: [.russian]), .offered([.english]))
        XCTAssertNil(Need(nothing, offered: [.russian], putAway: [.russian]))

        let coming: [SecondEar.Language: ModelState] = [
            .russian: .failed(.download("no network")), .english: .downloading(receivedBytes: 1, totalBytes: 2),
        ]
        XCTAssertEqual(Need(coming, offered: [], putAway: [.russian, .english]), .onItsWay(.english))
        let failed: [SecondEar.Language: ModelState] = [.russian: .failed(.download("no network"))]
        XCTAssertEqual(Need(failed, offered: [], putAway: []), .failed(.russian))
        XCTAssertNil(Need(failed, offered: [], putAway: [.russian]))
        XCTAssertNil(Need([.russian: .ready(directory: URL(fileURLWithPath: "/"))], offered: [], putAway: []))
    }

    func testOffKeepsDownloadProgressButOffersNeitherDownloadNorRetry() {
        typealias Need = HomeNeed.SecondEarNeed
        XCTAssertNil(Need([.russian: .notInstalled], offered: [.russian], putAway: [], checksWordsTwice: false))
        XCTAssertNil(Need([.english: .failed(.cancelled)], offered: [], putAway: [], checksWordsTwice: false))
        for state in [ModelState.downloading(receivedBytes: 1, totalBytes: 2), .verifying(checked: 1, total: 2)] {
            XCTAssertEqual(
                Need([.english: state], offered: [.russian], putAway: [], checksWordsTwice: false), .onItsWay(.english)
            )
        }
    }

    /// "Not now" is about the dictations that were there, not about how many.
    func testKeptAudioThatWasPutAwayComesBackOnlyWithANewerOne() {
        let then = Date(timeIntervalSince1970: 1_000_000_000)
        let later = then.addingTimeInterval(1)
        XCTAssertEqual(HomeNeed.first(.init(keptAudio: 2, keptAudioNewest: then)), .keptAudio(2))
        XCTAssertNil(HomeNeed.first(.init(keptAudio: 2, keptAudioNewest: then, keptAudioPutAway: then)))
        XCTAssertNil(
            HomeNeed.first(.init(keptAudio: 1, keptAudioNewest: then, keptAudioPutAway: later)),
            "the newest of them was deleted, and nothing came"
        )
        XCTAssertEqual(
            HomeNeed.first(.init(keptAudio: 1, keptAudioNewest: later, keptAudioPutAway: then)), .keptAudio(1),
            "fewer than before, and still news"
        )
        XCTAssertNil(HomeNeed.first(.init(keptAudio: 0, keptAudioPutAway: then)))
        XCTAssertNil(HomeNeed.first(.init(keptAudio: 1, keptAudioPutAway: then)), "without a date it is not known to be newer")
    }

    func testABetterModelIsOfferedAndThenOnlyFollowed() {
        XCTAssertNil(HomeNeed.BetterModel(nil, isOffered: true))
        XCTAssertNil(HomeNeed.BetterModel(.notInstalled, isOffered: false), "the person said not now")
        XCTAssertEqual(HomeNeed.BetterModel(.notInstalled, isOffered: true), .offered)
        XCTAssertEqual(
            HomeNeed.BetterModel(.downloading(receivedBytes: 1, totalBytes: 2), isOffered: false), .onItsWay
        )
        XCTAssertEqual(HomeNeed.BetterModel(.verifying(checked: 1, total: 2), isOffered: false), .onItsWay)
        XCTAssertEqual(HomeNeed.BetterModel(.repairRequired("x"), isOffered: false), .failed)
        XCTAssertNil(HomeNeed.BetterModel(.ready(directory: URL(fileURLWithPath: "/tmp")), isOffered: true))
    }

    /// Words that did not land are said at once. What Ramble has not looked at
    /// yet when it opens is not a problem.
    func testACardDoesNotComeAndGoWhenRambleOpens() {
        XCTAssertEqual(HomeNeed.waitingWords.patience, .atOnce)
        XCTAssertEqual(HomeNeed.speechModel.patience, .untilRambleKnows)
        XCTAssertEqual(HomeNeed.typing.patience, .untilRambleKnows)
        XCTAssertEqual(HomeNeed.preparing.patience, .aMoment)
    }
}
