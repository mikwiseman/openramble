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
            let hold = Sentence(L10n.mac("Hold %@, talk, let go.", language: language))
            XCTAssertEqual(slots(hold), [0], language.rawValue)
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

        // Eight words of 60 where seven fit: four and four, and not one alone in the last line.
        func rows(_ width: CGFloat) -> [[Int]] { SentenceLines.rows(of: Array(repeating: 60, count: 8), gap: 10, in: width) }
        XCTAssertEqual(rows(500).map(\.count), [7, 1])
        let even = EvenLines.width(in: 500, ofOneLine: 550) { CGFloat(rows($0).count) * 25 }
        XCTAssertEqual(rows(even).map(\.count), [4, 4])
        XCTAssertEqual(EvenLines.width(in: 600, ofOneLine: 550) { _ in 25 }, 600, "one line stays one line")

        XCTAssertEqual(
            "Меньше ошибок. Это может подождать. «Да». Он в 15 минутах, не дальше.".withShortWordsHeld,
            "Меньше ошибок. Это\u{00A0}может подождать. «Да». Он\u{00A0}в\u{00A0}15\u{00A0}минутах, не\u{00A0}дальше."
        )

        XCTAssertEqual(SentenceLines.size(30, ofOneLine: 564, in: 564), 30)
        XCTAssertEqual(SentenceLines.size(30, ofOneLine: 590, in: 564), 28.5, "a little smaller, and one line")
        XCTAssertEqual(SentenceLines.size(30, ofOneLine: 820, in: 564), 30, "it breaks, and is as large as it was")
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

    // MARK: - The numbers

    /// Without the list Record lies on the foot of the page. What fits stands clear of it, and a
    /// little above the middle.
    func testHomeStandsClearOfTheRecordButton() {
        let shapes = [WindowShape(width: 700, isListHidden: true), WindowShape(width: 1_200, isListHidden: false)]
        XCTAssertEqual(shapes.map(\.lift), [72, 0])
        for shape in shapes {
            let under = HomeLayout.under(lift: shape.lift)
            XCTAssertGreaterThan(under, shape.lift)
            for page in stride(from: CGFloat(612), through: 1_400, by: 7) {
                for group in [200, HomeLayout.room(in: page, top: shape.top, lift: shape.lift)] {
                    let start = HomeLayout.start(of: group, in: page, top: shape.top, under: under)
                    XCTAssertGreaterThanOrEqual(start, shape.top)
                    XCTAssertLessThanOrEqual(start + group, page - under)
                    XCTAssertLessThan(start + group / 2, page / 2 + shape.top)
                }
            }
        }
        XCTAssertEqual(HomeLayout.start(of: 900, in: 612, top: 80, under: 96), 80, "what is too tall begins at the top")
        // A line about the microphone comes, and the sentence over it stays where it was.
        XCTAssertEqual(
            HomeLayout.start(of: 284 + 95, passing: 95, in: 800, top: 64, under: 24),
            HomeLayout.start(of: 284, in: 800, top: 64, under: 24)
        )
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
        XCTAssertEqual(days.words[54], 0, "nothing was said yesterday")
        XCTAssertTrue(Calendar.current.isDateInToday(days.date(of: 55)))
    }

    func testWhatIsStillNothingIsNotSaid() {
        let locale = Locale(identifier: "en")
        XCTAssertEqual(
            HomeWords.facts(minutesSaved: 224.9, daysInARow: 12, locale: locale),
            "3 h 44 min saved, compared with typing · 12 days in a row"
        )
        XCTAssertEqual(HomeWords.facts(minutesSaved: 60, daysInARow: 1, locale: locale), "1 h saved, compared with typing")
        XCTAssertEqual(HomeWords.facts(minutesSaved: 0.5, daysInARow: 2, locale: locale), "2 days in a row")
        XCTAssertEqual(HomeWords.facts(minutesSaved: 0, daysInARow: 0, locale: locale), "")
        XCTAssertEqual(HomeWords.numbers(words: 12_480, minutesSaved: 224.9), "12,480 words · 3 h 44 min saved")
        XCTAssertEqual(HomeWords.numbers(words: 12, minutesSaved: 0.5), "12 words")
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
            keptAudio: 2, isKeepingOff: true, betterModel: .offered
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
        XCTAssertNil(HomeNeed.first(facts))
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
